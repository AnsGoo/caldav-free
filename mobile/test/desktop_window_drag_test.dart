import 'package:caldav_free/app_state.dart';
import 'package:caldav_free/core/models.dart';
import 'package:caldav_free/data/db/local_store.dart';
import 'package:caldav_free/data/session/credentials.dart';
import 'package:caldav_free/data/tasks_repository.dart';
import 'package:caldav_free/design/app_theme.dart';
import 'package:caldav_free/features/home/home_shell.dart';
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
  Future<void> startDragging() async => dragCount++;

  @override
  Future<void> startResizing(ResizeEdge edge) async {}
}

Future<void> _pumpShell(
  WidgetTester tester, {
  required DesktopWindowAdapter adapter,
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
      child: MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: const HomeShell(),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('macOS full app exposes a window drag surface', (tester) async {
    final adapter = _DragAdapter(dragsFromContent: true);
    await _pumpShell(tester, adapter: adapter);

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
    await _pumpShell(tester, adapter: _DragAdapter(dragsFromContent: false));

    expect(find.byKey(_dragSurface), findsNothing);
  });
}
