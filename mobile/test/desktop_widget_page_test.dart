import 'package:caldav_free/app_state.dart';
import 'package:caldav_free/core/models.dart';
import 'package:caldav_free/data/countdowns/countdown_store.dart';
import 'package:caldav_free/data/db/local_store.dart';
import 'package:caldav_free/data/focus/focus_store.dart';
import 'package:caldav_free/data/habits/habit_api.dart';
import 'package:caldav_free/data/habits/habit_store.dart';
import 'package:caldav_free/data/session/credentials.dart';
import 'package:caldav_free/data/tasks_repository.dart';
import 'package:caldav_free/features/desktop_widget/desktop_widget_page.dart';
import 'package:caldav_free/platform/desktop_widget_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:window_manager/window_manager.dart';

class _Adapter implements DesktopWindowAdapter {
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

  @override
  Future<void> startResizing(ResizeEdge edge) async {}

  @override
  bool get supportsResize => true;

  @override
  bool get dragsFromContent => false;
}

void main() {
  testWidgets('desktop widget shows today tasks and completes them inline', (
    tester,
  ) async {
    final store = LocalStore.memory();
    final now = DateTime.now();
    final due = DateTime(now.year, now.month, now.day, 18);
    await store.saveList(
      TaskListItem(id: 'inbox', name: '收集箱', isInbox: true, updatedAt: now),
    );
    await store.saveTask(
      TaskItem(
        id: 't1',
        listId: 'inbox',
        title: '买牛奶',
        dueAt: due,
        updatedAt: now,
      ),
      dirty: false,
    );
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
      adapter: _Adapter(),
      enabled: true,
    )..isWidgetMode = true;
    addTearDown(() async {
      app.dispose();
      mode.dispose();
      await store.dispose();
    });

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AppState>.value(value: app),
          ChangeNotifierProvider<DesktopWidgetController>.value(value: mode),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: SizedBox(width: 340, height: 268, child: DesktopWidgetPage()),
          ),
        ),
      ),
    );

    expect(find.text('今日待办 · 1 项'), findsOneWidget);
    expect(find.text('买牛奶'), findsOneWidget);

    await tester.tap(find.text('买牛奶'));
    await tester.pumpAndSettle();

    expect(store.task('t1')!.completed, isTrue);
  });

  testWidgets('quick add creates a task due today and sections render', (
    tester,
  ) async {
    final store = LocalStore.memory();
    await store.saveList(
      TaskListItem(
        id: 'inbox',
        name: '收集箱',
        isInbox: true,
        updatedAt: DateTime.now(),
      ),
    );
    final habits = HabitStore.inMemory();
    final stamp =
        DateTime.now().year * 10000 +
        DateTime.now().month * 100 +
        DateTime.now().day;
    await habits.replaceMirror(
      HabitSnapshot(
        habits: [
          HabitItem(
            id: 1,
            name: '冥想',
            icon: '',
            color: '#22c55e',
            sectionId: 0,
            goal: 1,
            step: 1,
            unit: '次',
            frequency: 'daily',
            status: 1,
            dueToday: true,
            doneToday: false,
            currentStreak: 0,
            maxStreak: 0,
            totalCheckIns: 0,
            targetDays: 0,
            completedCycles: 0,
            startDate: stamp,
          ),
        ],
        checkins: const [],
        sections: const [],
        preferences: const {},
      ),
    );
    final app = AppState(
      store: store,
      credentials: MemoryCredentialsStore(),
      repository: TaskRepository(store),
      habits: habits,
      countdowns: CountdownStore.inMemory(),
      focus: FocusStore.inMemory(),
    );
    final mode = DesktopWidgetController(
      store,
      adapter: _Adapter(),
      enabled: true,
    )..isWidgetMode = true;
    addTearDown(() async {
      app.dispose();
      mode.dispose();
      await store.dispose();
    });

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AppState>.value(value: app),
          ChangeNotifierProvider<DesktopWidgetController>.value(value: mode),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: SizedBox(width: 340, height: 268, child: DesktopWidgetPage()),
          ),
        ),
      ),
    );

    await tester.tap(find.text('快速添加'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '写周报');
    await tester.tap(find.byIcon(Icons.check));
    await tester.pumpAndSettle();

    expect(store.allTasks().any((task) => task.title == '写周报'), isTrue);

    await tester.tap(find.byIcon(Icons.local_fire_department_rounded));
    await tester.pumpAndSettle();
    expect(find.text('今日习惯 · 1 项'), findsOneWidget);
    expect(find.text('冥想'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.hourglass_bottom_rounded));
    await tester.pumpAndSettle();
    expect(find.text('还没有倒数日'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.timer_rounded));
    await tester.pumpAndSettle();
    expect(find.text('今日专注'), findsOneWidget);

    await tester.tap(find.byTooltip('打开完整应用'));
    await tester.pumpAndSettle();
    expect(mode.isWidgetMode, isFalse);
  });

  testWidgets('starting focus in the widget runs the shared timer in place', (
    tester,
  ) async {
    final store = LocalStore.memory();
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
      adapter: _Adapter(),
      enabled: true,
    )..isWidgetMode = true;
    addTearDown(() async {
      app.dispose();
      mode.dispose();
      await store.dispose();
    });

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AppState>.value(value: app),
          ChangeNotifierProvider<DesktopWidgetController>.value(value: mode),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: SizedBox(width: 340, height: 268, child: DesktopWidgetPage()),
          ),
        ),
      ),
    );

    await tester.tap(find.byIcon(Icons.timer_rounded));
    await tester.pumpAndSettle();
    expect(find.text('今日专注'), findsOneWidget);

    await tester.tap(find.text('开始专注'));
    await tester.pumpAndSettle();

    // The timer actually starts and the widget stays in compact mode.
    expect(app.focusTimer.running, isTrue);
    expect(mode.isWidgetMode, isTrue);
    expect(find.text('专注中'), findsOneWidget);
    expect(find.text('暂停'), findsOneWidget);

    await tester.tap(find.text('暂停'));
    await tester.pumpAndSettle();
    expect(app.focusTimer.running, isFalse);
  });
}
