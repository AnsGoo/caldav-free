import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:window_manager/window_manager.dart';

import '../data/db/local_store.dart';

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

/// The two window shapes used by the Windows desktop widget.
class DesktopWindowStyle {
  const DesktopWindowStyle({
    required this.widgetMode,
    required this.size,
    this.position,
  });

  final bool widgetMode;
  final Size size;
  final Offset? position;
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
  Future<void> startDragging();
}

class WindowManagerAdapter implements DesktopWindowAdapter {
  @override
  Future<void> ensureInitialized() => windowManager.ensureInitialized();

  @override
  Future<void> ensureReady() => windowManager.waitUntilReadyToShow();

  @override
  Future<void> apply(DesktopWindowStyle style) async {
    if (style.widgetMode) {
      await windowManager.setAsFrameless();
      await windowManager.setAlwaysOnTop(true);
      await windowManager.setSkipTaskbar(true);
      await windowManager.setBackgroundColor(Colors.transparent);
      await windowManager.setResizable(false);
      // The full app enforces a 640x480 minimum. Windows clamps setSize() to
      // that minimum, so a widget would stay full-sized and its compact layout
      // would scatter across a large window. Clear the floor before shrinking.
      await windowManager.setMinimumSize(const Size(0, 0));
      await windowManager.setSize(style.size);
      if (style.position != null) {
        await windowManager.setPosition(style.position!);
      }
      return;
    }
    await windowManager.setTitleBarStyle(TitleBarStyle.normal);
    await windowManager.setAlwaysOnTop(false);
    await windowManager.setSkipTaskbar(false);
    await windowManager.setResizable(true);
    await windowManager.setMinimumSize(const Size(640, 480));
    await windowManager.setSize(style.size);
  }

  @override
  Future<Offset> getPosition() => windowManager.getPosition();

  @override
  Future<Size> getSize() => windowManager.getSize();

  @override
  Future<void> startDragging() => windowManager.startDragging();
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
  Future<void> startDragging() async {}
}

/// Owns the single-window dual-mode state: a compact transparent desktop
/// widget and the full application are the same Flutter window.
class DesktopWidgetController extends ChangeNotifier {
  DesktopWidgetController(
    this._store, {
    DesktopWindowAdapter? adapter,
    bool? enabled,
  }) : _adapter =
           adapter ??
           (Platform.isWindows
               ? WindowManagerAdapter()
               : NoopDesktopWindowAdapter()),
       _enabled = enabled ?? Platform.isWindows;

  static const modeKey = 'desktop_widget_mode';
  static const positionKey = 'desktop_widget_position';
  static const appSizeKey = 'desktop_widget_app_size';
  static const widgetSize = Size(340, 268);
  static const defaultAppSize = Size(1100, 760);

  final LocalStore _store;
  final DesktopWindowAdapter _adapter;
  final bool _enabled;

  bool isWidgetMode = false;
  bool get enabled => _enabled;

  /// Reads the persisted mode only. Window shape changes are deferred to
  /// [applyWindowStateAfterFirstFrame], because window_manager's Windows
  /// implementation touches the native HWND before it is ready and will
  /// terminate the process if called during app startup.
  Future<void> initialize() async {
    if (!_enabled) return;
    isWidgetMode = (await _store.metaValue(modeKey)) == '1';
    notifyListeners();
  }

  /// Must be called after the first frame, when the native window exists.
  Future<void> applyWindowStateAfterFirstFrame() async {
    if (!_enabled) return;
    await _adapter.ensureInitialized();
    await _adapter.ensureReady();
    await _apply(restorePosition: true);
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
        final size = await _adapter.getSize();
        await _store.putMeta(
          appSizeKey,
          '${size.width.toInt()},${size.height.toInt()}',
        );
      } else {
        final position = await _adapter.getPosition();
        await _store.putMeta(
          positionKey,
          '${position.dx.toInt()},${position.dy.toInt()}',
        );
      }
      await _store.putMeta(modeKey, value ? '1' : '0');
      await _apply(restorePosition: value);
    } catch (error) {
      // Window shape is cosmetic; never let it block a mode switch.
      debugPrint('desktop widget window apply failed: $error');
    }
  }

  Future<void> startDragging() => _adapter.startDragging();

  Future<void> _apply({required bool restorePosition}) async {
    Offset? position;
    if (restorePosition) {
      position = _readOffset(await _store.metaValue(positionKey));
    }
    final size = isWidgetMode
        ? widgetSize
        : _readSize(await _store.metaValue(appSizeKey));
    await _adapter.apply(
      DesktopWindowStyle(
        widgetMode: isWidgetMode,
        size: size,
        position: position,
      ),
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
