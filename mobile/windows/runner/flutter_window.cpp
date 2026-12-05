#include "flutter_window.h"

#include <flutter/encodable_value.h>

#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"
#include "window_glass.h"

namespace {

bool ReadBool(const flutter::EncodableMap& arguments, const char* key,
              bool fallback) {
  auto entry = arguments.find(flutter::EncodableValue(std::string(key)));
  if (entry == arguments.end()) return fallback;
  const bool* value = std::get_if<bool>(&entry->second);
  return value != nullptr ? *value : fallback;
}

double ReadDouble(const flutter::EncodableMap& arguments, const char* key,
                  double fallback) {
  auto entry = arguments.find(flutter::EncodableValue(std::string(key)));
  if (entry == arguments.end()) return fallback;
  if (const auto* value = std::get_if<double>(&entry->second)) return *value;
  if (const auto* value = std::get_if<int32_t>(&entry->second)) {
    return static_cast<double>(*value);
  }
  return fallback;
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  RegisterAppearanceChannel();
  glass::LogCapabilities();

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::RegisterAppearanceChannel() {
  appearance_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "caldav_free/window_appearance",
          &flutter::StandardMethodCodec::GetInstance());
  appearance_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "glassSupported") {
          result->Success(flutter::EncodableValue(glass::IsSupported()));
          return;
        }
        if (call.method_name() == "setWindowRegion") {
          const auto* arguments =
              std::get_if<flutter::EncodableMap>(call.arguments());
          const double radius =
              arguments == nullptr ? 0.0 : ReadDouble(*arguments, "radius", 0.0);
          ApplyCornerRegion(radius);
          result->Success(flutter::EncodableValue(true));
          return;
        }
        if (call.method_name() != "setGlass") {
          result->NotImplemented();
          return;
        }
        const auto* arguments =
            std::get_if<flutter::EncodableMap>(call.arguments());
        if (arguments == nullptr) {
          result->Error("bad-args", "setGlass expects a map");
          return;
        }
        const bool enabled = ReadBool(*arguments, "enabled", false);
        const bool dark = ReadBool(*arguments, "dark", false);
        const double tint = ReadDouble(*arguments, "tint", 0.3);
        // frost is macOS-only (NSVisualEffectView alphaValue). Windows maps the
        // slider to the tint alpha instead, so it is deliberately ignored here.

        bool applied = false;
        if (enabled && glass::IsSupported()) {
          applied = glass::Apply(GetHandle(), tint, dark);
        } else {
          // Unsupported, or Dart asked for an opaque window: drop the material
          // so the full app never inherits a half-transparent frame.
          glass::Restore(GetHandle());
        }

        glass_enabled_ = enabled && applied;
        glass_tint_ = tint;
        glass_dark_ = dark;
        result->Success(flutter::EncodableValue(applied));
      });
}

void FlutterWindow::ApplyCornerRegion(double radius) {
  corner_radius_ = radius;
  HWND window = GetHandle();
  if (window == nullptr) return;
  if (radius <= 0.0) {
    SetWindowRgn(window, nullptr, TRUE);
    return;
  }
  RECT bounds{};
  if (!GetWindowRect(window, &bounds)) return;
  const int width = bounds.right - bounds.left;
  const int height = bounds.bottom - bounds.top;
  if (width <= 0 || height <= 0) return;
  UINT dpi = GetDpiForWindow(window);
  if (dpi == 0) dpi = 96;
  // CreateRoundRectRgn takes the ellipse diameter, not the radius, and works in
  // physical pixels; the Dart side passes the logical radius from the card.
  const int diameter =
      static_cast<int>(radius * 2.0 * static_cast<double>(dpi) / 96.0 + 0.5);
  if (diameter < 2) {
    SetWindowRgn(window, nullptr, TRUE);
    return;
  }
  HRGN region = CreateRoundRectRgn(0, 0, width + 1, height + 1, diameter,
                                   diameter);
  if (region == nullptr) return;
  // SetWindowRgn takes ownership of the region when it succeeds; deleting it
  // afterwards would free a handle the window still uses.
  if (SetWindowRgn(window, region, TRUE) == 0) {
    DeleteObject(region);
  }
}

void FlutterWindow::OnDestroy() {
  appearance_channel_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
    case WM_SIZE:
      // DWM drops the accent policy after some resizes (the card is
      // resizable), which shows up as a sudden opaque panel. Re-apply from the
      // mirrored request. Deliberately not on WM_WINDOWPOSCHANGED: doing it
      // while dragging makes the window flicker.
      if (glass_enabled_) {
        glass::Apply(hwnd, glass_tint_, glass_dark_);
      }
      // A region is stored in window pixels, so it has to be rebuilt whenever
      // the window changes size or it would clip the card.
      if (corner_radius_ > 0.0) {
        ApplyCornerRegion(corner_radius_);
      }
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
