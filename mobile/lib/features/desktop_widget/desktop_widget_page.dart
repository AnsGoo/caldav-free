import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:window_manager/window_manager.dart';

import '../../app_state.dart';
import '../../core/models.dart';
import '../../design/app_theme.dart';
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

  /// Mirrors DesktopWidgetController.widgetCornerRadius: the window region on
  /// Windows is cut with the same value, otherwise the card's corners and the
  /// window edge would disagree by a pixel or two.
  static const _cardRadius = DesktopWidgetController.widgetCornerRadius;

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

  /// 窗口背后是深色烟熏玻璃（hudWindow + darkAqua），固定深色，不跟随应用
  /// 主题切换。这里只保证进入页面时把玻璃状态同步一次。
  bool _glassSynced = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_glassSynced) return;
    _glassSynced = true;
    context.read<DesktopWidgetController>().syncGlass(dark: true);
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
    final mode = context.watch<DesktopWidgetController>();
    if (!mode.supportsNativeGlass) return _buildCard(context);
    // 窗口背后是深色烟熏玻璃：卡片内容必须固定用深色主题，浅色文字才在
    // 烟熏底上读得清。Builder 提供一层新的 context，让下面所有
    // Theme.of(context) 都读到这里的深色主题。
    final accent = parseAccent(context.watch<AppState>().accent);
    return Theme(
      data: buildAppTheme(Brightness.dark, accent: accent),
      child: Builder(builder: _buildCard),
    );
  }

  Widget _buildCard(BuildContext context) {
    final app = context.watch<AppState>();
    final mode = context.watch<DesktopWidgetController>();
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    // macOS 的窗口背后是真实的磨砂玻璃，Windows 开启磨砂后是 acrylic；
    // 都没有时只能靠应用内的不透明背板托住文字。
    final glassy = mode.supportsNativeGlass;
    // 有磨砂时色块只留一点品牌色（否则等于在玻璃上又糊了一层），没有磨砂
    // 时保持原来的浓度。
    final tint = glassy ? 0.45 : 1.0;
    final minBorder = glassy ? 0.24 : 0.14;
    // 玻璃上的文字必须压在足够深的底上：浅色壁纸 + 100% 透明时白字会糊成
    // 一片。88% 是下限，实心时回到满对比。
    final contentOpacity = glassy
        ? 0.88 + 0.12 * mode.widgetOpacity
        : 0.72 + 0.28 * mode.widgetOpacity;
    // Windows 玻璃态只能用系统的 8 DIP 圆角（DWM 会忽略 SetWindowRgn），
    // 卡片自己的曲线必须跟着变，否则 outline 的圆弧会被窗口裁掉。macOS 的
    // 窗口圆角由系统自己画，卡片照旧用 14。
    final radius = glassy && Platform.isWindows
        ? DesktopWidgetController.widgetGlassCornerRadius
        : _cardRadius;

    return Material(
      // 磨砂玻璃平台：根层必须真透明，否则 Flutter 会把原生模糊整个盖住，
      // 透明度又变回「换一块纯色」。没有原生玻璃的平台：根层保持不透明，
      // 卡片透出来的只能是应用自己画的背板，绝不是桌面壁纸。
      key: const ValueKey('desktop-widget-surface'),
      color: glassy ? Colors.transparent : scheme.surfaceContainerHighest,
      child: Stack(
        children: [
          // 这里刻意不再叠加「暗烟」黑层。深色烟熏由原生 tint 完成
          // （DesktopWidgetController.widgetTintAlpha → accent acrylic 的可
          // 染色 tint）：tint 在窗口层、黑层在内容层，叠起来就是双重遮挡，
          // 100% 透明时背景被压成一片中灰，壁纸颜色一点都看不到。
          // 一层有层次的色块背板。卡片 alpha 越低，这些色块就越明显；
          // 100% 透明度时卡片底色完全消失，只剩文字浮在磨砂玻璃上。
          // 不用 BackdropFilter：Flutter 的模糊只作用于本图层内的内容，
          // 采样不到窗口背后的桌面，加了只会把卡片压暗压灰。
          Positioned.fill(
            child: DecoratedBox(
              key: const ValueKey('desktop-widget-backdrop'),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    scheme.primary.withValues(
                      alpha: (isDark ? 0.20 : 0.13) * tint,
                    ),
                    scheme.secondary.withValues(
                      alpha: (isDark ? 0.10 : 0.06) * tint,
                    ),
                    Colors.transparent,
                  ],
                  stops: const [0, 0.45, 1],
                ),
              ),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(0.95, 0.95),
                    radius: 1.0,
                    colors: [
                      scheme.tertiary.withValues(
                        alpha: (isDark ? 0.18 : 0.10) * tint,
                      ),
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
              borderRadius: BorderRadius.circular(radius),
              child: Container(
                key: const ValueKey('desktop-widget-card'),
                decoration: BoxDecoration(
                  // 玻璃平台上卡片只承担「实心度」，深色烟熏交给原生 tint：
                  // 两者都按满值算就是一块实心板，所以这里按 0.8 收一档。
                  color: scheme.surface.withValues(
                    alpha: glassy
                        ? mode.widgetOpacity * 0.8
                        : mode.widgetOpacity,
                  ),
                  borderRadius: BorderRadius.circular(radius),
                  border: Border.all(
                    // Keep the rounded outline visible even at 100%
                    // transparency, otherwise the card loses its shape — but
                    // keep it faint: a strong outline reads as a solid panel
                    // and undoes the whole point of the slider. On glass the
                    // outline needs a bit more weight to read against a
                    // blurred wallpaper.
                    color: scheme.outlineVariant.withValues(
                      alpha: mode.widgetOpacity < minBorder
                          ? minBorder
                          : mode.widgetOpacity,
                    ),
                    width: 1,
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: Opacity(
                  key: const ValueKey('desktop-widget-content'),
                  opacity: contentOpacity,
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
                            if (mode.canOfferGlass)
                              IconButton(
                                tooltip: mode.supportsNativeGlass
                                    ? '关闭窗口磨砂'
                                    : '开启窗口磨砂（透出桌面壁纸）',
                                icon: Icon(
                                  mode.supportsNativeGlass
                                      ? Icons.blur_on
                                      : Icons.blur_off,
                                  size: 16,
                                  color: mode.supportsNativeGlass
                                      ? scheme.primary
                                      : null,
                                ),
                                visualDensity: VisualDensity.compact,
                                onPressed: () => mode.setNativeGlass(
                                  !mode.supportsNativeGlass,
                                ),
                              ),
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
                              // 没有磨砂时窗口本身不透明，滑块拖到 100% 也
                              // 只能把卡片淡成和窗口一样的浅色板——用户会以
                              // 为滑块坏了。这里把标签直接换成一键开启的入
                              // 口，不再多加一行（组件最矮只有 200pt，多一行
                              // 就会把正文挤爆）。
                              if (!glassy && mode.canOfferGlass)
                                Tooltip(
                                  message: '窗口不透明：开启磨砂后滑块才会透出模糊的桌面',
                                  child: TextButton(
                                    onPressed: () => mode.setNativeGlass(true),
                                    style: TextButton.styleFrom(
                                      visualDensity: VisualDensity.compact,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 4,
                                      ),
                                      minimumSize: const Size(0, 20),
                                      tapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                      textStyle: theme.textTheme.labelSmall
                                          ?.copyWith(color: scheme.primary),
                                    ),
                                    child: const Text('开启磨砂'),
                                  ),
                                )
                              else
                                Tooltip(
                                  message: glassy
                                      ? '向右越通透：壁纸被模糊后透出来，细节仍不可辨'
                                      : '向右卡片底色越淡；窗口本身不透明，透不出桌面',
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
                            // 这里必须把 _buildCard 的 context 往下传：卡片
                            // 自己的深色主题只挂在 Builder 上，State 的
                            // this.context 读到的还是外层（可能是浅色）主题，
                            // 那样输入框文字会是黑字，压在深色磨砂上看不清。
                            0 => _taskSection(context, app),
                            1 => _habitSection(context, app),
                            2 => _countdownSection(context, app),
                            _ => _focusSection(context, app),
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

  Widget _taskSection(BuildContext context, AppState app) {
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
                  Expanded(child: _quickAddField(context, app)),
                  const SizedBox(width: 6),
                  _quickAddConfirm(context, app),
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

  /// 卡片内的快速添加输入框。主题里那套表单样式是按整页表单调的：上下各
  /// 16pt 内边距 + 16pt 提示文字 + 16 半径填充底，落到 340pt 宽的卡片里就是
  /// 一块 56pt 高的黑砖，比整个列表还抢眼。这里单独收一套小号样式：约 30pt
  /// 高、12.5pt 文字、9 半径，底色用半透明前景色叠在玻璃上，而不是实心色块。
  Widget _quickAddField(BuildContext context, AppState app) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final radius = BorderRadius.circular(9);
    return TextField(
      controller: _input,
      autofocus: true,
      cursorHeight: 15,
      style: text.bodySmall?.copyWith(
        color: scheme.onSurface,
        fontSize: 12.5,
        height: 1.3,
      ),
      textInputAction: TextInputAction.done,
      onSubmitted: (value) => _addTask(app, value),
      decoration: InputDecoration(
        hintText: '添加到今天',
        isDense: true,
        filled: true,
        // 半透明叠加：烟熏玻璃上一层实心深灰会显得又重又假。
        fillColor: scheme.onSurface.withValues(alpha: 0.08),
        hintStyle: text.bodySmall?.copyWith(
          color: scheme.onSurfaceVariant.withValues(alpha: 0.85),
          fontSize: 12.5,
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        border: OutlineInputBorder(
          borderRadius: radius,
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: radius,
          borderSide: BorderSide(
            color: scheme.outlineVariant.withValues(alpha: 0.28),
          ),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: radius,
          borderSide: BorderSide(color: scheme.primary.withValues(alpha: 0.7)),
        ),
      ),
    );
  }

  /// 回车之外的第二入口。30×30 主色小方块，跟输入框同高、同圆角；默认的
  /// IconButton（主题里 minimumSize 40×40）会把这一行重新撑成一块大按钮。
  Widget _quickAddConfirm(BuildContext context, AppState app) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      width: 30,
      height: 30,
      child: IconButton(
        tooltip: '添加到今天',
        onPressed: () => _addTask(app, _input.text),
        padding: EdgeInsets.zero,
        iconSize: 16,
        icon: const Icon(Icons.check),
        style: IconButton.styleFrom(
          backgroundColor: scheme.primary,
          foregroundColor: scheme.onPrimary,
          minimumSize: const Size(30, 30),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
        ),
      ),
    );
  }

  Widget _habitSection(BuildContext context, AppState app) {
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

  Widget _countdownSection(BuildContext context, AppState app) {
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

  Widget _focusSection(BuildContext context, AppState app) {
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
