import 'dart:io' show Platform;

import 'package:caldav_free/app_state.dart';
import 'package:caldav_free/core/models.dart';
import 'package:caldav_free/data/countdowns/countdown_store.dart';
import 'package:caldav_free/data/db/local_store.dart';
import 'package:caldav_free/data/focus/focus_store.dart';
import 'package:caldav_free/data/habits/habit_api.dart';
import 'package:caldav_free/data/habits/habit_store.dart';
import 'package:caldav_free/data/session/credentials.dart';
import 'package:caldav_free/data/tasks_repository.dart';
import 'package:caldav_free/design/app_theme.dart';
import 'package:caldav_free/features/desktop_widget/desktop_widget_page.dart';
import 'package:caldav_free/platform/desktop_widget_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:window_manager/window_manager.dart';

class _Adapter implements DesktopWindowAdapter {
  _Adapter({this.glassy = true, bool? preferGlass})
    : preferGlass = preferGlass ?? glassy;

  /// True on macOS: the runner draws a real frosted backdrop, so the Dart tree
  /// is allowed to be transparent.
  final bool glassy;

  /// The platform default for the glass toggle. Can differ from [glassy] to
  /// model "capable, but the user turned it off".
  final bool preferGlass;

  @override
  bool get supportsNativeGlass => glassy;

  @override
  bool get glassOnByDefault => preferGlass;

  @override
  Future<void> probeGlass() async {}

  @override
  Future<bool> setWidgetGlass({
    required bool enabled,
    required double frost,
    required bool dark,
    required double tint,
  }) async => glassy && enabled;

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

  @override
  bool get supportsResize => true;

  @override
  bool get dragsFromContent => false;
}

class _CardFixture {
  const _CardFixture(this.store, this.app, this.mode);

  final LocalStore store;
  final AppState app;
  final DesktopWidgetController mode;
}

Future<_CardFixture> _pumpCard(
  WidgetTester tester, {
  bool glassy = true,
  bool? preferGlass,
  Brightness appBrightness = Brightness.dark,
}) async {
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
    adapter: _Adapter(glassy: glassy, preferGlass: preferGlass),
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
      child: MaterialApp(
        // 默认按生产环境的深色应用壳来跑；需要验证「卡片内主题覆盖」的用例
        // 会显式传浅色壳，这样才能区分覆盖有没有生效。
        theme: buildAppTheme(appBrightness),
        home: const Scaffold(
          body: SizedBox(width: 340, height: 268, child: DesktopWidgetPage()),
        ),
      ),
    ),
  );
  await tester.pump();
  return _CardFixture(store, app, mode);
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

  testWidgets('quick add field stays compact inside the card', (tester) async {
    await _pumpCard(tester);

    await tester.tap(find.text('快速添加'));
    await tester.pumpAndSettle();

    // 主题里的表单样式（上下各 16pt 内边距 + 16pt 提示文字）是按整页表单
    // 调的，直接搬进卡片会撑成 56pt 高的黑砖。这里锁死行高，防止回退。
    final field = tester.getSize(find.byType(TextField));
    expect(field.height, lessThan(36));
    expect(field.width, greaterThan(150));

    final confirm = tester.getSize(find.byTooltip('添加到今天'));
    expect(confirm.height, lessThan(34));
    expect(confirm.width, lessThan(34));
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

  testWidgets('the pin button freezes and releases the widget', (tester) async {
    final store = LocalStore.memory();
    final app = AppState(
      store: store,
      credentials: MemoryCredentialsStore(),
      repository: TaskRepository(store),
      habits: HabitStore.inMemory(),
      countdowns: CountdownStore.inMemory(),
      focus: FocusStore.inMemory(),
    );
    final adapter = _Adapter();
    final mode = DesktopWidgetController(store, adapter: adapter, enabled: true)
      ..isWidgetMode = true;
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

    // Unpinned: the outlined pin offers to lock the card in place.
    expect(find.byIcon(Icons.push_pin_outlined), findsOneWidget);
    await tester.tap(find.byTooltip('钉住（锁定位置和大小）'));
    await tester.pumpAndSettle();

    expect(mode.isPinned, isTrue);
    expect(find.byIcon(Icons.push_pin), findsOneWidget);
    expect(await store.metaValue(DesktopWidgetController.pinnedKey), '1');

    await tester.tap(find.byTooltip('取消钉住'));
    await tester.pumpAndSettle();

    expect(mode.isPinned, isFalse);
    expect(find.byIcon(Icons.push_pin_outlined), findsOneWidget);
  });

  testWidgets('a pinned card refuses to open the full app', (tester) async {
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

    // Unpinned: the escape hatch is live.
    var expand = tester.widget<IconButton>(
      find.widgetWithIcon(IconButton, Icons.open_in_full),
    );
    expect(expand.onPressed, isNotNull);

    await tester.tap(find.byTooltip('钉住（锁定位置和大小）'));
    await tester.pumpAndSettle();
    expect(mode.isPinned, isTrue);

    // Pinned: the button is disabled, so the frozen card cannot be swapped for
    // the full app (which would unfreeze the window).
    expand = tester.widget<IconButton>(
      find.widgetWithIcon(IconButton, Icons.open_in_full),
    );
    expect(expand.onPressed, isNull);
    await tester.tap(find.byTooltip('已钉住，取消钉住后可打开完整应用'));
    await tester.pumpAndSettle();
    expect(mode.isWidgetMode, isTrue);

    // Unpinning restores it.
    await tester.tap(find.byTooltip('取消钉住'));
    await tester.pumpAndSettle();
    expand = tester.widget<IconButton>(
      find.widgetWithIcon(IconButton, Icons.open_in_full),
    );
    expect(expand.onPressed, isNotNull);
    await tester.tap(find.byTooltip('打开完整应用'));
    await tester.pumpAndSettle();
    expect(mode.isWidgetMode, isFalse);
  });

  group('desktop widget card transparency', () {
    const cardKey = ValueKey('desktop-widget-card');

    double cardAlpha(WidgetTester tester) {
      final container = tester.widget<Container>(find.byKey(cardKey));
      return (container.decoration! as BoxDecoration).color!.a;
    }

    double borderAlpha(WidgetTester tester) {
      final container = tester.widget<Container>(find.byKey(cardKey));
      final border = (container.decoration! as BoxDecoration).border as Border;
      return border.top.color.a;
    }

    double contentOpacity(WidgetTester tester) {
      final opacity = tester.widget<Opacity>(
        find.byKey(const ValueKey('desktop-widget-content')),
      );
      return opacity.opacity;
    }

    /// 深色烟熏只有一处：原生 accent tint。页面里再叠一层黑就是双重遮挡，
    /// 100% 透明会被压成一片中灰 —— 这正是「透明感不足」的现场。
    void expectNoDartSmoke(WidgetTester tester) {
      expect(find.byKey(const ValueKey('desktop-widget-smoke')), findsNothing);
    }

    testWidgets('slider reads transparency, not card solidness', (
      tester,
    ) async {
      final fixture = await _pumpCard(tester);

      expect(fixture.mode.widgetOpacity, closeTo(0.60, 0.001));
      expect(fixture.mode.widgetTransparency, closeTo(0.40, 0.001));
      // 玻璃上卡片只承担 80% 的实心度，深色烟熏由原生 tint 负责；两处都按
      // 满值算就又是一块实心板。
      expect(cardAlpha(tester), closeTo(0.48, 0.001));
      expect(fixture.mode.widgetTintAlpha, closeTo(0.592, 0.001));
      expectNoDartSmoke(tester);
      expect(contentOpacity(tester), closeTo(0.952, 0.001));
      // The old BackdropFilter sat on top of a near-solid backing, so it only
      // darkened and flattened the card instead of adding depth.
      expect(find.byType(BackdropFilter), findsNothing);

      await fixture.mode.setWidgetOpacity(1);
      await tester.pump();

      // 100% solidness is 0% transparency. Previously the slider showed the
      // solidness value, so dragging to "100%" made the card *less* see-through
      // and looked like nothing happened.
      expect(fixture.mode.widgetTransparency, 0.0);
      expect(cardAlpha(tester), closeTo(0.8, 0.001));
      expect(fixture.mode.widgetTintAlpha, closeTo(0.76, 0.001));
      expect(
        await fixture.store.metaValue(DesktopWidgetController.opacityKey),
        '1.000',
      );
    });

    testWidgets('100% transparency removes the card background', (
      tester,
    ) async {
      final fixture = await _pumpCard(tester);

      await tester.tap(find.byTooltip('卡片透明度'));
      await tester.pumpAndSettle();

      final slider = tester.widget<Slider>(find.byType(Slider));
      slider.onChanged!(1.0);
      slider.onChangeEnd!(1.0);
      await tester.pumpAndSettle();

      expect(fixture.mode.widgetOpacity, 0.0);
      expect(cardAlpha(tester), 0.0);
      // 卡片底色消失后，暗度只剩原生那层薄烟：壁纸的颜色和明暗要能透出来，
      // 同时白字还压得住，所以 tint 保留 0.34 的下限。
      expect(fixture.mode.widgetTintAlpha, closeTo(0.34, 0.001));
      expect(contentOpacity(tester), closeTo(0.88, 0.001));
      expect(find.text('100%'), findsWidgets);
      // Even fully see-through, the rounded outline stays visible — but only
      // faintly, so it does not read as a solid panel.
      expect(borderAlpha(tester), closeTo(0.24, 0.001));
      expect(
        await fixture.store.metaValue(DesktopWidgetController.opacityKey),
        '0.000',
      );
    });

    testWidgets('slider previews live but writes SQLite only once', (
      tester,
    ) async {
      final fixture = await _pumpCard(tester);
      expect(find.byType(Slider), findsNothing);

      await tester.tap(find.byTooltip('卡片透明度'));
      await tester.pumpAndSettle();

      final slider = tester.widget<Slider>(find.byType(Slider));
      expect(slider.value, closeTo(0.40, 0.001));
      expect(slider.min, 0.0);
      expect(slider.max, 1.0);
      expect(slider.divisions, 20);

      // 35% shown on the slider == 65% card solidness.
      slider.onChanged!(0.35);
      await tester.pump();

      expect(fixture.mode.widgetOpacity, closeTo(0.65, 0.001));
      expect(cardAlpha(tester), closeTo(0.52, 0.001));
      expect(fixture.mode.widgetTintAlpha, closeTo(0.613, 0.001));
      expect(find.text('35%'), findsWidgets);
      // A native resize already taught us that per-frame SQLite writes jank
      // macOS; dragging must stay in memory until the gesture ends.
      expect(
        await fixture.store.metaValue(DesktopWidgetController.opacityKey),
        isNull,
      );

      slider.onChangeEnd!(0.35);
      await tester.pumpAndSettle();

      expect(
        await fixture.store.metaValue(DesktopWidgetController.opacityKey),
        '0.650',
      );
    });

    testWidgets('on macOS the root layer is clear so the native frost shows', (
      tester,
    ) async {
      // 用浅色应用壳来跑：深色烟熏玻璃要求卡片内固定深色主题，只有外层是
      // 浅色时这条断言才证明得了「内部覆盖」确实生效。
      final fixture = await _pumpCard(tester, appBrightness: Brightness.light);
      expect(fixture.mode.supportsNativeGlass, isTrue);

      final surface = tester.widget<Material>(
        find.byKey(const ValueKey('desktop-widget-surface')),
      );
      // An opaque root would cover the runner's NSVisualEffectView, which is
      // exactly why the slider used to have no visible effect.
      expect(surface.color!.a, 0.0);

      final backdrop = tester.widget<DecoratedBox>(
        find.byKey(const ValueKey('desktop-widget-backdrop')),
      );
      final gradient =
          (backdrop.decoration as BoxDecoration).gradient! as LinearGradient;
      // On glass the color blocks are only a faint brand tint: anything
      // stronger turns the frosted desktop back into a solid plate.
      for (final color in gradient.colors) {
        expect(color.a, lessThanOrEqualTo(0.12));
      }
      // No BackdropFilter: Flutter cannot sample what is behind the window, so
      // it would only darken the card.
      expect(find.byType(BackdropFilter), findsNothing);

      // 深色烟熏玻璃：外层可以是任意主题，卡片内部必须是深色，白字才读得清。
      expect(
        Theme.of(tester.element(find.byType(DesktopWidgetPage))).brightness,
        Brightness.light,
      );
      expect(
        Theme.of(
          tester.element(find.byKey(const ValueKey('desktop-widget-card'))),
        ).brightness,
        Brightness.dark,
      );

      // 快速添加输入框是唯一由 State 方法（而非 Builder 的 context）构建的
      // 控件：它一旦拿错主题，输入文字就是外层浅色主题的近黑字，压在深色
      // 磨砂玻璃上几乎看不见。
      await tester.tap(find.text('快速添加'));
      await tester.pumpAndSettle();
      final field = tester.widget<TextField>(find.byType(TextField));
      final fieldTheme = Theme.of(tester.element(find.byType(TextField)));
      expect(fieldTheme.brightness, Brightness.dark);
      expect(field.style!.color, fieldTheme.colorScheme.onSurface);
      expect(
        field.style!.color,
        isNot(buildAppTheme(Brightness.light).colorScheme.onSurface),
      );
      expect(
        field.decoration!.hintStyle!.color,
        isNot(buildAppTheme(Brightness.light).colorScheme.onSurfaceVariant),
      );
    });

    testWidgets('glass card matches the system 8 DIP corner on Windows', (
      tester,
    ) async {
      // Windows 圆角靠 DWMWA_WINDOW_CORNER_PREFERENCE，只有 8 DIP 一档，且
      // DWM 会忽略精确半径的窗口区域；卡片自己的 clip/描边必须跟着变，否则
      // 拐角处那段描边会被窗口裁掉，看着像没有描边的缺口。
      final fixture = await _pumpCard(tester, glassy: true);
      expect(fixture.mode.supportsNativeGlass, isTrue);

      final card = tester.widget<Container>(
        find.byKey(const ValueKey('desktop-widget-card')),
      );
      final decoration = card.decoration! as BoxDecoration;
      final radius = (decoration.borderRadius! as BorderRadius).topLeft.x;
      final expected = Platform.isWindows
          ? DesktopWidgetController.widgetGlassCornerRadius
          : DesktopWidgetController.widgetCornerRadius;
      expect(radius, expected);
      if (Platform.isWindows) expect(radius, 8.0);
    });

    testWidgets('without native glass the fallback stays opaque', (
      tester,
    ) async {
      final fixture = await _pumpCard(tester, glassy: false);
      expect(fixture.mode.supportsNativeGlass, isFalse);

      final surface = tester.widget<Material>(
        find.byKey(const ValueKey('desktop-widget-surface')),
      );
      // Windows has no frosted backdrop in this build: a clear root there
      // would expose the raw desktop, so the app keeps its own opaque backing.
      expect(surface.color!.a, 1.0);
      expect(find.byType(BackdropFilter), findsNothing);
      // 没有原生玻璃就不该有暗烟层：那层只会把浅色面板压灰。
      expectNoDartSmoke(tester);
      // 没有原生玻璃时卡片沿用外层主题（深色应用壳），不额外切主题。
      expect(
        Theme.of(
          tester.element(find.byKey(const ValueKey('desktop-widget-card'))),
        ).brightness,
        Brightness.dark,
      );

      await fixture.mode.setWidgetOpacity(0);
      await tester.pump();
      // 没有原生玻璃时内容也不许掉成残影：浅底上 0.40 的灰字读不出来，
      // 所以下限提到 0.72（见 desktop_widget_page.dart 的 contentOpacity）。
      expect(contentOpacity(tester), closeTo(0.72, 0.001));
      expect(borderAlpha(tester), closeTo(0.14, 0.001));
    });

    testWidgets('glass off offers a one-tap way back to transparency', (
      tester,
    ) async {
      // 平台有能力、但用户把磨砂关掉了：这正是「拖到 100% 却毫无变化」的
      // 现场，透明度面板必须解释原因并给出一键开启的入口。
      final fixture = await _pumpCard(tester, glassy: true, preferGlass: false);
      expect(fixture.mode.canOfferGlass, isTrue);
      expect(fixture.mode.supportsNativeGlass, isFalse);

      await tester.tap(find.byTooltip('卡片透明度'));
      await tester.pumpAndSettle();

      // 标签位置换成一键开启的入口：不额外占一行，200pt 高的卡片也放得下。
      expect(find.text('开启磨砂'), findsOneWidget);
      expect(find.text('透明度'), findsNothing);
      expect(fixture.mode.widgetTintAlpha, greaterThan(0.0));

      await tester.tap(find.text('开启磨砂'));
      await tester.pumpAndSettle();

      expect(fixture.mode.supportsNativeGlass, isTrue);
      expect(find.text('开启磨砂'), findsNothing);
      expect(find.text('透明度'), findsOneWidget);
      expectNoDartSmoke(tester);
    });

    testWidgets('saved opacity restores, clamps and falls back', (
      tester,
    ) async {
      final store = LocalStore.memory();
      await store.putMeta(DesktopWidgetController.modeKey, '1');
      await store.putMeta(DesktopWidgetController.opacityKey, '0.700');
      final controller = DesktopWidgetController(
        store,
        adapter: _Adapter(),
        enabled: true,
      );
      addTearDown(() async {
        controller.dispose();
        await store.dispose();
      });

      await controller.initialize();
      expect(controller.widgetOpacity, closeTo(0.7, 0.001));
      expect(controller.widgetTransparency, closeTo(0.3, 0.001));

      expect(DesktopWidgetController.minWidgetOpacity, 0.0);
      await controller.setWidgetOpacity(-1);
      expect(controller.widgetOpacity, 0.0);
      expect(
        await store.metaValue(DesktopWidgetController.opacityKey),
        '0.000',
      );

      await controller.setWidgetOpacity(9);
      expect(
        controller.widgetOpacity,
        DesktopWidgetController.maxWidgetOpacity,
      );

      await store.putMeta(DesktopWidgetController.opacityKey, 'not-a-number');
      final reloaded = DesktopWidgetController(
        store,
        adapter: _Adapter(),
        enabled: true,
      );
      addTearDown(reloaded.dispose);
      await reloaded.initialize();
      expect(
        reloaded.widgetOpacity,
        DesktopWidgetController.defaultWidgetOpacity,
      );
    });
  });
}
