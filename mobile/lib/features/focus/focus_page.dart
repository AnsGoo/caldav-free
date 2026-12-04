import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../app_state.dart';
import '../../core/ui_utils.dart';
import '../../data/focus/focus_api.dart';
import '../../data/focus/focus_store.dart';
import '../../data/focus/focus_timer_controller.dart';
import '../../design/components.dart';
import '../../design/format.dart';

class FocusPage extends StatefulWidget {
  const FocusPage({super.key});

  @override
  State<FocusPage> createState() => _FocusPageState();
}

class _FocusPageState extends State<FocusPage> {
  FocusStore? _store;
  FocusTimerController? _timer;
  List<FocusSession> _sessions = const [];
  FocusStats _stats = const FocusStats();

  @override
  void initState() {
    super.initState();
    final app = context.read<AppState>();
    _attach(app.focus);
    _attachTimer(app.focusTimer);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final app = context.read<AppState>();
    _attach(app.focus);
    _attachTimer(app.focusTimer);
  }

  void _attachTimer(FocusTimerController timer) {
    if (identical(_timer, timer)) return;
    _timer?.removeListener(_onTimerChanged);
    _timer?.onCompleted = null;
    _timer = timer
      ..addListener(_onTimerChanged)
      ..onCompleted = _onCompleted;
  }

  void _onCompleted() {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('专注完成，已记录 ${_timerController.minutes} 分钟')),
    );
  }

  void _onTimerChanged() {
    if (mounted) setState(() {});
  }

  /// The store is app-scoped and pushes mirror updates on its own; the page
  /// only repaints when it says the data changed.
  void _attach(FocusStore store) {
    if (identical(_store, store)) return;
    _store?.removeListener(_onStoreChanged);
    _store = store..addListener(_onStoreChanged);
    _sessions = store.sessions;
    _stats = store.stats;
  }

  void _onStoreChanged() {
    final store = _store;
    if (store == null || !mounted) return;
    setState(() {
      _sessions = store.sessions;
      _stats = store.stats;
    });
  }

  @override
  void dispose() {
    _timer?.removeListener(_onTimerChanged);
    if (_timer?.onCompleted == _onCompleted) _timer?.onCompleted = null;
    _store?.removeListener(_onStoreChanged);
    super.dispose();
  }

  FocusTimerController get _timerController =>
      _timer ?? context.read<AppState>().focusTimer;

  void _start() {
    HapticFeedback.lightImpact();
    _timerController.start();
  }

  void _pause() {
    HapticFeedback.selectionClick();
    _timerController.pause();
  }

  void _reset() {
    HapticFeedback.selectionClick();
    _timerController.reset();
  }

  void _setMinutes(int minutes) => _timerController.setMinutes(minutes);

  Widget _primaryButton(BuildContext context) {
    final timer = _timerController;
    return SizedBox(
      width: 148,
      child: FilledButton(
        onPressed: timer.running ? _pause : _start,
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, 42),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(21),
          ),
        ),
        child: Text(timer.running ? '暂停' : '开始'),
      ),
    );
  }

  Widget _resetButton(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return IconButton(
      tooltip: '重置计时',
      onPressed: _reset,
      style: IconButton.styleFrom(
        minimumSize: const Size(42, 42),
        maximumSize: const Size(42, 42),
        backgroundColor: scheme.surface,
        foregroundColor: scheme.onSurfaceVariant,
        shape: const CircleBorder(),
      ),
      icon: const Icon(Icons.refresh_rounded, size: 19),
    );
  }

  Future<void> _deleteSession(FocusSession session) async {
    try {
      await _store?.deleteSession(session.id);
    } catch (error, stack) {
      debugPrint('专注记录本地删除失败: $error\n$stack');
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('删除失败，请稍后重试')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final timer = _timerController;
    final total = timer.minutes * 60;
    final progress = total == 0
        ? 0.0
        : (1 - timer.remaining / total).clamp(0.0, 1.0);
    final minutes = timer.remaining ~/ 60;
    final seconds = timer.remaining % 60;
    final stats = _stats;
    final ringSize = (MediaQuery.sizeOf(context).width - 56).clamp(
      228.0,
      286.0,
    );
    final wide = isWideLayout(context);
    final ring = SizedBox(
      width: ringSize,
      height: ringSize,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(
            child: CustomPaint(
              painter: _RingPainter(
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
                '$minutes:${seconds.toString().padLeft(2, '0')}',
                style: theme.textTheme.displayLarge?.copyWith(
                  fontSize: 58,
                  fontWeight: FontWeight.w300,
                  letterSpacing: -2.4,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(height: 6),
              Text(
                timer.running
                    ? '专注中'
                    : !timer.hasStarted
                    ? '准备开始'
                    : '已暂停',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ],
      ),
    );

    return Scaffold(
      appBar: AppBar(
        toolbarHeight: compactAppBarHeight(context, defaultHeight: 88),
        title: compactAppBarTitle(
          context,
          title: Text(
            '专注',
            style: theme.textTheme.headlineMedium?.copyWith(
              fontSize: compactTitleFontSize(context),
            ),
          ),
          subtitle: Text(
            '今日 ${stats.todayFocusMinutes} 分钟 · '
            '${stats.todayPomodoroCount}/${stats.goal} 番茄',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
        children: [
          const SizedBox(height: 18),
          Center(
            child: wide
                // 横屏：开始/暂停放左边、重置放右边，纵向不再额外占行。
                ? Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      _primaryButton(context),
                      const SizedBox(width: 20),
                      ring,
                      const SizedBox(width: 20),
                      _resetButton(context),
                    ],
                  )
                : ring,
          ),
          const SizedBox(height: 28),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              for (final value in FocusTimerController.durations) ...[
                _DurationPill(
                  minutes: value,
                  selected: timer.minutes == value,
                  enabled: !timer.running,
                  onTap: () => _setMinutes(value),
                ),
                if (value != FocusTimerController.durations.last)
                  const SizedBox(width: 8),
              ],
            ],
          ),
          if (!wide) ...[
            const SizedBox(height: 22),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _primaryButton(context),
                const SizedBox(width: 10),
                _resetButton(context),
              ],
            ),
          ],
          const SizedBox(height: 30),
          AppSectionLabel(
            title: '最近专注',
            trailing: Text(
              '累计 ${stats.totalFocusMinutes} 分钟',
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          if (_sessions.isEmpty)
            AppCard(
              padding: const EdgeInsets.symmetric(vertical: 22),
              child: Center(
                child: Text(
                  '还没有专注记录',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            )
          else
            AppCard(
              padding: EdgeInsets.zero,
              child: Column(
                children: [
                  for (var i = 0; i < _sessions.length && i < 8; i++) ...[
                    _SessionRow(
                      session: _sessions[i],
                      onDelete: () => _deleteSession(_sessions[i]),
                    ),
                    if (i != _sessions.length - 1 && i != 7)
                      Divider(
                        height: 1,
                        indent: 64,
                        endIndent: 16,
                        color: scheme.outlineVariant,
                      ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  const _RingPainter({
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
    final radius = (size.shortestSide - 14) / 2;
    final rect = Rect.fromCircle(center: center, radius: radius);
    final trackPaint = Paint()
      ..color = track
      ..style = PaintingStyle.stroke
      ..strokeWidth = 10;
    canvas.drawCircle(center, radius, trackPaint);
    if (progress <= 0) return;
    final progressPaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 10
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(
      rect,
      -1.5707963267948966,
      6.283185307179586 * progress,
      false,
      progressPaint,
    );
  }

  @override
  bool shouldRepaint(_RingPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.track != track ||
      oldDelegate.color != color;
}

class _DurationPill extends StatelessWidget {
  const _DurationPill({
    required this.minutes,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  final int minutes;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: selected ? scheme.primaryContainer : Colors.transparent,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(999),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
          child: Text(
            '$minutes 分钟',
            style: Theme.of(context).textTheme.labelLarge?.copyWith(
              color: selected
                  ? scheme.primary
                  : scheme.onSurfaceVariant.withValues(
                      alpha: enabled ? 1 : 0.5,
                    ),
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}

class _SessionRow extends StatelessWidget {
  const _SessionRow({required this.session, required this.onDelete});

  final FocusSession session;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final minutes = (session.durationSeconds / 60).round();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 6, 10),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: scheme.primaryContainer,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(Icons.timer_rounded, size: 18, color: scheme.primary),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  session.title.isEmpty ? '专注' : session.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall,
                ),
                const SizedBox(height: 2),
                Text(
                  session.startedAt == null
                      ? '$minutes 分钟'
                      : '${relativeTime(session.startedAt)} · $minutes 分钟',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: '删除记录',
            onPressed: onDelete,
            icon: Icon(
              Icons.close_rounded,
              size: 18,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
