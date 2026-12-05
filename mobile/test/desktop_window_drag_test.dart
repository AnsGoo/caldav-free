import 'package:caldav_free/app.dart';
import 'package:caldav_free/app_state.dart';
import 'package:caldav_free/core/models.dart';
import 'package:caldav_free/data/db/local_store.dart';
import 'package:caldav_free/data/session/credentials.dart';
import 'package:caldav_free/data/tasks_repository.dart';
import 'package:caldav_free/features/settings/settings_page.dart';
import 'package:caldav_free/platform/desktop_widget_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:window_manager/window_manager.dart';

const _dragSurface = ValueKey('window-drag-surface');

class _DragAdapter implements DesktopWindowAdapter {
  _DragAdapter({required this.dragsFromContent});

  int dragCount = 0;

  @override
  final bool dragsFromContent;

  @override
  bool get supportsResize => false;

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
  Future<void> startDragging() async => dragCount++;

  @override
  Future<void> startResizing(ResizeEdge edge) async {}

  @override
  Future<void> setLocked({
    required bool locked,
    required Size minSize,
    required Size maxSize,
  }) async {}
}

Future<void> _pumpApp(
  WidgetTester tester, {
  required DesktopWindowAdapter adapter,
  bool pinned = false,
}) async {
  final store = LocalStore.memory();
  await store.saveList(
    TaskListItem(
      id: 'inbox-1',
      name: '收集箱',
      isInbox: true,
      updatedAt: DateTime.now().toUtc(),
    ),
  );
  final app = AppState(
    store: store,
    credentials: MemoryCredentialsStore(),
    repository: TaskRepository(store),
  );
  final mode = DesktopWidgetController(store, adapter: adapter, enabled: true);
  // Mirrors the user opening the full app while the card was pinned: the pin
  // flag survives, but the window must not stay frozen.
  if (pinned) await mode.setPinned(true);
  addTearDown(() async {
    mode.dispose();
    app.dispose();
    await store.dispose();
  });
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<AppState>.value(value: app),
        ChangeNotifierProvider<DesktopWidgetController>.value(value: mode),
      ],
      // The drag surface lives in CalDavApp's MaterialApp.builder, i.e. above
      // the Navigator, so pumping the real app is what proves route coverage.
      child: const CalDavApp(),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('macOS full app exposes a window drag surface', (tester) async {
    final adapter = _DragAdapter(dragsFromContent: true);
    await _pumpApp(tester, adapter: adapter);

    final surface = tester.widget<GestureDetector>(find.byKey(_dragSurface));
    expect(surface.behavior, HitTestBehavior.translucent);

    // The pan is what window_manager needs to hand the window to the cursor.
    surface.onPanStart!(DragStartDetails());
    expect(adapter.dragCount, 1);
  });

  testWidgets('Windows keeps its native title bar, no drag surface', (
    tester,
  ) async {
    // Windows restores a real titled window, so the content stays untouched.
    await _pumpApp(tester, adapter: _DragAdapter(dragsFromContent: false));

    expect(find.byKey(_dragSurface), findsNothing);
  });

  testWidgets('a leftover pin never blocks the full app drag surface', (
    tester,
  ) async {
    // A pinned card freezes the window only while the card is on screen. After
    // switching to the full app the same window must drag again, otherwise the
    // user is stuck with a window they cannot move.
    final adapter = _DragAdapter(dragsFromContent: true);
    await _pumpApp(tester, adapter: adapter, pinned: true);

    final surface = tester.widget<GestureDetector>(find.byKey(_dragSurface));
    surface.onPanStart!(DragStartDetails());
    expect(adapter.dragCount, 1);
  });

  testWidgets('pushed pages such as settings stay draggable', (tester) async {
    final adapter = _DragAdapter(dragsFromContent: true);
    await _pumpApp(tester, adapter: adapter);

    // Mirrors HomeShell._openSettings: a route pushed above the shell. When the
    // surface lived inside HomeShell, this page sat on top of it and had no
    // draggable area at all — the window could not be moved from settings.
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator.push(
      MaterialPageRoute<void>(builder: (_) => const SettingsPage()),
    );
    await tester.pumpAndSettle();

    expect(find.byType(SettingsPage), findsOneWidget);
    // The surface must be an ancestor of the pushed page, not a sibling hidden
    // underneath it.
    expect(
      find.ancestor(
        of: find.byType(SettingsPage),
        matching: find.byKey(_dragSurface),
      ),
      findsOneWidget,
    );

    final surface = tester.widget<GestureDetector>(find.byKey(_dragSurface));
    surface.onPanStart!(DragStartDetails());
    expect(adapter.dragCount, 1);
  });
}
