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

// AccentFlags stay 0 on purpose. WCA_ACCENT_POLICY's documented
// "draw to client" flag (2) makes the material paint *its own* dense system
// tint into the client area, on top of the tint we ask for: a dark-mode build
// ends up at roughly wallpaper * 0.21 + #202020, i.e. the flat mid-grey slab
// that users kept reporting as "not transparent enough". With flags 0 DWM only blurs what is
// behind the window and our GradientColor alpha is the sole tint, so the
// wallpaper's colours survive. Measured on build 26300 over the same wallpaper:
//   flags=0 tint=0.00 -> 163,118,93 (bare blur)
//   flags=0 tint=0.34 -> 116, 88,74 (= 0.66 * wallpaper + 0.34 * smoke)
//   flags=2 tint=0.34 ->  75, 49,36 (material tint stacked on top)
constexpr int kAccentFlags = 0;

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

// Both materials are painted into the window's *frame* area. The widget window
// is frameless and has no frame at all, so the blur is composited nowhere and
// the toggle looks like it does nothing (that was the "no visible change after
// enabling glass" report). Extending the frame over the whole client area is
// the documented requirement for DWMSBT / Mica and also makes the accent
// policy reliable on Win11.
bool ExtendFrameToClient(HWND window) {
  MARGINS margins{-1, -1, -1, -1};
  return SUCCEEDED(DwmExtendFrameIntoClientArea(window, &margins));
}

void ResetFrame(HWND window) {
  MARGINS margins{0, 0, 0, 0};
  DwmExtendFrameIntoClientArea(window, &margins);
}

// Official material, Windows 11 22H2+. Cannot be tinted: its density and
// light/dark variant come from the *system* theme, so on a light-mode Windows a
// dark card turns into a milky F2F2F2 slab that no slider value can open up
// again. It is only used when the accent policy is rejected.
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

bool ApplyAccent(HWND window, double tint, SetWindowCompositionAttributeFn api) {
  const int alpha = TintAlpha(tint);
  AccentPolicy policy{kAccentEnableAcrylicBlurBehind, kAccentFlags,
                      (alpha << 24) | kDarkSmokeRgb, 0};
  WindowCompositionAttributeData data{kAccentPolicyAttribute, &policy,
                                     sizeof(policy)};
  return api(window, &data) != FALSE;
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

  // Without this the material is accepted but never painted on a frameless
  // window: nothing to composite the blur behind.
  const bool frame = ExtendFrameToClient(window);

  // Order matters. The accent policy is private but it is the only tintable
  // primitive: the dark smoke and the per-opacity alpha of the slider both ride
  // on it, which is what makes the wallpaper show through. DWMSBT is official
  // yet fixed to the system theme, so it is the fallback only.
  ClearModernBackdrop(window);
  auto set_accent = LoadAccentApi();
  if (set_accent != nullptr && ApplyAccent(window, tint, set_accent)) {
    char line[192] = {0};
    snprintf(line, sizeof(line),
             "apply ok material=accent tint=%.2f alpha=%d frame=%s", tint,
             TintAlpha(tint), frame ? "yes" : "no");
    Log(line);
    return true;
  }

  if (BuildNumber() >= kModernBackdropBuild && ApplyModernBackdrop(window)) {
    char line[160] = {0};
    snprintf(line, sizeof(line),
             "apply ok material=dwm-transient tint=ignored frame=%s",
             frame ? "yes" : "no");
    Log(line);
    return true;
  }

  Log("apply failed: no material accepted");
  return false;
}

void Restore(HWND window) {
  ClearModernBackdrop(window);
  ResetFrame(window);
  BOOL dark_flag = FALSE;
  DwmSetWindowAttribute(window, 20, &dark_flag, sizeof(dark_flag));
  auto set_accent = LoadAccentApi();
  if (set_accent == nullptr) {
    Log("restore opaque (no accent api)");
    return;
  }
  AccentPolicy policy{kAccentDisabled, 0, 0, 0};
  WindowCompositionAttributeData data{kAccentPolicyAttribute, &policy,
                                     sizeof(policy)};
  set_accent(window, &data);
  Log("restore opaque");
}

}  // namespace glass
