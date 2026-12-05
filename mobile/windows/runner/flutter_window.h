#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <memory>

#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // `caldav_free/window_appearance`: same channel name and payload as the
  // macOS runner, so the Dart adapter stays platform agnostic.
  void RegisterAppearanceChannel();

  // Clips the window to a rounded rectangle (logical `radius`, 0 clears it).
  // The card is rounded by Dart, but the window behind it is not: without a
  // region the four corners show the raw window background, which reads as
  // dark right angles around a rounded card.
  void ApplyCornerRegion(double radius);

  // Picks whichever rounding primitive works for the current material state.
  // An opaque window is cut with SetWindowRgn (exact radius). A glass window
  // must use DWMWA_WINDOW_CORNER_PREFERENCE instead: extending the frame over
  // the client area makes DWM composite the material across the whole window
  // rect and ignore the region entirely (measured: identical corners with and
  // without a region, so the card came back square as soon as glass was on).
  void SyncCornerShape();
  void ApplyRoundedRegion(double radius);
  // SetWindowRgn forces DWM to rebuild the window surface, which silently drops
  // the accent material, so it is only called when a region is actually set.
  void ClearWindowRegion();
  // DWMWA_WINDOW_CORNER_PREFERENCE (Win11 22000+): 0 = system default,
  // 1 = never round, 2 = round. Ignored on Windows 10.
  void SetSystemCornerPreference(int preference);

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      appearance_channel_;

  // Mirror of the last glass request. DWM can drop the acrylic material after
  // a resize, so WM_SIZE re-applies it from these values.
  bool glass_enabled_ = false;
  double glass_tint_ = 0.3;
  bool glass_dark_ = true;

  // Logical corner radius currently applied to the window; re-applied on
  // WM_SIZE because a region is expressed in window pixels.
  double corner_radius_ = 0.0;

  // Whether a window region is currently installed. Clearing a region that was
  // never set still rebuilds the DWM surface and would kill the glass.
  bool region_applied_ = false;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
