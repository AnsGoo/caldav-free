import 'dart:io';
import 'dart:ui' as ui;

import 'package:caldav_free/app_state.dart';
import 'package:caldav_free/core/models.dart';
import 'package:caldav_free/data/countdowns/countdown_store.dart';
import 'package:caldav_free/data/db/local_store.dart';
import 'package:caldav_free/data/focus/focus_store.dart';
import 'package:caldav_free/data/habits/habit_store.dart';
import 'package:caldav_free/data/session/credentials.dart';
import 'package:caldav_free/data/tasks_repository.dart';
import 'package:caldav_free/design/app_theme.dart';
import 'package:caldav_free/features/desktop_widget/desktop_widget_page.dart';
import 'package:caldav_free/platform/desktop_widget_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:window_manager/window_manager.dart';

class _A implements DesktopWindowAdapter {
  @override
  bool get supportsNativeGlass => false;
  @override
  bool get supportsResize => false;
  @override
  bool get dragsFromContent => false;
  @override
  Future<void> setWidgetGlass({
    required bool enabled,
    required double frost,
    required bool dark,
  }) async {}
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
}

Future<void> _loadFont() async {
  final file = File('/System/Library/Fonts/Supplemental/Arial Unicode.ttf');
  if (!file.existsSync()) return;
  final bytes = await file.readAsBytes();
  final loader = FontLoader('CardFont')
    ..addFont(Future.value(ByteData.view(bytes.buffer)));
  await loader.load();
}

void main() {
  testWidgets('render card', (tester) async {
    await _loadFont();
    tester.view.physicalSize = const Size(680, 536);
    tester.view.devicePixelRatio = 2;

    final store = LocalStore.memory();
    final now = DateTime.now();
    await store.saveList(
      TaskListItem(id: 'inbox', name: '收集箱', isInbox: true, updatedAt: now),
    );
    for (final entry in <(String, DateTime)>[
      ('买牛奶', DateTime(now.year, now.month, now.day, 18)),
      ('写周报', DateTime(now.year, now.month, now.day, 20, 30)),
    ]) {
      await store.saveTask(
        TaskItem(
          id: entry.$1,
          listId: 'inbox',
          title: entry.$1,
          dueAt: entry.$2,
          updatedAt: now,
        ),
        dirty: false,
      );
    }
    final app = AppState(
      store: store,
      credentials: MemoryCredentialsStore(),
      repository: TaskRepository(store),
      habits: HabitStore.inMemory(),
      countdowns: CountdownStore.inMemory(),
      focus: FocusStore.inMemory(),
    );
    final mode = DesktopWidgetController(
      store,
      adapter: _A(),
      enabled: true,
    )..isWidgetMode = true;

    final base = buildAppTheme(Brightness.dark);
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot'),
        child: MultiProvider(
          providers: [
            ChangeNotifierProvider<AppState>.value(value: app),
            ChangeNotifierProvider<DesktopWidgetController>.value(value: mode),
          ],
          child: MaterialApp(
            theme: base.copyWith(
              textTheme: base.textTheme.apply(fontFamily: 'CardFont'),
            ),
            home: const Scaffold(
              backgroundColor: Color(0xFF2A3550),
              body: SizedBox(width: 340, height: 268, child: DesktopWidgetPage()),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('快速添加'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '买咖啡豆');
    await tester.pumpAndSettle();

    final boundary =
        tester.renderObject<RenderRepaintBoundary>(find.byKey(const ValueKey('shot')));
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    await File('/tmp/widget_card.png').writeAsBytes(
      bytes!.buffer.asUint8List(),
    );
  });
}
