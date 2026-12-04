import 'package:caldav_free/data/db/local_store.dart';
import 'package:caldav_free/platform/desktop_widget_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeAdapter implements DesktopWindowAdapter {
  final List<DesktopWindowStyle> styles = <DesktopWindowStyle>[];
  final List<String> calls = <String>[];
  int ensureCount = 0;
  int dragCount = 0;
  Offset position = const Offset(200, 150);
  Size size = const Size(900, 700);

  @override
  Future<void> ensureInitialized() async {
    ensureCount++;
    calls.add('init');
  }

  @override
  Future<void> ensureReady() async => calls.add('ready');

  @override
  Future<void> apply(DesktopWindowStyle style) async {
    calls.add('apply');
    styles.add(style);
  }

  @override
  Future<Offset> getPosition() async => position;

  @override
  Future<Size> getSize() async => size;

  @override
  Future<void> startDragging() async => dragCount++;
}

class _ThrowingApplyAdapter implements DesktopWindowAdapter {
  @override
  Future<void> ensureInitialized() async {}

  @override
  Future<void> ensureReady() async {}

  @override
  Future<void> apply(DesktopWindowStyle style) async {
    throw StateError('native window failure');
  }

  @override
  Future<Offset> getPosition() async => const Offset(10, 10);

  @override
  Future<Size> getSize() async => const Size(900, 700);

  @override
  Future<void> startDragging() async {}
}

void main() {
  test('restores widget mode and saved position on startup', () async {
    final store = LocalStore.memory();
    await store.putMeta(DesktopWidgetController.modeKey, '1');
    await store.putMeta(DesktopWidgetController.positionKey, '120,80');
    final adapter = _FakeAdapter();
    final controller = DesktopWidgetController(
      store,
      adapter: adapter,
      enabled: true,
    );

    await controller.initialize();

    // Reading the mode must not touch the native window during startup.
    expect(controller.isWidgetMode, isTrue);
    expect(adapter.ensureCount, 0);
    expect(adapter.styles, isEmpty);

    await controller.applyWindowStateAfterFirstFrame();

    expect(adapter.ensureCount, 1);
    // ready must precede apply: setSkipTaskbar crashes natively otherwise.
    expect(adapter.calls, ['init', 'ready', 'apply']);
    expect(adapter.styles.single.widgetMode, isTrue);
    expect(adapter.styles.single.size, DesktopWidgetController.widgetSize);
    expect(adapter.styles.single.position, const Offset(120, 80));
  });

  test('switching modes persists window geometry', () async {
    final store = LocalStore.memory();
    final adapter = _FakeAdapter();
    final controller = DesktopWidgetController(
      store,
      adapter: adapter,
      enabled: true,
    );
    await controller.initialize();
    expect(controller.isWidgetMode, isFalse);

    await controller.setWidgetMode(true);
    expect(controller.isWidgetMode, isTrue);
    expect(
      await store.metaValue(DesktopWidgetController.appSizeKey),
      '900,700',
    );
    expect(adapter.styles.last.widgetMode, isTrue);

    await controller.setWidgetMode(false);
    expect(controller.isWidgetMode, isFalse);
    expect(
      await store.metaValue(DesktopWidgetController.positionKey),
      '200,150',
    );
    expect(adapter.styles.last.widgetMode, isFalse);
    expect(adapter.styles.last.size, const Size(900, 700));

    await controller.startDragging();
    expect(adapter.dragCount, 1);
  });

  test('mode still switches when the native window call fails', () async {
    final store = LocalStore.memory();
    final adapter = _ThrowingApplyAdapter();
    final controller = DesktopWidgetController(
      store,
      adapter: adapter,
      enabled: true,
    );
    var notifications = 0;
    controller.addListener(() => notifications++);
    await controller.initialize();

    await controller.setWidgetMode(true);

    expect(controller.isWidgetMode, isTrue);
    // The UI is notified before touching the window, so a failing native
    // call cannot leave the app stuck on the old surface.
    expect(notifications, greaterThanOrEqualTo(1));
  });

  test('disabled controller never touches the window adapter', () async {
    final store = LocalStore.memory();
    final adapter = _FakeAdapter();
    final controller = DesktopWidgetController(
      store,
      adapter: adapter,
      enabled: false,
    );

    await controller.initialize();
    await controller.setWidgetMode(true);

    expect(controller.enabled, isFalse);
    expect(controller.isWidgetMode, isFalse);
    expect(adapter.ensureCount, 0);
    expect(adapter.styles, isEmpty);
  });
}
