import 'dart:async';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:window_manager/window_manager.dart';

import '../../app_state.dart';
import '../../core/models.dart';
import '../../platform/desktop_widget_window.dart';

/// Compact always-on-top surface. It shares the same AppState and repositories
/// as the full application, so actions never need a cross-process bridge.
class DesktopWidgetPage extends StatefulWidget {
  const DesktopWidgetPage({super.key});

  @override
  State<DesktopWidgetPage> createState() => _DesktopWidgetPageState();
}

class _DesktopWidgetPageState extends State<DesktopWidgetPage>
    with WindowListener {
  int _section = 0;
  bool _adding = false;
  bool _showOpacity = false;
  final TextEditingController _input = TextEditingController();

  /// Native resize fires continuously while the edge is dragged. Persisting on
  /// every event writes SQLite dozens of times per second and janks the main
  /// thread (macOS turns that into a spinning cursor), so coalesce into one
  /// write after the drag settles.
  Timer? _resizePersistDebounce;

  static const _sections = ['任务', '习惯', '倒数', '专注'];
  static const _icons = [
    Icons.checklist_rounded,
    Icons.local_fire_department_rounded,
    Icons.hourglass_bottom_rounded,
    Icons.timer_rounded,
  ];

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
  }

  @override
  void dispose() {
    _resizePersistDebounce?.cancel();
    windowManager.removeListener(this);
    _input.dispose();
    super.dispose();
  }

  @override
  void onWindowResized() {
    // Native resize is a modal loop; the resized event is the only signal the
    // Dart side gets. Debounce it: only persist once the drag stops.
    if (!mounted) return;
    _resizePersistDebounce?.cancel();
    _resizePersistDebounce = Timer(const Duration(milliseconds: 350), () {
      if (!mounted) return;
      context.read<DesktopWidgetController>().persistResizedSize();
    });
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final mode = context.watch<DesktopWidgetController>();
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    return Material(
      // 硬约束：整个窗口（包括卡片圆角外的四个角）都必须不透明。卡片
      // 半透明时透出来的只能是下面这层应用内背板，绝不是桌面壁纸。
      key: const ValueKey('desktop-widget-surface'),
      color: scheme.surfaceContainerHighest,
      child: Stack(
        children: [
          // 一层有颜色的不透明背板。卡片 alpha 越低，这层色块就越明显；
          // 100% 透明度时卡片底色完全消失，只剩毛玻璃背板 + 文字。
          Positioned.fill(
            child: DecoratedBox(
              key: const ValueKey('desktop-widget-backdrop'),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    scheme.primary.withValues(alpha: isDark ? 0.26 : 0.18),
                    Colors.transparent,
                  ],
                ),
              ),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(0.9, -0.9),
                    radius: 1.1,
                    colors: [
                      scheme.tertiaryContainer.withValues(alpha: 0.8),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ),
          GestureDetector(
            // A drag on any blank spot moves the card. Child buttons/list
            // items win the gesture arena on tap, so they stay interactive.
            onPanStart: (_) => mode.startDragging(),
            behavior: HitTestBehavior.opaque,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: BackdropFilter(
                // Blurs the opaque in-app backing layer underneath the card,
                // so even a fully transparent card stays readable. The
                // wallpaper is never sampled by the engine.
                filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
                child: Container(
                  key: const ValueKey('desktop-widget-card'),
                  decoration: BoxDecoration(
                    color: scheme.surface.withValues(alpha: mode.widgetOpacity),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      // Keep the rounded outline visible even at 100%
                      // transparency, otherwise the card loses its shape.
                      color: scheme.outlineVariant.withValues(
                        alpha: mode.widgetOpacity < 0.22
                            ? 0.22
                            : mode.widgetOpacity,
                      ),
                      width: 1,
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 10, 6, 6),
                        child: Row(
                          children: [
                            Icon(
                              Icons.widgets_outlined,
                              size: 16,
                              color: scheme.primary,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              '历记',
                              style: Theme.of(context).textTheme.labelLarge,
                            ),
                            const Spacer(),
                            IconButton(
                              tooltip: _showOpacity ? '收起透明度' : '卡片透明度',
                              icon: Icon(
                                Icons.opacity,
                                size: 16,
                                color: _showOpacity ? scheme.primary : null,
                              ),
                              visualDensity: VisualDensity.compact,
                              onPressed: () =>
                                  setState(() => _showOpacity = !_showOpacity),
                            ),
                            IconButton(
                              tooltip: mode.isPinned ? '取消钉住' : '钉住（锁定位置和大小）',
                              icon: Icon(
                                mode.isPinned
                                    ? Icons.push_pin
                                    : Icons.push_pin_outlined,
                                size: 16,
                                color: mode.isPinned ? scheme.primary : null,
                              ),
                              visualDensity: VisualDensity.compact,
                              onPressed: () => mode.setPinned(!mode.isPinned),
                            ),
                            IconButton(
                              // A pinned card is deliberately locked: opening the
                              // full app would unfreeze the window, so the escape
                              // hatch stays disabled until the user unpins.
                              tooltip: mode.isPinned
                                  ? '已钉住，取消钉住后可打开完整应用'
                                  : '打开完整应用',
                              icon: const Icon(Icons.open_in_full, size: 16),
                              visualDensity: VisualDensity.compact,
                              onPressed: mode.isPinned
                                  ? null
                                  : () => mode.setWidgetMode(false),
                            ),
                          ],
                        ),
                      ),
                      if (_showOpacity)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 0, 10, 0),
                          child: Row(
                            children: [
                              Tooltip(
                                message:
                                    '向右越通透；窗口背景始终不透明，不会露出桌面',
                                child: Text(
                                  '透明度',
                                  style: theme.textTheme.labelSmall,
                                ),
                              ),
                              Expanded(
                                child: Slider(
                                  // 这里展示的是「透明度」而不是卡片实心度：
                                  // 100% = 卡片底色完全消失，0% = 完全实心。
                                  value: mode.widgetTransparency,
                                  min: 0.0,
                                  max: 1.0,
                                  divisions: 20,
                                  label:
                                      '${(mode.widgetTransparency * 100).round()}%',
                                  onChanged: (t) =>
                                      mode.previewWidgetOpacity(1.0 - t),
                                  onChangeEnd: (_) =>
                                      mode.commitWidgetOpacity(),
                                ),
                              ),
                              SizedBox(
                                width: 34,
                                child: Text(
                                  '${(mode.widgetTransparency * 100).round()}%',
                                  style: theme.textTheme.labelSmall,
                                  textAlign: TextAlign.right,
                                ),
                              ),
                            ],
                          ),
                        ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Row(
                          children: [
                            for (var i = 0; i < _sections.length; i++)
                              Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 2,
                                  ),
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(8),
                                    onTap: () => setState(() => _section = i),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 5,
                                      ),
                                      decoration: BoxDecoration(
                                        color: i == _section
                                            ? scheme.primaryContainer
                                            : Colors.transparent,
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: Icon(
                                        _icons[i],
                                        size: 15,
                                        color: i == _section
                                            ? scheme.onPrimaryContainer
                                            : scheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      const Divider(height: 8),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
                          child: switch (_section) {
                            0 => _taskSection(app),
                            1 => _habitSection(app),
                            2 => _countdownSection(app),
                            _ => _focusSection(app),
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          // Resize handles sit above the card so they capture edge drags.
          // Windows needs WS_THICKFRAME plus these handles to drive the native
          // resize loop. macOS has no `startResizing` in window_manager, so
          // drawing them would only throw MissingPluginException and block the
          // card's own drag gesture — let the native NSWindow edge resize.
          // A pinned card hides them: the window is clamped to a fixed size.
          if (mode.showResizeHandles) ...[
            for (final edge in ResizeEdge.values) _resizeHandle(edge, mode),
            // Visual affordance for the most-used corner.
            Positioned(
              right: 3,
              bottom: 3,
              child: IgnorePointer(
                child: Icon(
                  Icons.west,
                  size: 11,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.5),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// A thin edge/corner strip that starts the native resize loop on drag.
  /// Positioned needs exactly two constraints per axis, so each edge is
  /// spelled out explicitly.
  Widget _resizeHandle(ResizeEdge edge, DesktopWidgetController mode) {
    const t = 10.0; // edge thickness
    const c = 18.0; // corner size
    final double? left;
    final double? right;
    final double? width;
    final double? top;
    final double? bottom;
    final double? height;
    switch (edge) {
      case ResizeEdge.top:
        left = t;
        right = t;
        width = null;
        top = 0;
        bottom = null;
        height = t;
      case ResizeEdge.bottom:
        left = t;
        right = t;
        width = null;
        top = null;
        bottom = 0;
        height = t;
      case ResizeEdge.left:
        left = 0;
        right = null;
        width = t;
        top = t;
        bottom = t;
        height = null;
      case ResizeEdge.right:
        left = null;
        right = 0;
        width = t;
        top = t;
        bottom = t;
        height = null;
      case ResizeEdge.topLeft:
        left = 0;
        right = null;
        width = c;
        top = 0;
        bottom = null;
        height = c;
      case ResizeEdge.topRight:
        left = null;
        right = 0;
        width = c;
        top = 0;
        bottom = null;
        height = c;
      case ResizeEdge.bottomLeft:
        left = 0;
        right = null;
        width = c;
        top = null;
        bottom = 0;
        height = c;
      case ResizeEdge.bottomRight:
        left = null;
        right = 0;
        width = c;
        top = null;
        bottom = 0;
        height = c;
    }
    return Positioned(
      left: left,
      right: right,
      top: top,
      bottom: bottom,
      width: width,
      height: height,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanDown: (_) => mode.startResizing(edge),
      ),
    );
  }

  Widget _taskSection(AppState app) {
    final now = DateTime.now();
    final dayEnd = DateTime(now.year, now.month, now.day + 1);
    return StreamBuilder<List<TaskItem>>(
      stream: app.store.watchAllTasks(),
      initialData: app.store.allTasks(),
      builder: (context, snapshot) {
        final tasks =
            (snapshot.data ?? const <TaskItem>[])
                .where(
                  (task) =>
                      task.kind == TaskKind.task &&
                      !task.deleted &&
                      !task.completed &&
                      task.dueAt != null &&
                      task.dueAt!.isBefore(dayEnd),
                )
                .toList()
              ..sort((a, b) => a.dueAt!.compareTo(b.dueAt!));
        final visible = tasks.take(4).toList(growable: false);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '今日待办 · ${tasks.length} 项',
              style: Theme.of(context).textTheme.labelMedium,
            ),
            const SizedBox(height: 4),
            for (final task in visible)
              InkWell(
                onTap: () => _toggleTask(app, task),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(
                    children: [
                      Icon(
                        Icons.radio_button_unchecked,
                        size: 16,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          task.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        _dueLabel(task),
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                    ],
                  ),
                ),
              ),
            if (visible.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 18),
                child: Center(child: Text('今天没有待办')),
              ),
            const Spacer(),
            if (_adding)
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _input,
                      autofocus: true,
                      textInputAction: TextInputAction.done,
                      decoration: const InputDecoration(
                        hintText: '添加到今天',
                        isDense: true,
                      ),
                      onSubmitted: (value) => _addTask(app, value),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.check, size: 18),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _addTask(app, _input.text),
                  ),
                ],
              )
            else
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => setState(() => _adding = true),
                  icon: const Icon(Icons.add, size: 16),
                  label: const Text('快速添加'),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _habitSection(AppState app) {
    return ListenableBuilder(
      listenable: app.habits,
      builder: (context, _) {
        final stamp =
            DateTime.now().year * 10000 +
            DateTime.now().month * 100 +
            DateTime.now().day;
        final snapshot = app.habits.snapshot;
        final checkins = {
          for (final item in snapshot.checkins.where((c) => c.stamp == stamp))
            item.habitId: item,
        };
        final habits = snapshot.habits
            .where((h) => h.dueToday)
            .take(4)
            .toList();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '今日习惯 · ${habits.length} 项',
              style: Theme.of(context).textTheme.labelMedium,
            ),
            const SizedBox(height: 4),
            for (final habit in habits)
              InkWell(
                onTap: checkins[habit.id]?.done == true
                    ? null
                    : () => app.habits.checkin(habit.id, stamp),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      Icon(
                        checkins[habit.id]?.done == true
                            ? Icons.check_circle
                            : Icons.radio_button_unchecked,
                        size: 16,
                        color: checkins[habit.id]?.done == true
                            ? Theme.of(context).colorScheme.primary
                            : Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          habit.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            if (habits.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 18),
                child: Center(child: Text('今天没有待打卡习惯')),
              ),
          ],
        );
      },
    );
  }

  Widget _countdownSection(AppState app) {
    return ListenableBuilder(
      listenable: app.countdowns,
      builder: (context, _) {
        final items = app.countdowns.items.toList()
          ..sort((a, b) {
            if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
            return a.days.compareTo(b.days);
          });
        final visible = items.take(3).toList(growable: false);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('倒数纪念日', style: Theme.of(context).textTheme.labelMedium),
            const SizedBox(height: 4),
            for (final item in visible)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    const Icon(Icons.hourglass_bottom_outlined, size: 16),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        item.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                    Text(
                      '${item.days} 天 ${item.hours} 小时',
                      style: Theme.of(context).textTheme.labelSmall,
                    ),
                  ],
                ),
              ),
            if (visible.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 18),
                child: Center(child: Text('还没有倒数日')),
              ),
          ],
        );
      },
    );
  }

  Widget _focusSection(AppState app) {
    // The countdown lives in the app-scoped timer so it keeps running while
    // switching between the widget and the full application.
    return AnimatedBuilder(
      animation: Listenable.merge([app.focus, app.focusTimer]),
      builder: (context, _) {
        final scheme = Theme.of(context).colorScheme;
        final timer = app.focusTimer;
        final stats = app.focus.stats;
        final total = timer.minutes * 60;
        final progress = total == 0
            ? 0.0
            : (1 - timer.remaining / total).clamp(0.0, 1.0);
        final minutes = timer.remaining ~/ 60;
        final seconds = timer.remaining % 60;
        final countdown =
            '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
        return LayoutBuilder(
          builder: (context, constraints) {
            // The widget body can be as short as ~170px. Reserve room for the
            // label, stats and controls, then give the rest to the ring.
            final ringSize = (constraints.maxHeight - 104).clamp(56.0, 104.0);
            final ring = SizedBox(
              width: ringSize,
              height: ringSize,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Positioned.fill(
                    child: CustomPaint(
                      painter: _FocusRingPainter(
                        progress: progress,
                        track: scheme.surfaceContainerHighest,
                        color: scheme.primary,
                      ),
                    ),
                  ),
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        countdown,
                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                          fontSize: ringSize * 0.25,
                          fontWeight: FontWeight.w700,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        timer.running
                            ? '专注中'
                            : !timer.hasStarted
                            ? '准备开始'
                            : '已暂停',
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                          fontSize: 10,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            );
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Text(
                      '今日专注',
                      style: Theme.of(context).textTheme.labelMedium,
                    ),
                    const Spacer(),
                    Text(
                      '${timer.minutes} 分钟',
                      style: Theme.of(context).textTheme.labelSmall
                          ?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    _stat(context, '${stats.todayFocusMinutes}', '分钟'),
                    _stat(context, '${stats.todayPomodoroCount}', '番茄'),
                    _stat(context, '${stats.goal}', '目标'),
                  ],
                ),
                const Spacer(),
                Center(child: ring),
                const Spacer(),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    SizedBox(
                      height: 30,
                      child: FilledButton.icon(
                        onPressed: () =>
                            timer.running ? timer.pause() : timer.start(),
                        icon: Icon(
                          timer.running ? Icons.pause : Icons.play_arrow,
                          size: 15,
                        ),
                        label: Text(timer.running ? '暂停' : '开始专注'),
                        style: FilledButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          textStyle: const TextStyle(fontSize: 12),
                        ),
                      ),
                    ),
                    if (timer.hasStarted)
                      IconButton(
                        tooltip: '重置计时',
                        icon: const Icon(Icons.refresh_rounded, size: 16),
                        visualDensity: VisualDensity.compact,
                        onPressed: timer.reset,
                      ),
                  ],
                ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _stat(BuildContext context, String value, String label) {
    return Column(
      children: [
        Text(value, style: Theme.of(context).textTheme.titleMedium),
        Text(label, style: Theme.of(context).textTheme.labelSmall),
      ],
    );
  }

  Future<void> _toggleTask(AppState app, TaskItem task) async {
    await app.repository.toggleCompleted(task.id);
    if (mounted) setState(() {});
  }

  Future<void> _addTask(AppState app, String raw) async {
    final title = raw.trim();
    if (title.isEmpty) return;
    final lists = app.store.listsSnapshot();
    final listId =
        app.store.inbox()?.id ?? (lists.isEmpty ? null : lists.first.id);
    if (listId == null) return;
    final now = DateTime.now();
    await app.repository.createTask(
      title: title,
      listId: listId,
      dueAt: DateTime(now.year, now.month, now.day, 23, 59),
    );
    _input.clear();
    if (mounted) setState(() => _adding = false);
  }

  static String _dueLabel(TaskItem task) {
    final due = task.dueAt!.toLocal();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    if (task.allDay) return '全天';
    if (due.isBefore(today)) return '逾期';
    if (due.year == today.year &&
        due.month == today.month &&
        due.day == today.day) {
      return '${due.hour.toString().padLeft(2, '0')}:${due.minute.toString().padLeft(2, '0')}';
    }
    return '${due.month}/${due.day}';
  }
}

class _FocusRingPainter extends CustomPainter {
  const _FocusRingPainter({
    required this.progress,
    required this.track,
    required this.color,
  });

  final double progress;
  final Color track;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = (size.shortestSide - 6) / 2;
    final rect = Rect.fromCircle(center: center, radius: radius);
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..color = track
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6,
    );
    if (progress <= 0) return;
    canvas.drawArc(
      rect,
      -1.5707963267948966,
      6.283185307179586 * progress,
      false,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_FocusRingPainter old) =>
      old.progress != progress || old.track != track || old.color != color;
}
