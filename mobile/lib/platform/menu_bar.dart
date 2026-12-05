import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

import '../app_state.dart';
import '../core/models.dart';
import 'desktop_widget_window.dart';

/// macOS 菜单栏上的「今日待办」入口。
///
/// 关掉窗口后应用继续在后台跑，菜单栏图标就是它唯一的常驻入口：图标后面
/// 跟今日未完成条数，鼠标悬浮展开面板，点一条待办会切回完整窗口并定位到
/// 它。原生那层（[MenuBarPanel.swift]）只负责画和点，业务数据由这里推送，
/// 避免 Swift 重新读一遍本地库。
class MacMenuBar {
  MacMenuBar._(this._app, this._desktop) {
    _channel.setMethodCallHandler(_handleCall);
    _subscription = _app.store.watchAllTasks().listen(_push);
    _scheduleDayRollover();
  }

  static const channelName = 'caldav_free/menubar';
  static const _channel = MethodChannel(channelName);

  /// 面板里最多列这么多条，其余用「还有 N 项」带过，免得面板长到屏幕外。
  static const maxPanelItems = 8;

  final AppState _app;
  final DesktopWidgetController? _desktop;
  StreamSubscription<List<TaskItem>>? _subscription;
  Timer? _dayTimer;

  /// Returns null on non-macOS hosts so `main.dart` can stay platform-agnostic.
  /// [supported] is injectable for tests.
  static MacMenuBar? attach({
    required AppState app,
    DesktopWidgetController? desktop,
    bool? supported,
  }) {
    final onMac = supported ?? (!kIsWeb && Platform.isMacOS);
    if (!onMac) return null;
    return MacMenuBar._(app, desktop);
  }

  void dispose() {
    _subscription?.cancel();
    _dayTimer?.cancel();
    _channel.setMethodCallHandler(null);
  }

  Future<dynamic> _handleCall(MethodCall call) async {
    switch (call.method) {
      case 'openTask':
        await _openTask(call.arguments as String? ?? '');
        return null;
    }
    throw MissingPluginException('${call.method} not implemented');
  }

  /// 点面板里的一条待办：复用通知点击那套跳转（pendingTab + pendingTaskId），
  /// 再把窗口叫出来。组件模式下先切回完整版，不然任务页根本不在树上。
  Future<void> _openTask(String id) async {
    final task = _app.store.task(id);
    if (task == null) return;
    _app.pendingTaskId = id;
    _app.pendingTab = 0;
    _app.refresh();
    final desktop = _desktop;
    if (desktop != null && desktop.isWidgetMode) {
      await desktop.setWidgetMode(false);
    }
    await _revealWindow();
  }

  Future<void> _revealWindow() async {
    if (kIsWeb || !Platform.isMacOS) return;
    try {
      await windowManager.show();
      await windowManager.focus();
    } catch (error) {
      debugPrint('menu bar reveal window failed: $error');
    }
  }

  void _push(List<TaskItem> tasks) {
    unawaited(_send(tasks));
  }

  Future<void> _send(List<TaskItem> tasks) async {
    try {
      await _channel.invokeMethod<void>(
        'update',
        buildMenuPayload(tasks, DateTime.now()),
      );
    } catch (error) {
      // 菜单栏只是额外入口：通道不可用时不能影响主界面。
      debugPrint('menu bar update failed: $error');
    }
  }

  /// 跨过零点后「今天」换了一批任务，重新推一次并排下一次。
  void _scheduleDayRollover() {
    _dayTimer?.cancel();
    final now = DateTime.now();
    final next = DateTime(now.year, now.month, now.day + 1, 0, 0, 5);
    _dayTimer = Timer(next.difference(now), () {
      _push(_app.store.allTasks());
      _scheduleDayRollover();
    });
  }
}

/// The payload the native status item consumes. Split out so the filtering and
/// ordering can be unit tested without a platform channel.
@visibleForTesting
Map<String, Object?> buildMenuPayload(List<TaskItem> tasks, DateTime now) {
  final today = todaysOpenTasks(tasks, now);
  return {
    'count': today.length,
    'items': [
      for (final task in today.take(MacMenuBar.maxPanelItems))
        {'id': task.id, 'title': task.title, 'time': menuTimeLabel(task)},
    ],
  };
}

/// 今日未完成的待办（按截止时间升序）。
///
/// 只看 `due` 落在本地的今天：逾期任务不进这个面板——菜单栏回答的是「今天
/// 还有什么」，把上周没做完的混进来会让数字永远清不掉。
@visibleForTesting
List<TaskItem> todaysOpenTasks(Iterable<TaskItem> tasks, DateTime now) {
  final local = now.toLocal();
  final start = DateTime(local.year, local.month, local.day);
  final end = start.add(const Duration(days: 1));
  final today = tasks.where((task) {
    if (task.kind != TaskKind.task || task.deleted || task.completed) {
      return false;
    }
    final due = task.dueAt?.toLocal();
    if (due == null) return false;
    return !due.isBefore(start) && due.isBefore(end);
  }).toList();
  today.sort((a, b) {
    final byTime = a.dueAt!.toLocal().compareTo(b.dueAt!.toLocal());
    if (byTime != 0) return byTime;
    if (a.priority != b.priority) return b.priority.compareTo(a.priority);
    return a.sortOrder.compareTo(b.sortOrder);
  });
  return today;
}

/// 面板里的时间列：全天任务不给具体时刻。
@visibleForTesting
String menuTimeLabel(TaskItem task) {
  final due = task.dueAt?.toLocal();
  if (due == null) return '';
  if (task.allDay) return '全天';
  final hour = due.hour.toString().padLeft(2, '0');
  final minute = due.minute.toString().padLeft(2, '0');
  return '$hour:$minute';
}
