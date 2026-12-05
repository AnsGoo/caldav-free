#include "window_glass.h"

#include <dwmapi.h>

#include <cstdarg>
#include <cstdio>
#include <fstream>
#include <string>

// Keep this file ASCII-only: the project compiles with /WX and MSVC reads
// sources using the system code page (936 here), so non-ASCII comments without
// a BOM are a hard error (C4819).

namespace glass {
namespace {

// --- Undocumented accent policy ---------------------------------------------
//
// SetWindowCompositionAttribute is private (no SDK header), but it has been
// stable since Windows 10 1809 and is the only way to give the acrylic
// material a custom tint on both Win10 and Win11. The official
// DWMWA_SYSTEMBACKDROP_TYPE treats the material as fixed and needs a framed
// window, which the widget is not.
enum AccentState {
  kAccentDisabled = 0,
  kAccentEnableAcrylicBlurBehind = 4,
};

struct AccentPolicy {
  int accent_state;
  int accent_flags;
  int gradient_color;  // ABGR
  int animation_id;
};

struct WindowCompositionAttributeData {
  int attribute;
  PVOID data;
  SIZE_T size_of_data;
};

using SetWindowCompositionAttributeFn =
    BOOL(WINAPI*)(HWND, WindowCompositionAttributeData*);

constexpr int kAccentPolicyAttribute = 19;  // WCA_ACCENT_POLICY

// Without this flag the material is only painted under the non-client area and
// the card stays blind; with it the blur reaches the whole client area.
constexpr int kAccentFlagDrawToClient = 2;

// #1B1F27 smoke, ABGR packed - the same value Dart's tint formula assumes.
constexpr int kDarkSmokeRgb = 0x271F1B;

// First Windows release with the acrylic material available.
constexpr unsigned long kMinBuild = 17134;  // 1803

// Windows 11 22H2 (22523) replaced the accent policy with the official
// DWMWA_SYSTEMBACKDROP_TYPE attribute; on newer builds the private API is no
// longer reliable, so the backdrop type is preferred there.
constexpr unsigned long kModernBackdropBuild = 22523;
constexpr int kSystemBackdropAttribute = 38;  // DWMWA_SYSTEMBACKDROP_TYPE
constexpr int kBackdropNone = 1;              // DWMSBT_NONE
constexpr int kBackdropTransient = 3;         // DWMSBT_TRANSIENTWINDOW (acrylic)

struct OsVersionInfo {
  unsigned long size;
  unsigned long major;
  unsigned long minor;
  unsigned long build;
  unsigned long platform_id;
  wchar_t csd_version[128];
};

using RtlGetVersionFn = LONG(WINAPI*)(OsVersionInfo*);

// The embedder logs to the same file on both platforms so a user report can be
// compared side by side.
std::string LogPath() {
  char buffer[MAX_PATH] = {0};
  DWORD length = GetTempPathA(MAX_PATH, buffer);
  if (length == 0 || length >= MAX_PATH - 20) return "caldav_glass.log";
  std::string path(buffer, length);
  path += "caldav_glass.log";
  return path;
}

bool CompositionEnabled() {
  BOOL composition = FALSE;
  if (SUCCEEDED(DwmIsCompositionEnabled(&composition))) {
    return composition != FALSE;
  }
  // DWM is always on in Windows 8+, so a failing query is not a reason to
  // disable the feature.
  return true;
}

// "Transparency effects" in Settings > Personalization > Colors. When the user
// turns it off the acrylic material looks like a flat grey block, so the card
// must stay opaque instead.
bool TransparencyEffectsEnabled() {
  DWORD value = 1;
  DWORD size = sizeof(value);
  LONG status = RegGetValueW(
      HKEY_CURRENT_USER,
      L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
      L"EnableTransparency", RRF_RT_REG_DWORD, nullptr, &value, &size);
  if (status != ERROR_SUCCESS) return true;
  return value != 0;
}

unsigned long BuildNumber() {
  static unsigned long cached = 0;
  if (cached != 0) return cached;
  OsVersionInfo info{};
  info.size = sizeof(info);
  HMODULE ntdll = GetModuleHandleW(L"ntdll.dll");
  if (ntdll != nullptr) {
    auto rtl_get_version = reinterpret_cast<RtlGetVersionFn>(
        GetProcAddress(ntdll, "RtlGetVersion"));
    if (rtl_get_version != nullptr &&
        rtl_get_version(&info) == 0 /* STATUS_SUCCESS */) {
      cached = info.build;
    }
  }
  return cached;
}

SetWindowCompositionAttributeFn LoadAccentApi() {
  static SetWindowCompositionAttributeFn cached = nullptr;
  static bool loaded = false;
  if (!loaded) {
    loaded = true;
    HMODULE user32 = GetModuleHandleW(L"user32.dll");
    if (user32 != nullptr) {
      cached = reinterpret_cast<SetWindowCompositionAttributeFn>(
          GetProcAddress(user32, "SetWindowCompositionAttribute"));
    }
  }
  return cached;
}

int TintAlpha(double tint) {
  if (tint < 0.0) tint = 0.0;
  if (tint > 1.0) tint = 1.0;
  return static_cast<int>(255.0 * tint + 0.5);
}

// Official material, Windows 11 22H2+. It cannot be tinted, so the Dart slider
// only drives the card's own surface there; that is the documented trade-off
// (docs/Windows-glass.md section 3, the fallback option).
bool ApplyModernBackdrop(HWND window) {
  int type = kBackdropTransient;
  HRESULT status = DwmSetWindowAttribute(
      window, kSystemBackdropAttribute, &type, sizeof(type));
  return SUCCEEDED(status);
}

void ClearModernBackdrop(HWND window) {
  int type = kBackdropNone;
  DwmSetWindowAttribute(window, kSystemBackdropAttribute, &type, sizeof(type));
}

}  // namespace

void Log(const char* message) {
  std::ofstream file(LogPath(), std::ios::app);
  if (!file.is_open()) return;
  SYSTEMTIME now{};
  GetLocalTime(&now);
  char stamp[24] = {0};
  snprintf(stamp, sizeof(stamp), "[%02d:%02d:%02d.%03d]", now.wHour,
           now.wMinute, now.wSecond, now.wMilliseconds);
  file << stamp << " " << message << "\n";
}

bool IsSupported() {
  if (LoadAccentApi() == nullptr) return false;
  if (BuildNumber() < kMinBuild) return false;
  if (!CompositionEnabled()) return false;
  if (!TransparencyEffectsEnabled()) return false;
  return true;
}

void LogCapabilities() {
  char line[256] = {0};
  snprintf(line, sizeof(line),
           "capabilities build=%lu accentApi=%s composition=%s transparency=%s "
           "supported=%s material=%s",
           BuildNumber(), LoadAccentApi() != nullptr ? "yes" : "no",
           CompositionEnabled() ? "yes" : "no",
           TransparencyEffectsEnabled() ? "yes" : "no",
           IsSupported() ? "yes" : "no",
           BuildNumber() >= kModernBackdropBuild ? "dwm-transient" : "accent");
  Log(line);
}

bool Apply(HWND window, double tint, bool dark) {
  // The frameless card has no frame for DWM to theme, but the flag also keeps
  // the widget's drop shadow and rounded corner in the dark family.
  const BOOL dark_flag = dark ? TRUE : FALSE;
  DwmSetWindowAttribute(window, 20 /* DWMWA_USE_IMMERSIVE_DARK_MODE */,
                        &dark_flag, sizeof(dark_flag));

  if (BuildNumber() >= kModernBackdropBuild && ApplyModernBackdrop(window)) {
    Log("apply ok material=dwm-transient tint=ignored");
    return true;
  }

  auto set_accent = LoadAccentApi();
  if (set_accent == nullptr) {
    Log("apply skipped: SetWindowCompositionAttribute unavailable");
    return false;
  }
  const int alpha = TintAlpha(tint);
  AccentPolicy policy{kAccentEnableAcrylicBlurBehind, kAccentFlagDrawToClient,
                      (alpha << 24) | kDarkSmokeRgb, 0};
  WindowCompositionAttributeData data{kAccentPolicyAttribute, &policy,
                                     sizeof(policy)};
  if (!set_accent(window, &data)) {
    Log("apply failed: accent policy rejected");
    return false;
  }
  char line[192] = {0};
  snprintf(line, sizeof(line), "apply ok material=accent tint=%.2f alpha=%d",
           tint, alpha);
  Log(line);
  return true;
}

void Restore(HWND window) {
  ClearModernBackdrop(window);
  auto set_accent = LoadAccentApi();
  if (set_accent == nullptr) return;
  AccentPolicy policy{kAccentDisabled, 0, 0, 0};
  WindowCompositionAttributeData data{kAccentPolicyAttribute, &policy,
                                     sizeof(policy)};
  set_accent(window, &data);
  BOOL dark_flag = FALSE;
  DwmSetWindowAttribute(window, 20, &dark_flag, sizeof(dark_flag));
  Log("restore opaque");
}

}  // namespace glass
