import 'package:caldav_free/app_state.dart';
import 'package:caldav_free/core/models.dart';
import 'package:caldav_free/data/countdowns/countdown_store.dart';
import 'package:caldav_free/data/db/local_store.dart';
import 'package:caldav_free/data/focus/focus_store.dart';
import 'package:caldav_free/data/habits/habit_store.dart';
import 'package:caldav_free/data/session/credentials.dart';
import 'package:caldav_free/data/tasks_repository.dart';
import 'package:caldav_free/platform/menu_bar.dart';
import 'package:flutter_test/flutter_test.dart';

TaskItem _task({
  required String id,
  required String title,
  DateTime? dueAt,
  bool allDay = false,
  bool completed = false,
  bool deleted = false,
  TaskKind kind = TaskKind.task,
  int priority = 0,
  int sortOrder = 0,
}) {
  final now = DateTime(2026, 12, 5, 11);
  return TaskItem(
    id: id,
    listId: 'inbox',
    title: title,
    kind: kind,
    priority: priority,
    dueAt: dueAt,
    allDay: allDay,
    completedAt: completed ? now : null,
    deleted: deleted,
    sortOrder: sortOrder,
    updatedAt: now,
  );
}

void main() {
  final now = DateTime(2026, 12, 5, 11, 30);

  test('only today\'s open tasks are listed', () {
    final tasks = [
      _task(id: 'a', title: '今天九点', dueAt: DateTime(2026, 12, 5, 9)),
      _task(id: 'b', title: '今天下午', dueAt: DateTime(2026, 12, 5, 15)),
      _task(
        id: 'done',
        title: '今天已完成',
        dueAt: DateTime(2026, 12, 5, 10),
        completed: true,
      ),
      _task(
        id: 'deleted',
        title: '已删除',
        dueAt: DateTime(2026, 12, 5, 10),
        deleted: true,
      ),
      _task(id: 'overdue', title: '昨天', dueAt: DateTime(2026, 12, 4, 18)),
      _task(id: 'tomorrow', title: '明天', dueAt: DateTime(2026, 12, 6, 9)),
      _task(id: 'noDue', title: '没有日期'),
      _task(
        id: 'note',
        title: '笔记',
        dueAt: DateTime(2026, 12, 5, 12),
        kind: TaskKind.note,
      ),
    ];

    final today = todaysOpenTasks(tasks, now);

    expect(today.map((task) => task.id), ['a', 'b']);
  });

  test('sorts by time, then priority', () {
    final tasks = [
      _task(id: 'late', title: '晚', dueAt: DateTime(2026, 12, 5, 20)),
      _task(
        id: 'early',
        title: '早',
        dueAt: DateTime(2026, 12, 5, 8),
        sortOrder: 1,
      ),
      _task(
        id: 'sameTimeLow',
        title: '同时间低优先',
        dueAt: DateTime(2026, 12, 5, 8),
        sortOrder: 2,
      ),
      _task(
        id: 'sameTimeHigh',
        title: '同时间高优先',
        dueAt: DateTime(2026, 12, 5, 8),
        priority: 3,
        sortOrder: 3,
      ),
    ];

    final today = todaysOpenTasks(tasks, now);

    expect(today.map((task) => task.id), [
      'sameTimeHigh',
      'early',
      'sameTimeLow',
      'late',
    ]);
  });

  test('payload carries the full count but caps the listed rows', () {
    final tasks = [
      for (var i = 0; i < 12; i++)
        _task(
          id: 't$i',
          title: '任务 $i',
          dueAt: DateTime(2026, 12, 5, 8 + i),
        ),
    ];

    final payload = buildMenuPayload(tasks, now);

    expect(payload['count'], 12);
    final items = payload['items'] as List<dynamic>;
    expect(items, hasLength(MacMenuBar.maxPanelItems));
    expect((items.first as Map)['id'], 't0');
  });

  test('all-day tasks show 全天 instead of a clock time', () {
    final allDay = _task(
      id: 'allDay',
      title: '全天任务',
      dueAt: DateTime(2026, 12, 5),
      allDay: true,
    );
    final timed = _task(
      id: 'timed',
      title: '定时任务',
      dueAt: DateTime(2026, 12, 5, 9, 5),
    );

    expect(menuTimeLabel(allDay), '全天');
    expect(menuTimeLabel(timed), '09:05');
    expect(menuTimeLabel(_task(id: 'none', title: '无日期')), '');
  });

  test('empty day sends a zero count', () {
    final payload = buildMenuPayload([], now);
    expect(payload['count'], 0);
    expect(payload['items'], isEmpty);
  });

  test('non-macOS hosts never touch the menu bar channel', () {
    final store = LocalStore.memory();
    final app = AppState(
      store: store,
      credentials: MemoryCredentialsStore(),
      repository: TaskRepository(store),
      habits: HabitStore.inMemory(),
      countdowns: CountdownStore.inMemory(),
      focus: FocusStore.inMemory(),
    );
    addTearDown(() async {
      app.dispose();
      await store.dispose();
    });

    expect(MacMenuBar.attach(app: app, supported: false), isNull);
  });
}
