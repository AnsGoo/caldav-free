import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:window_manager/window_manager.dart';

import '../data/db/local_store.dart';

/// Desktop hosts that can show the floating widget. Injecting this into the
/// controller keeps the platform switch testable instead of depending on the
/// machine running the tests.
enum DesktopHost { windows, macos, other }

DesktopHost detectDesktopHost() {
  if (Platform.isWindows) return DesktopHost.windows;
  if (Platform.isMacOS) return DesktopHost.macos;
  return DesktopHost.other;
}

/// Watches the controller when the app provided one. Existing widget tests
/// pump HomeShell with only AppState, so a missing controller means the
/// desktop feature is simply unavailable.
DesktopWidgetController? watchDesktopWidgetController(BuildContext context) {
  try {
    return Provider.of<DesktopWidgetController>(context);
  } on ProviderNotFoundException {
    return null;
  }
}

/// Bounds of the full application window. The maximum is a large but positive
/// value because the plugin's native layers ignore negative maxima, and the
/// widget's own small cap must be lifted when returning to the full app.
const _appMinSize = Size(640, 480);
const _appMaxSize = Size(8192, 8192);

/// The two window shapes used by the desktop widget on Windows and macOS.
class DesktopWindowStyle {
  const DesktopWindowStyle({
    required this.widgetMode,
    required this.size,
    this.position,
    this.minSize,
    this.maxSize,
    this.cornerRadius = 0,
  });

  final bool widgetMode;
  final Size size;
  final Offset? position;
  final Size? minSize;
  final Size? maxSize;

  /// Logical corner radius of the window itself, 0 for a plain rectangle. The
  /// card is rounded by Dart, but the window is not: without this the four
  /// corners show the raw window background as dark right angles.
  final double cornerRadius;
}

/// Thin seam over window_manager so the controller can be unit tested without
/// a real plugin channel.
abstract class DesktopWindowAdapter {
  Future<void> ensureInitialized();

  /// Must run before any window shape call. On Windows the plugin's
  /// taskbar_ COM pointer is null until waitUntilReadyToShow() runs, and
  /// setSkipTaskbar() dereferences it without a null check (native crash).
  Future<void> ensureReady();

  Future<void> apply(DesktopWindowStyle style);
  Future<Offset> getPosition();
  Future<Size> getSize();

  /// 窗口所在显示器的工作区（已扣掉菜单栏与程序坞/任务栏），坐标系与
  /// [apply] 的 position 一致（原点在主屏左上角）。用于把从组件放大的
  /// 完全模式窗口摆回可见区域。拿不到时返回 null，调用方退化成「不动位置」。
  Future<Rect?> getWorkArea();

  Future<void> startDragging();
  Future<void> startResizing(ResizeEdge edge);

  /// Freezes the window in place: no dragging and no edge resizing. The size
  /// bounds are frozen together by passing the same value twice.
  Future<void> setLocked({
    required bool locked,
    required Size minSize,
    required Size maxSize,
  });

  /// Whether this host can paint a native blurred backdrop *at all*. This is a
  /// capability, independent of the user's preference: macOS always has
  /// NSVisualEffectView, Windows only when the runner's acrylic probe succeeds.
  bool get supportsNativeGlass;

  /// Whether the platform wants the backdrop on by default. macOS ships frosted
  /// glass; Windows is opt-in because the acrylic material can be dropped by
  /// DWM on some machines, and an opaque card is the safe default.
  bool get glassOnByDefault;

  /// Asks the runner whether the material is usable. Windows probes OS build,
  /// DWM composition and the "transparency effects" switch; macOS answers from
  /// a constant, so this is a no-op there.
  Future<void> probeGlass();

  /// Turns the window's frosted backdrop on (widget mode) or restores the
  /// opaque system window (full app). [frost] is 0.05..1.0 for macOS
  /// (`alphaValue`); [tint] is 0..1 for Windows (how dense the dark smoke is
  /// over the blurred wallpaper). Each platform ignores the other's value.
  /// Returns whether the material is now actually visible.
  Future<bool> setWidgetGlass({
    required bool enabled,
    required double frost,
    required bool dark,
    required double tint,
  });

  /// Whether the native `startResizing` loop exists on this platform.
  /// window_manager implements it on Windows only; macOS has no plugin method,
  /// so the widget must not show resize handles there (calling it throws
  /// MissingPluginException). macOS relies on the native NSWindow edge instead.
  bool get supportsResize;

  /// macOS draws a title bar but window_manager cannot restore a reliably
  /// draggable one after the frameless widget round-trip (it leaves the window
  /// non-opaque with a clear background), so the full app needs its own drag
  /// surface that calls `startDragging()`. Windows keeps its native title bar.
  bool get dragsFromContent;
}

class WindowManagerAdapter implements DesktopWindowAdapter {
  WindowManagerAdapter({DesktopHost? host})
    : _host = host ?? detectDesktopHost();

  final DesktopHost _host;

  /// Only Windows has a taskbar icon to hide. On macOS the same plugin call
  /// maps to `NSApp.setActivationPolicy(.accessory)`, which removes the whole
  /// app from the Dock and Cmd+Tab — users would think the app quit. Keep the
  /// Dock icon on macOS and only hide the Windows taskbar button.
  bool get skipTaskbar => _host == DesktopHost.windows;

  /// macOS only. The widget window is genuinely translucent (frosted glass),
  /// so the card can actually look transparent. window_manager 0.5.2 also
  /// leaves isOpaque = false after setTitleBarStyle(normal), so both modes
  /// are declared explicitly by the runner.
  static const _appearanceChannel = MethodChannel(
    'caldav_free/window_appearance',
  );

  @override
  bool get supportsNativeGlass =>
      _host == DesktopHost.macos ||
      (_host == DesktopHost.windows && _acrylicAvailable);

  /// True once the Windows runner confirmed it can paint the acrylic material.
  /// Kept separate from [supportsNativeGlass] so the controller can express the
  /// user's preference on top of the capability.
  bool _acrylicAvailable = false;

  /// macOS ships frosted glass. Windows now defaults to acrylic as well: the
  /// runner extends the frame into the client area, which is what made the
  /// material actually paint (before that the toggle was a no-op on the
  /// frameless window and looked like "nothing happens"). If the material is
  /// refused, the adapter drops the capability and the card falls back to the
  /// opaque panel by itself.
  @override
  bool get glassOnByDefault =>
      _host == DesktopHost.macos || _host == DesktopHost.windows;

  @override
  Future<void> probeGlass() async {
    if (_host != DesktopHost.windows) return;
    try {
      _acrylicAvailable =
          await _appearanceChannel.invokeMethod<bool>('glassSupported') ??
          false;
    } catch (error) {
      // An older runner has no such method. The card keeps its opaque backing;
      // losing the blur must never break the widget.
      debugPrint('window glass probe failed: $error');
      _acrylicAvailable = false;
    }
  }

  @override
  Future<bool> setWidgetGlass({
    required bool enabled,
    required double frost,
    required bool dark,
    required double tint,
  }) async {
    if (_host != DesktopHost.macos && _host != DesktopHost.windows) {
      return false;
    }
    try {
      final applied = await _appearanceChannel.invokeMethod<bool>('setGlass', {
        'enabled': enabled,
        'frost': frost,
        'dark': dark,
        'tint': tint,
      });
      // Only a successful *enable* proves the material works. Disabling always
      // returns false on Windows, and that must not clear the capability.
      if (_host == DesktopHost.windows && enabled) {
        _acrylicAvailable = applied ?? false;
      }
      return _host == DesktopHost.macos ? enabled : (applied ?? false);
    } catch (error) {
      // A cosmetic call must never block a mode switch.
      debugPrint('window appearance channel failed: $error');
      return false;
    }
  }

  @override
  bool get supportsResize => _host == DesktopHost.windows;

  /// The full app is draggable from blank content on macOS only; Windows has a
  /// normal title bar that already does this.
  @override
  bool get dragsFromContent => _host == DesktopHost.macos;

  @override
  Future<void> ensureInitialized() => windowManager.ensureInitialized();

  @override
  Future<void> ensureReady() => windowManager.waitUntilReadyToShow();

  @override
  Future<void> apply(DesktopWindowStyle style) async {
    if (style.widgetMode) {
      await windowManager.setAsFrameless();
      await windowManager.setAlwaysOnTop(true);
      if (skipTaskbar) await windowManager.setSkipTaskbar(true);
      // The frosted backdrop is applied right after this call by the
      // controller (it owns the opacity/theme values), so the window and the
      // Dart tree switch to glass in the same frame.
      // Resizable must stay true: on Windows the resize edges rely on the
      // WS_THICKFRAME style, which setResizable(false) strips. The explicit
      // min/max below constrain the size instead.
      await windowManager.setResizable(true);
      if (style.minSize != null) {
        await windowManager.setMinimumSize(style.minSize!);
      }
      if (style.maxSize != null) {
        await windowManager.setMaximumSize(style.maxSize!);
      }
      await windowManager.setSize(style.size);
      if (style.position != null) {
        await windowManager.setPosition(style.position!);
      }
      await _applyCornerRegion(style.cornerRadius);
      return;
    }
    await _restoreTitleBar();
    // That call leaves isOpaque = false with a clear background, which makes
    // the full app's title bar washed out. Restore an opaque system window.
    await setWidgetGlass(enabled: false, frost: 1, dark: false, tint: 1);
    await windowManager.setAlwaysOnTop(false);
    if (skipTaskbar) await windowManager.setSkipTaskbar(false);
    // Leaving the widget must drop every lock a pinned card installed:
    // movable/resizable flags and the frozen min == max bounds. Restoring them
    // one by one leaves a window that cannot be moved or grown when the user
    // jumps to the full app while the widget is pinned.
    await setLocked(locked: false, minSize: _appMinSize, maxSize: _appMaxSize);
    await windowManager.setSize(style.size);
    // Size first, position second: setSize keeps the old origin, so a resize
    // alone would drag the grown window off the bottom-right corner. The
    // explicit position is what puts the full app back inside the screen.
    if (style.position != null) {
      await windowManager.setPosition(style.position!);
    }
    // The region is window-space and survives a resize, so the full app must
    // clear it or it would keep the card's rounded corners.
    await _applyCornerRegion(0);
  }

  /// Restores a normal titled window when leaving the widget.
  ///
  /// Do NOT call `window_manager.setTitleBarStyle(TitleBarStyle.normal)` on
  /// macOS: its implementation force-unwraps
  /// `(standardWindowButton(.closeButton)?.superview)!.superview!`, and once the
  /// widget hid the title bar view that chain can be nil — Swift then traps with
  /// "Unexpectedly found nil" and kills the process (no Dart-side catch can save
  /// it). The runner implements the same transition with optional chaining and
  /// also puts `.titled` / `.resizable` back, so the full app can never return
  /// as a borderless window either. Windows keeps the plugin call, its title bar
  /// is real.
  Future<void> _restoreTitleBar() async {
    if (_host == DesktopHost.windows) {
      await windowManager.setTitleBarStyle(TitleBarStyle.normal);
      return;
    }
    try {
      await _appearanceChannel.invokeMethod<bool>('restoreTitleBar');
    } catch (error) {
      // Cosmetic: an older runner has no such method. The content drag surface
      // still moves the window, and nothing about the switch depends on it.
      debugPrint('window chrome channel failed: $error');
    }
  }

  /// Cuts the window into a rounded rectangle so the card's rounded corners are
  /// not surrounded by the raw rectangular window background. Windows only:
  /// macOS rounds its own windows.
  Future<void> _applyCornerRegion(double radius) async {
    if (_host != DesktopHost.windows) return;
    try {
      await _appearanceChannel.invokeMethod<bool>('setWindowRegion', {
        'radius': radius,
      });
    } catch (error) {
      // Cosmetic: an older runner does not know the method, and the card keeps
      // its own ClipRRect. Never block the mode switch.
      debugPrint('window region channel failed: $error');
    }
  }

  @override
  Future<Rect?> getWorkArea() async {
    try {
      final position = await windowManager.getPosition();
      final size = await windowManager.getSize();
      final center = position + Offset(size.width / 2, size.height / 2);
      final displays = await screenRetriever.getAllDisplays();
      final areas = displays
          .map(_displayArea)
          .whereType<Rect>()
          .toList(growable: false);
      if (areas.isEmpty) return null;
      for (final area in areas) {
        if (area.contains(center)) return area;
      }
      // Multi-display pick failed (e.g. the window straddles two screens):
      // fall back to the primary display so the window still has a home.
      return _displayArea(await screenRetriever.getPrimaryDisplay()) ??
          areas.first;
    } catch (error) {
      debugPrint('desktop widget work area failed: $error');
      return null;
    }
  }

  /// Visible frame of one display in the same top-left space as
  /// `window_manager`'s positions. Both plugins compute it from
  /// `NSScreen.screens[0].height` (macOS) / rcWork (Windows), so they agree.
  static Rect? _displayArea(Display display) {
    final visiblePosition = display.visiblePosition;
    final visibleSize = display.visibleSize;
    if (visiblePosition != null &&
        visibleSize != null &&
        visibleSize.width > 0 &&
        visibleSize.height > 0) {
      return Rect.fromLTWH(
        visiblePosition.dx,
        visiblePosition.dy,
        visibleSize.width,
        visibleSize.height,
      );
    }
    if (display.size.width <= 0 || display.size.height <= 0) return null;
    return Offset.zero & display.size;
  }

  @override
  Future<void> startResizing(ResizeEdge edge) async {
    // Defense in depth: the widget hides resize handles where this is false,
    // but a stale hot-reloaded tree could still call in. Skip the channel call
    // instead of throwing MissingPluginException every pointer down.
    if (!supportsResize) return;
    await windowManager.startResizing(edge);
  }

  @override
  Future<Offset> getPosition() => windowManager.getPosition();

  @override
  Future<Size> getSize() => windowManager.getSize();

  @override
  Future<void> startDragging() => windowManager.startDragging();

  @override
  Future<void> setLocked({
    required bool locked,
    required Size minSize,
    required Size maxSize,
  }) async {
    // window_manager 0.5.2 implements setMovable on macOS only: the Windows
    // handler falls through to result->NotImplemented(), so calling it throws
    // MissingPluginException and aborts the whole shape switch (the app then
    // never gets its size back, and a widget never gets shaped). Windows drags
    // a frameless window through our own startDragging() call, which the
    // controller already refuses while pinned, so skipping it is safe.
    if (_host == DesktopHost.macos) {
      await windowManager.setMovable(!locked);
    }
    // A locked card must not resize either: dropping .resizable removes the
    // macOS edge and the Windows WS_THICKFRAME the resize loop needs.
    await windowManager.setResizable(!locked);
    // Maximum before minimum: the pinned state leaves max == the widget height,
    // so raising the minimum first would push min above max for a moment and
    // AppKit/Win32 would clamp the window to the wrong bounds.
    await windowManager.setMaximumSize(maxSize);
    await windowManager.setMinimumSize(minSize);
  }
}

/// No-op adapter used on mobile and in widget tests.
class NoopDesktopWindowAdapter implements DesktopWindowAdapter {
  @override
  Future<void> ensureInitialized() async {}

  @override
  Future<void> ensureReady() async {}

  @override
  Future<void> apply(DesktopWindowStyle style) async {}

  @override
  Future<Offset> getPosition() async => Offset.zero;

  @override
  Future<Size> getSize() async => DesktopWidgetController.defaultAppSize;

  @override
  Future<Rect?> getWorkArea() async => null;

  @override
  Future<void> startDragging() async {}

  @override
  Future<void> startResizing(ResizeEdge edge) async {}

  @override
  Future<void> setLocked({
    required bool locked,
    required Size minSize,
    required Size maxSize,
  }) async {}

  @override
  bool get supportsNativeGlass => false;

  @override
  bool get glassOnByDefault => false;

  @override
  Future<void> probeGlass() async {}

  @override
  Future<bool> setWidgetGlass({
    required bool enabled,
    required double frost,
    required bool dark,
    required double tint,
  }) async => false;

  @override
  bool get supportsResize => false;

  @override
  bool get dragsFromContent => false;
}

/// Owns the single-window dual-mode state: a compact transparent desktop
/// widget and the full application are the same Flutter window.
class DesktopWidgetController extends ChangeNotifier {
  DesktopWidgetController(
    this._store, {
    DesktopWindowAdapter? adapter,
    bool? enabled,
    DesktopHost? host,
  }) : _adapter = adapter ?? adapterForHost(host ?? detectDesktopHost()),
       _enabled = enabled ?? enabledForHost(host ?? detectDesktopHost()) {
    // Default to the platform's own choice before any persisted preference is
    // read, so a controller used without initialize() still mirrors it.
    _glassPreferred = _adapter.glassOnByDefault;
  }

  /// Both desktop shells use the same single-window dual-mode implementation.
  /// Mobile keeps the no-op adapter so the feature stays hidden there.
  static DesktopWindowAdapter adapterForHost(DesktopHost host) =>
      host == DesktopHost.windows || host == DesktopHost.macos
      ? WindowManagerAdapter(host: host)
      : NoopDesktopWindowAdapter();

  static bool enabledForHost(DesktopHost host) => host != DesktopHost.other;

  static const modeKey = 'desktop_widget_mode';
  static const positionKey = 'desktop_widget_position';

  /// 完全模式窗口的位置。跟 [positionKey]（组件卡片的位置）分开存：
  /// 两者尺寸差 3 倍，共用一份坐标必然有一边贴到屏幕角上。
  static const appPositionKey = 'desktop_widget_app_position';
  static const appSizeKey = 'desktop_widget_app_size';
  static const widgetSizeKey = 'desktop_widget_size';
  static const pinnedKey = 'desktop_widget_pinned';
  static const opacityKey = 'desktop_widget_opacity';

  /// User preference for the native blurred backdrop. Absent means "whatever
  /// the platform prefers" (both desktop hosts now prefer it on).
  static const glassKey = 'desktop_widget_glass';

  /// The Windows material implementation version. Earlier builds applied the
  /// acrylic successfully but painted nothing (the frame was never extended),
  /// so a stored "off" was really an escape from a no-op. A missing or old
  /// revision resets the preference to the platform default once.
  static const glassRevisionKey = 'desktop_widget_glass_rev';
  static const glassRevision = '2';

  /// [widgetOpacity] is the card's *solidness*: 1 means fully opaque, 0 means
  /// the card's own background is gone. The UI slider exposes the inverse
  /// ([widgetTransparency]) because "透明度 100%" must mean most see-through.
  /// 0 is allowed: on macOS the window itself is frosted glass, so a fully
  /// transparent card still shows a blurred (never recognisable) desktop, and
  /// the rounded outline keeps a minimum visibility. The default sits well
  /// below 1.0 now that both desktop hosts paint a real backdrop: at 0.85 the
  /// card was effectively solid and the slider had nothing left to show.
  static const defaultWidgetOpacity = 0.60;
  static const minWidgetOpacity = 0.0;
  static const maxWidgetOpacity = 1.0;

  /// 磨砂浓度下限（卡片实心时的值）。**不能低于 ~0.8**：NSVisualEffectView
  /// 的 alphaValue 不是「透明度」旋钮，低于它时模糊会整体塌掉、直接露出
  /// 原始桌面（实测 0.4 时桌面文件名、图标缩略图都清晰可读）。所以磨砂只在
  /// 0.45..1.0 之间随实心度变化，可见区间其实只有接近 1.0 的那一小段。
  static const minFrost = 0.45;

  /// 100% 透明时的磨砂值：必须是满强度，否则壁纸原图会露出来。
  static const maxFrost = 1.0;

  static const widgetSize = Size(340, 268);
  static const minWidgetSize = Size(260, 200);
  static const maxWidgetSize = Size(720, 560);
  static const defaultAppSize = Size(1100, 760);

  /// Corner radius of the card, in logical pixels. Shared with the window
  /// region on Windows so both curves line up.
  static const widgetCornerRadius = 14.0;

  /// Radius the card must use while the native glass is on. Windows rounds a
  /// glass window through `DWMWA_WINDOW_CORNER_PREFERENCE`, whose only option
  /// is a fixed 8 DIP arc, and DWM ignores the exact-radius window region once
  /// the frame is extended over the client area. Drawing the card's own curve
  /// at 8 keeps its outline and the window edge on the same arc instead of
  /// leaving a clipped, un-outlined corner.
  static const widgetGlassCornerRadius = 8.0;

  final LocalStore _store;
  final DesktopWindowAdapter _adapter;
  final bool _enabled;

  bool isWidgetMode = false;

  /// Pinned means the card is frozen in place: no dragging, no resizing.
  bool isPinned = false;

  /// Solidness of the widget card's own surface. The window behind it is an
  /// opaque in-app backing layer, never the desktop, so this can reach 0.
  double widgetOpacity = defaultWidgetOpacity;

  /// What the slider shows: 0% = solid card, 100% = fully see-through card.
  double get widgetTransparency => 1.0 - widgetOpacity;

  /// 交给原生玻璃的磨砂浓度：越透明越浓，保证 100% 透明时壁纸只剩光斑、
  /// 绝不露出原图（alphaValue 偏低会直接让模糊失效，见 [minFrost]）。
  double get widgetFrost =>
      minFrost + (maxFrost - minFrost) * widgetTransparency;

  /// macOS draws a real frosted backdrop behind the window, so a transparent
  /// card is genuinely see-through. Also true on Windows once the runner's
  /// acrylic probe succeeded *and* the user turned the effect on.
  bool get supportsNativeGlass =>
      _adapter.supportsNativeGlass && _glassPreferred;

  /// Whether the platform offers a native backdrop at all. The settings entry
  /// for it only shows when this is true.
  bool get canOfferGlass => _adapter.supportsNativeGlass;

  /// Mirrors [DesktopWindowAdapter.glassOnByDefault] until the user decides.
  bool _glassPreferred = false;

  /// Windows accent tint 的 alpha —— 这是「深色烟熏」的唯一来源。
  ///
  /// 之前用系统材质 DWMSBT，它不能染色、浓度由系统的浅色/深色模式决定，
  /// 于是浅色 Windows 上给一块乳白板，Dart 只能再叠 0.30 的黑去压，结果
  /// 整卡固定在中灰、壁纸完全透不出来（实机取样背景是 RGB(105,110,108)，
  /// 一片平色）。现在改由 accent acrylic 染色：0.34 起步，壁纸的颜色和明暗
  /// 都能看见；越往实心方向 tint 越浓，到 100% 实心时接近不透。
  ///
  /// 0.34 的下限是白字的可读性底线 —— 再薄，浅色壁纸上白字就浮不住了。
  double get widgetTintAlpha => 0.34 + 0.42 * widgetOpacity;

  /// Turns the native backdrop on/off and persists the choice. On macOS this
  /// toggles the frosted material; on Windows it toggles the acrylic one.
  Future<void> setNativeGlass(bool value) async {
    if (!_adapter.supportsNativeGlass || _glassPreferred == value) return;
    _glassPreferred = value;
    notifyListeners();
    await _store.putMeta(glassKey, value ? '1' : '0');
    await syncGlass();
  }

  /// 玻璃外观。默认深色烟熏：浅色材质在深色壁纸上是一块乳白板，暗色材质
  /// 才能把壁纸颜色「透」出来，同时细节仍然被模糊掉。
  bool _dark = true;

  bool get enabled => _enabled;

  /// Drives whether the widget card draws its own resize handles. False on
  /// macOS, where the native resize loop is unavailable.
  bool get supportsResize => _adapter.supportsResize;

  /// Whether the full app should wrap its content in a window-drag surface.
  bool get dragsFromContent => _adapter.dragsFromContent;

  /// Reads the persisted mode only. Window shape changes are deferred to
  /// [applyWindowStateAfterFirstFrame], because window_manager's Windows
  /// implementation touches the native HWND before it is ready and will
  /// terminate the process if called during app startup.
  Future<void> initialize() async {
    if (!_enabled) return;
    isWidgetMode = (await _store.metaValue(modeKey)) == '1';
    isPinned = (await _store.metaValue(pinnedKey)) == '1';
    widgetOpacity = _readOpacity(await _store.metaValue(opacityKey));
    // A glass preference saved by an older runner is not trustworthy: the
    // material used to be invisible, so "off" was the only sane choice.
    final revision = await _store.metaValue(glassRevisionKey);
    final staleGlass = revision != glassRevision;
    if (staleGlass) await _store.putMeta(glassRevisionKey, glassRevision);
    final glassRaw = staleGlass ? null : await _store.metaValue(glassKey);
    _glassPreferred = glassRaw == null
        ? _adapter.glassOnByDefault
        : glassRaw == '1';
    notifyListeners();
  }

  /// Slider drag: update the UI only. A native resize taught us that writing
  /// SQLite on every frame janks the main thread on macOS, so the value is
  /// persisted once in [commitWidgetOpacity] when the gesture ends.
  void previewWidgetOpacity(double value) {
    final clamped = value.clamp(minWidgetOpacity, maxWidgetOpacity);
    if (widgetOpacity == clamped) return;
    widgetOpacity = clamped;
    notifyListeners();
  }

  Future<void> commitWidgetOpacity() async {
    await _store.putMeta(opacityKey, widgetOpacity.toStringAsFixed(3));
    // Frost density follows the slider. Persisting happens once per gesture,
    // so the native call rides along instead of firing on every drag frame.
    await syncGlass();
  }

  /// Pushes the backdrop state to the runner. [dark] picks the vibrancy
  /// material (dark smoked glass vs light milky glass); the card theme follows
  /// the same choice so text keeps contrast. On Windows the slider drives
  /// [widgetTintAlpha] instead of the (macOS-only) frost value.
  Future<void> syncGlass({bool? dark}) async {
    if (!_enabled) return;
    if (dark != null) _dark = dark;
    if (!canOfferGlass) return;
    final capableBefore = canOfferGlass;
    try {
      await _adapter.setWidgetGlass(
        enabled: isWidgetMode && _glassPreferred,
        frost: widgetFrost,
        dark: _dark,
        tint: widgetTintAlpha,
      );
    } catch (error) {
      // Cosmetic only: never let a window call block a mode switch.
      debugPrint('desktop widget glass failed: $error');
    }
    // A failing native enable() drops the capability (Windows acrylic can be
    // refused by DWM). Tell the tree so the card falls back to its opaque
    // backing instead of painting white text over a black window.
    if (canOfferGlass != capableBefore) notifyListeners();
  }

  /// One-shot setter for non-interactive callers (settings, tests).
  Future<void> setWidgetOpacity(double value) async {
    previewWidgetOpacity(value);
    await commitWidgetOpacity();
  }

  /// Must be called after the first frame, when the native window exists.
  Future<void> applyWindowStateAfterFirstFrame() async {
    if (!_enabled) return;
    // Probe before shaping: the runner knows whether acrylic is usable, and the
    // card's theme (dark smoke vs light panel) depends on the answer.
    final capableBefore = canOfferGlass;
    await _adapter.probeGlass();
    if (canOfferGlass != capableBefore) notifyListeners();
    try {
      await _adapter.ensureInitialized();
      await _adapter.ensureReady();
      if (isWidgetMode) {
        await _apply(restorePosition: true);
      } else {
        // 完全模式的旧位置可能来自一块已经拔掉的显示器，启动时若不收回
        // 可见区域，窗口会整块落在屏幕外（用户既看不到也拖不回来）。
        await _apply(position: await fullAppPosition(centerWhenUnknown: false));
      }
      // A pin survives restarts, so re-freeze the restored window.
      if (isWidgetMode && isPinned) await _lock();
    } catch (error) {
      // 形状是装饰性的：它失败也不能把玻璃一起跳过。之前两步写在同一个
      // try 之外，window_manager 在形状那一步出错时 syncGlass 永远执行不到，
      // 窗口就一直停在不透明状态，滑块怎么拖都没反应。
      debugPrint('desktop widget window apply failed: $error');
    }
    // 形状必须在玻璃之前：setAsFrameless() 内部会把 isOpaque 置回 true，
    // 反过来的话刚设好的透明会被它覆盖。
    await syncGlass();
  }

  Future<void> setPinned(bool value) async {
    if (!_enabled || isPinned == value) return;
    isPinned = value;
    notifyListeners();
    await _store.putMeta(pinnedKey, value ? '1' : '0');
    if (!isWidgetMode) return;
    // Capture the size the user chose before clamping the window to it.
    if (value) await persistResizedSize();
    try {
      if (value) {
        await _lock();
      } else {
        await _adapter.setLocked(
          locked: false,
          minSize: minWidgetSize,
          maxSize: maxWidgetSize,
        );
      }
    } catch (error) {
      debugPrint('desktop widget pin failed: $error');
    }
  }

  /// Freezes the window at its current size: min == max means nothing can
  /// resize it, and the adapter also clears the movable/resizable flags.
  Future<void> _lock() async {
    final size = await _adapter.getSize();
    await _adapter.setLocked(locked: true, minSize: size, maxSize: size);
  }

  Future<void> setWidgetMode(bool value) async {
    if (!_enabled || isWidgetMode == value) return;
    // Update the logical mode first: the UI must always follow the user's
    // action even if a native window call fails. A stuck window API must not
    // leave the app showing the old surface ("open full app does nothing").
    isWidgetMode = value;
    notifyListeners();
    try {
      if (value) {
        // Leaving the full app: remember both the size and the spot it was at,
        // so opening it again does not strand it in the card's corner.
        final size = await _adapter.getSize();
        final position = await _adapter.getPosition();
        await _store.putMeta(
          appSizeKey,
          '${size.width.toInt()},${size.height.toInt()}',
        );
        await _store.putMeta(
          appPositionKey,
          '${position.dx.toInt()},${position.dy.toInt()}',
        );
      } else {
        final position = await _adapter.getPosition();
        await _store.putMeta(
          positionKey,
          '${position.dx.toInt()},${position.dy.toInt()}',
        );
      }
      await _store.putMeta(modeKey, value ? '1' : '0');
      // Leaving a pinned card: release the frozen min == max bounds first so a
      // failure later in the shape switch can never strand the full app inside
      // a 340x268 window it cannot move or resize.
      if (!value && isPinned) {
        await _adapter.setLocked(
          locked: false,
          minSize: _appMinSize,
          maxSize: _appMaxSize,
        );
      }
      if (value) {
        await _apply(restorePosition: true);
      } else {
        // The card is 340x268; growing it in place keeps that top-left corner
        // as the anchor, so the app ends up off-centre and half of it hangs
        // outside the screen (under the menu bar/Dock). Give the full app its
        // own position instead of inheriting the card's.
        await _apply(position: await fullAppPosition());
      }
      // Glass on/off must land in the same switch as the window shape,
      // otherwise the widget shows a transparent window over an opaque app
      // background for a frame, or the reverse when leaving.
      await syncGlass();
      // Re-entering a pinned widget: freeze it again at the restored shape.
      if (value && isPinned) await _lock();
    } catch (error) {
      // Window shape is cosmetic; never let it block a mode switch.
      debugPrint('desktop widget window apply failed: $error');
    }
  }

  Future<void> startDragging() async {
    // Only a visible pinned card refuses to move; the full app still drags.
    if (_pinActive) return;
    await _adapter.startDragging();
  }

  /// Called from a resize handle on the widget card. The native resize loop
  /// runs inside window_manager; [persistResizedSize] stores the final size.
  Future<void> startResizing(ResizeEdge edge) async {
    if (_pinActive) return;
    await _adapter.startResizing(edge);
  }

  /// Whether the card should draw its resize handles: only where the native
  /// resize loop exists and the user has not pinned the card in place.
  bool get showResizeHandles => supportsResize && !_pinActive;

  /// A pin only freezes the window while the card is on screen. Keeping the
  /// guard mode-scoped matters: the full app (and its macOS content drag
  /// surface) shares the same window and must stay free to move and resize
  /// after the user jumps out of a pinned card.
  bool get _pinActive => isWidgetMode && isPinned;

  /// Reads the actual window size after a native resize and clamps/stores it
  /// so the next launch restores what the user chose.
  Future<void> persistResizedSize() async {
    if (!_enabled || !isWidgetMode) return;
    final size = await _adapter.getSize();
    final clamped = Size(
      size.width.clamp(minWidgetSize.width, maxWidgetSize.width),
      size.height.clamp(minWidgetSize.height, maxWidgetSize.height),
    );
    await _store.putMeta(
      widgetSizeKey,
      '${clamped.width.toInt()},${clamped.height.toInt()}',
    );
  }

  Future<void> _apply({bool restorePosition = false, Offset? position}) async {
    Offset? target = position;
    if (target == null && restorePosition) {
      // Each mode keeps its own coordinates: restoring the card's corner as
      // the app's origin is exactly the bug this split fixes.
      target = _readOffset(
        await _store.metaValue(isWidgetMode ? positionKey : appPositionKey),
      );
    }
    final size = await _targetSize();
    Size? minSize;
    Size? maxSize;
    if (isWidgetMode) {
      minSize = minWidgetSize;
      maxSize = maxWidgetSize;
      // A remembered card spot can point at a monitor that is gone (unplugged,
      // rearranged, or a virtual display driver). The card also hides its
      // taskbar button, so a window placed off-screen has no way back and the
      // mode switch looks like "nothing happened". Pull it into the visible
      // work area of the display that currently holds the window.
      final area = await _adapter.getWorkArea();
      if (area != null) target = fitInside(size, area, preferred: target);
    }
    await _adapter.apply(
      DesktopWindowStyle(
        widgetMode: isWidgetMode,
        size: size,
        position: target,
        minSize: minSize,
        maxSize: maxSize,
        // Matches the card's ClipRRect radius so the window edge and the card
        // outline sit on the same curve.
        cornerRadius: isWidgetMode ? widgetCornerRadius : 0,
      ),
    );
  }

  Future<Size> _targetSize() async => isWidgetMode
      ? _readWidgetSize(await _store.metaValue(widgetSizeKey))
      : _readSize(await _store.metaValue(appSizeKey));

  /// 完全模式窗口应该出现的位置。优先回到上次完全模式所在的位置（用户
  /// 自己拖过就尊重它），没有记录或记录已经越界时落在工作区正中。
  /// [centerWhenUnknown] 传 false 表示「没有记录就别动窗口」——启动时系统
  /// 已经给了一个位置，没必要强行搬到中间。
  Future<Offset?> fullAppPosition({bool centerWhenUnknown = true}) async {
    final saved = _readOffset(await _store.metaValue(appPositionKey));
    final area = await _adapter.getWorkArea();
    if (area == null) return saved;
    if (saved == null && !centerWhenUnknown) return null;
    return fitInside(await _targetSize(), area, preferred: saved);
  }

  /// 把 [size] 的窗口摆进 [area]，同时保证整窗可见。[preferred] 为 null 时
  /// 居中，传入但越界时贴边收进来（多显示器拔掉、分辨率先变小都会走到）。
  @visibleForTesting
  static Offset fitInside(Size size, Rect area, {Offset? preferred}) {
    final width = math.min(size.width, area.width);
    final height = math.min(size.height, area.height);
    final dx = preferred?.dx ?? area.left + (area.width - width) / 2;
    final dy = preferred?.dy ?? area.top + (area.height - height) / 2;
    return Offset(
      dx.clamp(area.left, area.right - width),
      dy.clamp(area.top, area.bottom - height),
    );
  }

  static double _readOpacity(String? raw) {
    if (raw == null) return defaultWidgetOpacity;
    final value = double.tryParse(raw);
    if (value == null) return defaultWidgetOpacity;
    return value.clamp(minWidgetOpacity, maxWidgetOpacity);
  }

  static Size _readWidgetSize(String? raw) {
    if (raw == null) return widgetSize;
    final parts = raw.split(',');
    if (parts.length != 2) return widgetSize;
    final w = double.tryParse(parts[0]);
    final h = double.tryParse(parts[1]);
    if (w == null || h == null) return widgetSize;
    return Size(
      w.clamp(minWidgetSize.width, maxWidgetSize.width),
      h.clamp(minWidgetSize.height, maxWidgetSize.height),
    );
  }

  static Offset? _readOffset(String? raw) {
    if (raw == null) return null;
    final parts = raw.split(',');
    if (parts.length != 2) return null;
    final x = double.tryParse(parts[0]);
    final y = double.tryParse(parts[1]);
    if (x == null || y == null) return null;
    return Offset(x, y);
  }

  static Size _readSize(String? raw) {
    if (raw == null) return defaultAppSize;
    final parts = raw.split(',');
    if (parts.length != 2) return defaultAppSize;
    final w = double.tryParse(parts[0]);
    final h = double.tryParse(parts[1]);
    if (w == null || h == null || w < 640 || h < 480) return defaultAppSize;
    return Size(w, h);
  }
}
