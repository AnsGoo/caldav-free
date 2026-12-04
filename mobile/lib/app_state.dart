import 'dart:async';

import 'package:flutter/foundation.dart';

import 'core/models.dart';
import 'data/countdowns/countdown_api.dart';
import 'data/countdowns/countdown_store.dart';
import 'data/db/local_store.dart';
import 'data/engine/sync_controller.dart';
import 'data/engine/sync_engine.dart';
import 'data/focus/focus_api.dart';
import 'data/focus/focus_store.dart';
import 'data/focus/focus_timer_controller.dart';
import 'data/habits/habit_api.dart';
import 'data/habits/habit_store.dart';
import 'data/reminders/notification_gateway.dart';
import 'data/reminders/reminder_scheduler.dart';
import 'data/remote/sync_api.dart';
import 'data/session/credentials.dart';
import 'data/tasks_repository.dart';

/// Creates the sync transport for one account. Tests inject a fake so login
/// and wiring can be exercised without a network.
typedef SyncApiFactory = SyncApi Function({
  required String baseUrl,
  required String username,
  required String password,
});

/// Application-scoped session + sync wiring. Kept as a ChangeNotifier so the
/// widget tree can rebuild on connect/disconnect without a router dependency.
class AppState extends ChangeNotifier {
  AppState({
    required this.store,
    required this.credentials,
    required this.repository,
    HabitStore? habits,
    CountdownStore? countdowns,
    FocusStore? focus,
    FocusTimerController? focusTimer,
    SyncApiFactory? apiFactory,
  }) : habits = habits ?? HabitStore.inMemory(),
       countdowns = countdowns ?? CountdownStore.inMemory(),
       focus = focus ?? FocusStore.inMemory(),
       apiFactory = apiFactory ?? _httpSyncApi {
    _focusTimer = focusTimer ?? FocusTimerController(this.focus);
  }

  late final FocusTimerController _focusTimer;
  FocusTimerController get focusTimer => _focusTimer;

  static SyncApi _httpSyncApi({
    required String baseUrl,
    required String username,
    required String password,
  }) => HttpSyncApi(baseUrl: baseUrl, username: username, password: password);

  final LocalStore store;
  final CredentialsStore credentials;
  final TaskRepository repository;
  final SyncApiFactory apiFactory;

  /// Habit, countdown and focus read mirrors. Pages render from these, never
  /// from the network; the sync thread fills them in the background.
  final HabitStore habits;
  final CountdownStore countdowns;
  final FocusStore focus;

  Session? session;
  SyncController? syncController;
  ReminderScheduler? reminders;

  /// 点击通知后要打开的任务 id，由任务页消费。
  String? pendingTaskId;

  /// 点击通知后要切到的底部标签页，由首页消费。0 任务 / 1 日历 / 2 习惯 /
  /// 3 专注 / 4 倒数 / 5 摘要。
  int? pendingTab;
  bool busy = false;
  String? error;

  HabitApi? _habitApi;
  CountdownApi? _countdownApi;
  FocusApi? _focusApi;

  VoidCallback? _syncListener;

  bool get connected => session != null;

  /// Lets platform surfaces (desktop widget, notifications) request a rebuild
  /// after mutating state through the public fields above.
  void refresh() => notifyListeners();

  String get accent => store.accent;

  Future<void> setAccent(String value) async {
    await store.setAccent(value);
    notifyListeners();
  }

  Future<void> restore() async {
    session = await credentials.load();
    if (session != null) {
      await _wireSync(session!);
    } else {
      await _startOffline();
    }
    notifyListeners();
  }

  Future<void> _startOffline() async {
    final scheduler = ReminderScheduler(
      store: store,
      habits: habits,
      countdowns: countdowns,
    );
    reminders = scheduler;
    unawaited(
      scheduler.start(
        onTap: _handleReminderTap,
        onAction: _handleReminderAction,
      ),
    );
  }

  void _handleReminderTap(String? payload) {
    final value = payload?.trim() ?? '';
    if (value.isEmpty) return;
    if (value.startsWith('task:')) {
      final id = value.substring('task:'.length).trim();
      if (id.isEmpty) return;
      pendingTaskId = id;
      pendingTab = 0;
    } else if (value.startsWith('habit:')) {
      pendingTab = 2;
    } else if (value.startsWith('countdown:')) {
      pendingTab = 4;
    } else if (value == 'missed') {
      pendingTab = 0;
    } else {
      return;
    }
    notifyListeners();
  }

  /// 任务页打开对应任务后调用，避免重复触发。
  void consumePendingTask() {
    pendingTaskId = null;
  }

  /// 通知按钮（完成 / 稍后10分钟）的回调。没有按钮标识时按普通点击处理。
  void _handleReminderAction(String? actionId, String? payload) {
    switch (actionId) {
      case NotificationActionId.complete:
        unawaited(_completeFromNotification(payload));
      case NotificationActionId.snooze:
        unawaited(_snoozeFromNotification(payload));
      default:
        _handleReminderTap(payload);
    }
  }

  Future<void> _completeFromNotification(String? payload) async {
    final value = payload?.trim() ?? '';
    if (!value.startsWith('task:')) return;
    final id = value.substring('task:'.length).trim();
    if (id.isEmpty) return;
    TaskItem? target;
    for (final task in store.allTasks()) {
      if (task.id == id) {
        target = task;
        break;
      }
    }
    if (target == null || target.completed) return;
    await repository.toggleCompleted(id);
    await reminders?.reschedule();
    notifyListeners();
  }

  Future<void> _snoozeFromNotification(String? payload) async {
    final scheduler = reminders;
    if (scheduler == null) return;
    await scheduler.snooze(payload);
    notifyListeners();
  }

  /// 首页切到目标标签页后调用。
  void consumePendingTab() {
    pendingTab = null;
  }

  Future<void> connect({
    required String baseUrl,
    required String username,
    required String password,
  }) async {
    if (busy) {
      throw SyncApiException('正在连接服务器，请稍候');
    }
    final normalized = HttpSyncApi.normalizeBaseUrl(baseUrl);
    final uri = Uri.tryParse(normalized);
    if (uri == null ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty) {
      throw const FormatException('服务器地址需要以 http:// 或 https:// 开头');
    }
    final user = username.trim();
    if (user.isEmpty || password.isEmpty) {
      throw const FormatException('请输入用户名和密码');
    }

    busy = true;
    error = null;
    notifyListeners();
    var credentialsSaved = false;
    try {
      final probe = apiFactory(
        baseUrl: normalized,
        username: user,
        password: password,
      );
      try {
        await probe.pull(since: '0', limit: 1);
      } finally {
        probe.close();
      }

      final deviceId = await credentials.deviceId();
      final previous = await credentials.load();
      if (previous == null ||
          previous.baseUrl != normalized ||
          previous.username != user) {
        await store.clearAll();
        await habits.clearMirror();
        await countdowns.clearMirror();
        await focus.clearMirror();
      }

      final next = Session(
        baseUrl: normalized,
        username: user,
        password: password,
        deviceId: deviceId,
      );
      // Set the flag before writing: a partially written file must still be
      // rolled back if the write throws.
      credentialsSaved = true;
      await credentials.save(next);
      // Wire sync before publishing the session. Otherwise a wiring failure
      // leaves the UI showing "已连接" while nothing ever syncs.
      await _wireSync(next);
      session = next;
    } catch (error) {
      if (credentialsSaved && session == null) {
        await _rollbackFailedConnect();
      }
      rethrow;
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  /// Best-effort cleanup when credentials were written but the session could
  /// not be wired. Keeps the device id (logout semantics) so retrying does not
  /// create a new device identity.
  Future<void> _rollbackFailedConnect() async {
    try {
      _detachSync();
      syncController?.dispose();
      syncController = null;
      final scheduler = reminders;
      reminders = null;
      await scheduler
          ?.stop(cancelAll: true)
          .timeout(const Duration(seconds: 2));
    } catch (error) {
      debugPrint('rollback failed login sync failed: $error');
    }
    try {
      await credentials.clear().timeout(const Duration(seconds: 5));
    } catch (error) {
      debugPrint('rollback failed login credentials failed: $error');
      try {
        await credentials.invalidate();
      } catch (invalidateError) {
        debugPrint('invalidate credentials failed: $invalidateError');
      }
    }
  }

  Future<void> disconnect() async {
    final previousReminders = reminders;
    final previousController = syncController;
    reminders = null;
    syncController = null;
    repository.onLocalChange = null;

    // Leave the connected state before any I/O. Cancelling notifications or
    // rewriting credentials can block on a platform channel, and the logout
    // button must still respond immediately in that case.
    session = null;
    error = null;
    notifyListeners();

    try {
      _detachSync();
      previousController?.dispose();
    } catch (error) {
      debugPrint('detach sync on logout failed: $error');
    }

    // Reminder cancellation is best-effort: a platform failure must not leave
    // the client looking signed in.
    try {
      await previousReminders
          ?.stop(cancelAll: true)
          .timeout(const Duration(seconds: 2));
    } on TimeoutException catch (error) {
      debugPrint('cancel reminders on logout timed out: $error');
    } catch (error) {
      debugPrint('cancel reminders on logout failed: $error');
    }

    try {
      await _startOffline();
    } catch (error) {
      debugPrint('start offline reminders after logout failed: $error');
    }
    notifyListeners();

    // Persisted credentials must go, otherwise the next launch signs straight
    // back in. If the normal atomic rewrite hangs or fails, delete the file.
    try {
      await credentials.clear().timeout(const Duration(seconds: 5));
    } catch (error) {
      debugPrint('clear credentials failed: $error');
      await credentials.invalidate();
      rethrow;
    }
  }

  Future<void> syncNow({bool full = false}) async {
    await syncController?.sync(full: full);
  }

  Future<void> _wireSync(Session current) async {
    _detachSync();
    syncController?.dispose();
    syncController = null;
    final previousReminders = reminders;
    reminders = null;
    if (previousReminders != null) {
      // Cancelling platform notifications can block on a channel; the login
      // sheet must never wait on it forever.
      try {
        await previousReminders
            .stop(cancelAll: true)
            .timeout(const Duration(seconds: 3));
      } on TimeoutException catch (error) {
        debugPrint('stop offline reminders before connect timed out: $error');
      } catch (error) {
        debugPrint('stop offline reminders before connect failed: $error');
      }
    }
    // Local-only write queues (habits, countdowns) are replayed here, in the
    // background sync pass. Pages never touch the network for writes.
    final habitApi = HabitApi(
      baseUrl: current.baseUrl,
      username: current.username,
      password: current.password,
    );
    final countdownApi = CountdownApi(
      baseUrl: current.baseUrl,
      username: current.username,
      password: current.password,
    );
    final focusApi = FocusApi(
      baseUrl: current.baseUrl,
      username: current.username,
      password: current.password,
    );
    _habitApi = habitApi;
    _countdownApi = countdownApi;
    _focusApi = focusApi;
    final engine = SyncEngine(
      store: store,
      api: apiFactory(
        baseUrl: current.baseUrl,
        username: current.username,
        password: current.password,
      ),
      deviceId: current.deviceId,
      queueFlushers: [habitApi.flush, countdownApi.flush, focusApi.flush],
      mirrorPullers: [
        () async => habits.replaceMirror(await habitApi.fetch()),
        () async => countdowns.replaceMirror(await countdownApi.fetch()),
        () async => focus.replaceMirror(await focusApi.fetch()),
      ],
    );
    final controller = SyncController(engine: engine, store: store);
    repository.onLocalChange = controller.requestSync;
    habits.onLocalWrite = controller.requestSync;
    countdowns.onLocalWrite = controller.requestSync;
    focus.onLocalWrite = controller.requestSync;
    syncController = controller;
    _syncListener = notifyListeners;
    controller.addListener(_syncListener!);
    unawaited(controller.start());

    final scheduler = ReminderScheduler(
      store: store,
      habits: habits,
      countdowns: countdowns,
    );
    reminders = scheduler;
    unawaited(
      scheduler.start(
        onTap: _handleReminderTap,
        onAction: _handleReminderAction,
      ),
    );
  }

  void _detachSync() {
    final listener = _syncListener;
    if (listener != null) {
      syncController?.removeListener(listener);
      _syncListener = null;
    }
    habits.onLocalWrite = null;
    countdowns.onLocalWrite = null;
    focus.onLocalWrite = null;
    _habitApi?.close();
    _habitApi = null;
    _countdownApi?.close();
    _countdownApi = null;
    _focusApi?.close();
    _focusApi = null;
  }

  @override
  void dispose() {
    _detachSync();
    syncController?.dispose();
    unawaited(reminders?.stop());
    habits.dispose();
    countdowns.dispose();
    focus.dispose();
    super.dispose();
  }

  /// 回到前台时调用：用户在系统设置里刚开启的通知权限在这里生效，
  /// 不需要重启应用。
  Future<void> refreshNotificationPermission() async {
    final scheduler = reminders;
    if (scheduler == null) return;
    final before = scheduler.permissionGranted;
    final newlyGranted = await scheduler.refreshPermissionAfterResume();
    // 回到前台时角标可能已经过时（用户可能在别处完成了任务），顺手对齐一次。
    await scheduler.refreshBadge();
    if (newlyGranted || scheduler.permissionGranted != before) {
      notifyListeners();
    }
  }
}
