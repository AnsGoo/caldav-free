#ifndef RUNNER_WINDOW_GLASS_H_
#define RUNNER_WINDOW_GLASS_H_

#include <windows.h>

// Acrylic (blurred wallpaper) backdrop for the desktop widget card.
//
// macOS gets a real NSVisualEffectView; Windows has no equivalent in
// window_manager, so the runner paints one through the undocumented
// SetWindowCompositionAttribute accent policy. Everything here is best-effort:
// any failure must leave the caller with a plain opaque window.
//
// Keep this file ASCII-only: the project compiles with /WX and MSVC reads
// sources using the system code page (936 here), so non-ASCII comments without
// a BOM are a hard error (C4819).
namespace glass {

// Whether this machine can show the acrylic material: Windows 10 1803+, DWM
// composition on, and the user's transparency-effects switch enabled.
bool IsSupported();

// Applies the acrylic backdrop. |tint| is 0..1: how dense the dark smoke layer
// is over the blurred wallpaper (0 = thin glass, 1 = nearly opaque). Returns
// false when the effect could not be applied; the caller must fall back to an
// opaque card instead of leaving the window in a half-applied state.
bool Apply(HWND window, double tint, bool dark);

// Drops the backdrop and restores an ordinary opaque window.
void Restore(HWND window);

// Writes the probe result (build number, composition, transparency switch) to
// the shared glass log. Called once per process.
void LogCapabilities();

// Appends one line to %TEMP%/caldav_glass.log, mirroring the macOS runner so
// both platforms can be compared after a report.
void Log(const char* message);

}  // namespace glass

#endif  // RUNNER_WINDOW_GLASS_H_
