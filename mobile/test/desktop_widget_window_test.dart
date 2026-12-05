import 'package:caldav_free/data/db/local_store.dart';
import 'package:caldav_free/platform/desktop_widget_window.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:window_manager/window_manager.dart';

class _FakeAdapter implements DesktopWindowAdapter {
  final List<DesktopWindowStyle> styles = <DesktopWindowStyle>[];
  final List<String> calls = <String>[];
  int ensureCount = 0;
  int dragCount = 0;
  int resizeCount = 0;
  ResizeEdge? lastResizeEdge;
  Offset position = const Offset(200, 150);
  Size size = const Size(900, 700);
  Rect? workArea;
  bool resizeSupported = true;
  bool contentDrag = false;
  bool? locked;
  Size? lockedMin;
  Size? lockedMax;

  @override
  bool get supportsResize => resizeSupported;

  @override
  bool get dragsFromContent => contentDrag;

  @override
  Future<Rect?> getWorkArea() async => workArea;

  @override
  Future<void> ensureInitialized() async {
    ensureCount++;
    calls.add('init');
  }

  @override
  Future<void> ensureReady() async => calls.add('ready');

  @override
  Future<void> apply(DesktopWindowStyle style) async {
    calls.add('apply');
    styles.add(style);
  }

  @override
  Future<Offset> getPosition() async => position;

  @override
  Future<Size> getSize() async => size;

  @override
  Future<void> startDragging() async => dragCount++;

  @override
  Future<void> startResizing(ResizeEdge edge) async {
    resizeCount++;
    lastResizeEdge = edge;
  }

  @override
  Future<void> setLocked({
    required bool locked,
    required Size minSize,
    required Size maxSize,
  }) async {
    this.locked = locked;
    lockedMin = minSize;
    lockedMax = maxSize;
  }

  @override
  bool get supportsNativeGlass => glassSupported;

  bool glassSupported = true;
  bool glassDefault = true;
  bool glassApplyFails = false;
  bool? glassEnabled;
  double? glassFrost;
  bool? glassDark;
  double? glassTint;

  @override
  bool get glassOnByDefault => glassDefault;

  @override
  Future<void> probeGlass() async {}

  @override
  Future<bool> setWidgetGlass({
    required bool enabled,
    required double frost,
    required bool dark,
    required double tint,
  }) async {
    calls.add('glass');
    glassEnabled = enabled;
    glassFrost = frost;
    glassDark = dark;
    glassTint = tint;
    if (enabled && glassApplyFails) {
      // The real Windows adapter drops its capability when the acrylic request
      // is refused, so the card can fall back to the opaque backing.
      glassSupported = false;
      return false;
    }
    return enabled && glassSupported;
  }
}

class _ThrowingApplyAdapter implements DesktopWindowAdapter {
  @override
  Future<void> ensureInitialized() async {}

  @override
  Future<void> ensureReady() async {}

  @override
  Future<void> apply(DesktopWindowStyle style) async {
    throw StateError('native window failure');
  }

  @override
  Future<Offset> getPosition() async => const Offset(10, 10);

  @override
  Future<Size> getSize() async => const Size(900, 700);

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

  @override
  bool get supportsNativeGlass => false;

  @override
  bool get glassOnByDefault => false;

  @override
  Future<void> probeGlass() async {}

  @override
  Future<bool> setWidgetGlass({
    required bool enabled,
    required double frost,
    required bool dark,
    required double tint,
  }) async => false;
}

void main() {
  // Mocking the method channels below needs a live test binding.
  TestWidgetsFlutterBinding.ensureInitialized();

  test('restores widget mode and saved position on startup', () async {
    final store = LocalStore.memory();
    await store.putMeta(DesktopWidgetController.modeKey, '1');
    await store.putMeta(DesktopWidgetController.positionKey, '120,80');
    final adapter = _FakeAdapter();
    final controller = DesktopWidgetController(
      store,
      adapter: adapter,
      enabled: true,
    );

    await controller.initialize();

    // Reading the mode must not touch the native window during startup.
    expect(controller.isWidgetMode, isTrue);
    expect(adapter.ensureCount, 0);
    expect(adapter.styles, isEmpty);

    await controller.applyWindowStateAfterFirstFrame();

    expect(adapter.ensureCount, 1);
    // ready must precede apply: setSkipTaskbar crashes natively otherwise.
    // Glass comes last: the runner must reshape the window before the frosted
    // backdrop is switched on.
    expect(adapter.calls, ['init', 'ready', 'apply', 'glass']);
    expect(adapter.glassEnabled, isTrue);
    expect(adapter.styles.single.widgetMode, isTrue);
    expect(adapter.styles.single.size, DesktopWidgetController.widgetSize);
    expect(adapter.styles.single.position, const Offset(120, 80));
    expect(
      adapter.styles.single.minSize,
      DesktopWidgetController.minWidgetSize,
    );
    expect(
      adapter.styles.single.maxSize,
      DesktopWidgetController.maxWidgetSize,
    );
  });

  test('resize forwards the edge and persists a clamped size', () async {
    final store = LocalStore.memory();
    final adapter = _FakeAdapter();
    final controller = DesktopWidgetController(
      store,
      adapter: adapter,
      enabled: true,
    );
    await controller.initialize();

    await controller.setWidgetMode(true);
    await controller.startResizing(ResizeEdge.bottomRight);
    expect(adapter.resizeCount, 1);
    expect(adapter.lastResizeEdge, ResizeEdge.bottomRight);

    // A native resize within bounds is stored verbatim.
    adapter.size = const Size(480, 400);
    await controller.persistResizedSize();
    expect(
      await store.metaValue(DesktopWidgetController.widgetSizeKey),
      '480,400',
    );

    // Too small is clamped up to the widget minimum.
    adapter.size = const Size(40, 30);
    await controller.persistResizedSize();
    expect(
      await store.metaValue(DesktopWidgetController.widgetSizeKey),
      '260,200',
    );

    // Too large is clamped down to the widget maximum.
    adapter.size = const Size(2000, 1500);
    await controller.persistResizedSize();
    expect(
      await store.metaValue(DesktopWidgetController.widgetSizeKey),
      '720,560',
    );
  });

  test(
    'the window gets a rounded region matching the card in widget mode',
    () async {
      final store = LocalStore.memory();
      await store.putMeta(DesktopWidgetController.modeKey, '1');
      final adapter = _FakeAdapter();
      final controller = DesktopWidgetController(
        store,
        adapter: adapter,
        enabled: true,
      );

      await controller.initialize();
      await controller.applyWindowStateAfterFirstFrame();
      expect(
        adapter.styles.single.cornerRadius,
        DesktopWidgetController.widgetCornerRadius,
      );

      await controller.setWidgetMode(false);
      // The full app must clear it: a region is window-space and survives the
      // resize, so a leftover radius would round the whole application window.
      expect(adapter.styles.last.cornerRadius, 0);
    },
  );

  test('restores a persisted widget size within bounds', () async {
    final store = LocalStore.memory();
    await store.putMeta(DesktopWidgetController.modeKey, '1');
    await store.putMeta(DesktopWidgetController.widgetSizeKey, '500,360');
    final adapter = _FakeAdapter();
    final controller = DesktopWidgetController(
      store,
      adapter: adapter,
      enabled: true,
    );

    await controller.initialize();
    await controller.applyWindowStateAfterFirstFrame();

    expect(adapter.styles.single.size, const Size(500, 360));
  });

  test('out-of-range persisted widget size is clamped on restore', () async {
    final store = LocalStore.memory();
    await store.putMeta(DesktopWidgetController.modeKey, '1');
    await store.putMeta(DesktopWidgetController.widgetSizeKey, '10,10');
    final adapter = _FakeAdapter();
    final controller = DesktopWidgetController(
      store,
      adapter: adapter,
      enabled: true,
    );

    await controller.initialize();
    await controller.applyWindowStateAfterFirstFrame();

    expect(adapter.styles.single.size, DesktopWidgetController.minWidgetSize);
  });

  test(
    'a card restored off-screen is pulled into the visible work area',
    () async {
      // 上一次卡片停在一块已经拔掉的显示器（或虚拟显示器驱动）上，x 远大于
      // 屏幕宽度。卡片同时隐藏了任务栏按钮，留在屏幕外就再也找不回来。
      const workArea = Rect.fromLTWH(0, 0, 2560, 1400);
      final store = LocalStore.memory();
      await store.putMeta(DesktopWidgetController.modeKey, '1');
      await store.putMeta(DesktopWidgetController.positionKey, '4284,154');
      final adapter = _FakeAdapter()..workArea = workArea;
      final controller = DesktopWidgetController(
        store,
        adapter: adapter,
        enabled: true,
      );

      await controller.initialize();
      await controller.applyWindowStateAfterFirstFrame();

      // 340x268 的卡片贴住右边缘：2560-340=2220，y 仍在工作区内。
      expect(adapter.styles.single.position, const Offset(2220, 154));
    },
  );

  test(
    'switching into the widget keeps the card on a visible display',
    () async {
      const workArea = Rect.fromLTWH(0, 0, 1920, 1040);
      final store = LocalStore.memory();
      await store.putMeta(DesktopWidgetController.positionKey, '2600,-300');
      final adapter = _FakeAdapter()..workArea = workArea;
      final controller = DesktopWidgetController(
        store,
        adapter: adapter,
        enabled: true,
      );
      await controller.initialize();

      await controller.setWidgetMode(true);

      expect(adapter.styles.last.position, const Offset(1580, 0));
    },
  );

  test('switching modes persists window geometry', () async {
    final store = LocalStore.memory();
    final adapter = _FakeAdapter();
    final controller = DesktopWidgetController(
      store,
      adapter: adapter,
      enabled: true,
    );
    await controller.initialize();
    expect(controller.isWidgetMode, isFalse);

    await controller.setWidgetMode(true);
    expect(controller.isWidgetMode, isTrue);
    expect(
      await store.metaValue(DesktopWidgetController.appSizeKey),
      '900,700',
    );
    expect(adapter.styles.last.widgetMode, isTrue);

    await controller.setWidgetMode(false);
    expect(controller.isWidgetMode, isFalse);
    expect(
      await store.metaValue(DesktopWidgetController.positionKey),
      '200,150',
    );
    expect(adapter.styles.last.widgetMode, isFalse);
    expect(adapter.styles.last.size, const Size(900, 700));

    await controller.startDragging();
    expect(adapter.dragCount, 1);
  });

  test('mode still switches when the native window call fails', () async {
    final store = LocalStore.memory();
    final adapter = _ThrowingApplyAdapter();
    final controller = DesktopWidgetController(
      store,
      adapter: adapter,
      enabled: true,
    );
    var notifications = 0;
    controller.addListener(() => notifications++);
    await controller.initialize();

    await controller.setWidgetMode(true);

    expect(controller.isWidgetMode, isTrue);
    // The UI is notified before touching the window, so a failing native
    // call cannot leave the app stuck on the old surface.
    expect(notifications, greaterThanOrEqualTo(1));
  });

  test('disabled controller never touches the window adapter', () async {
    final store = LocalStore.memory();
    final adapter = _FakeAdapter();
    final controller = DesktopWidgetController(
      store,
      adapter: adapter,
      enabled: false,
    );

    await controller.initialize();
    await controller.setWidgetMode(true);

    expect(controller.enabled, isFalse);
    expect(controller.isWidgetMode, isFalse);
    expect(adapter.ensureCount, 0);
    expect(adapter.styles, isEmpty);
  });

  group('desktop host mapping', () {
    test('both Windows and macOS enable the widget with a real adapter', () {
      for (final host in [DesktopHost.windows, DesktopHost.macos]) {
        expect(DesktopWidgetController.enabledForHost(host), isTrue);
        expect(
          DesktopWidgetController.adapterForHost(host),
          isA<WindowManagerAdapter>(),
        );
      }
    });

    test('other hosts keep the widget hidden behind a no-op adapter', () {
      expect(
        DesktopWidgetController.enabledForHost(DesktopHost.other),
        isFalse,
      );
      expect(
        DesktopWidgetController.adapterForHost(DesktopHost.other),
        isA<NoopDesktopWindowAdapter>(),
      );
    });

    test('controller honors the injected host by default', () {
      final store = LocalStore.memory();
      final mac = DesktopWidgetController(store, host: DesktopHost.macos);
      expect(mac.enabled, isTrue);

      final mobile = DesktopWidgetController(store, host: DesktopHost.other);
      expect(mobile.enabled, isFalse);
    });

    test('skipTaskbar is Windows-only so macOS keeps its Dock icon', () {
      expect(
        WindowManagerAdapter(host: DesktopHost.windows).skipTaskbar,
        isTrue,
      );
      expect(
        WindowManagerAdapter(host: DesktopHost.macos).skipTaskbar,
        isFalse,
      );
    });

    test('resize handles are Windows-only (macOS has no startResizing)', () {
      // window_manager 0.5.x implements startResizing on Windows only; on
      // macOS the call throws MissingPluginException. The widget must hide
      // its handles there and let the native NSWindow edge resize instead.
      expect(
        WindowManagerAdapter(host: DesktopHost.windows).supportsResize,
        isTrue,
      );
      expect(
        WindowManagerAdapter(host: DesktopHost.macos).supportsResize,
        isFalse,
      );
      expect(NoopDesktopWindowAdapter().supportsResize, isFalse);
    });

    test('only macOS drags the full app from its content', () {
      // macOS can't rely on a restored native title bar after the frameless
      // widget round-trip, so the full app supplies its own drag surface.
      // Windows keeps its normal title bar.
      expect(
        WindowManagerAdapter(host: DesktopHost.macos).dragsFromContent,
        isTrue,
      );
      expect(
        WindowManagerAdapter(host: DesktopHost.windows).dragsFromContent,
        isFalse,
      );
      expect(NoopDesktopWindowAdapter().dragsFromContent, isFalse);
    });

    test('macOS startResizing is a no-op instead of throwing', () async {
      // Guard against a stale hot-reloaded tree calling in on macOS.
      await WindowManagerAdapter(host: DesktopHost.macos)
          .startResizing(ResizeEdge.topLeft);
    });

    test('controller exposes resize capability from its adapter', () {
      final store = LocalStore.memory();
      final mac = DesktopWidgetController(
        store,
        adapter: _FakeAdapter()..resizeSupported = false,
      );
      expect(mac.supportsResize, isFalse);

      final win = DesktopWidgetController(
        store,
        adapter: _FakeAdapter()..resizeSupported = true,
      );
      expect(win.supportsResize, isTrue);
    });
  });

  group('pinning the widget', () {
    test(
      'pinning freezes the window at its current size and position',
      () async {
        final store = LocalStore.memory();
        final adapter = _FakeAdapter()..size = const Size(400, 300);
        final controller = DesktopWidgetController(
          store,
          adapter: adapter,
          enabled: true,
        )..isWidgetMode = true;

        await controller.setPinned(true);

        expect(controller.isPinned, isTrue);
        expect(await store.metaValue(DesktopWidgetController.pinnedKey), '1');
        expect(adapter.locked, isTrue);
        // min == max freezes the size on every platform.
        expect(adapter.lockedMin, const Size(400, 300));
        expect(adapter.lockedMax, const Size(400, 300));

        // Dragging and resizing are ignored while pinned.
        await controller.startDragging();
        await controller.startResizing(ResizeEdge.topLeft);
        expect(adapter.dragCount, 0);
        expect(adapter.resizeCount, 0);
        expect(controller.showResizeHandles, isFalse);
      },
    );

    test('unpinning restores the widget size bounds and dragging', () async {
      final store = LocalStore.memory();
      final adapter = _FakeAdapter()..size = const Size(400, 300);
      final controller = DesktopWidgetController(
        store,
        adapter: adapter,
        enabled: true,
      )..isWidgetMode = true;

      await controller.setPinned(true);
      await controller.setPinned(false);

      expect(controller.isPinned, isFalse);
      expect(await store.metaValue(DesktopWidgetController.pinnedKey), '0');
      expect(adapter.locked, isFalse);
      expect(adapter.lockedMin, DesktopWidgetController.minWidgetSize);
      expect(adapter.lockedMax, DesktopWidgetController.maxWidgetSize);

      await controller.startDragging();
      expect(adapter.dragCount, 1);
    });

    test('a pinned widget re-locks itself when the app starts', () async {
      final store = LocalStore.memory();
      await store.putMeta(DesktopWidgetController.modeKey, '1');
      await store.putMeta(DesktopWidgetController.pinnedKey, '1');
      final adapter = _FakeAdapter()..size = const Size(340, 268);
      final controller = DesktopWidgetController(
        store,
        adapter: adapter,
        enabled: true,
      );

      await controller.initialize();
      await controller.applyWindowStateAfterFirstFrame();

      expect(controller.isWidgetMode, isTrue);
      expect(controller.isPinned, isTrue);
      expect(adapter.locked, isTrue);
      expect(adapter.lockedMin, const Size(340, 268));
      expect(adapter.lockedMax, const Size(340, 268));
    });

    test('pinning is ignored outside widget mode', () async {
      final store = LocalStore.memory();
      final adapter = _FakeAdapter();
      final controller = DesktopWidgetController(
        store,
        adapter: adapter,
        enabled: true,
      );

      // Full app: nothing to freeze, and no native lock should be applied.
      await controller.setPinned(true);
      expect(adapter.locked, isNull);
    });

    test(
      'opening the full app from a pinned widget releases the window',
      () async {
        final store = LocalStore.memory();
        final adapter = _FakeAdapter()..size = const Size(340, 268);
        final controller = DesktopWidgetController(
          store,
          adapter: adapter,
          enabled: true,
        )..isWidgetMode = true;

        await controller.setPinned(true);
        expect(adapter.locked, isTrue);

        await controller.setWidgetMode(false);

        expect(controller.isWidgetMode, isFalse);
        // The pin stays attached to the card, but the shared window itself must
        // be free again: movable, resizable and back to full-app bounds.
        expect(controller.isPinned, isTrue);
        expect(adapter.locked, isFalse);
        expect(adapter.lockedMin, const Size(640, 480));
        expect(adapter.lockedMax, const Size(8192, 8192));

        // The macOS full app drags from its content surface, which goes through
        // the same guard: it must not be swallowed by the leftover pin.
        await controller.startDragging();
        expect(adapter.dragCount, 1);
      },
    );

    test('returning to a pinned widget freezes it again', () async {
      final store = LocalStore.memory();
      final adapter = _FakeAdapter()..size = const Size(340, 268);
      final controller = DesktopWidgetController(
        store,
        adapter: adapter,
        enabled: true,
      )..isWidgetMode = true;

      await controller.setPinned(true);
      await controller.setWidgetMode(false);
      expect(adapter.locked, isFalse);

      await controller.setWidgetMode(true);

      expect(controller.isWidgetMode, isTrue);
      expect(adapter.locked, isTrue);
      expect(adapter.lockedMin, const Size(340, 268));
      expect(adapter.lockedMax, const Size(340, 268));
    });

    test('frost follows the mode and the transparency slider', () async {
      final store = LocalStore.memory();
      final adapter = _FakeAdapter();
      final controller = DesktopWidgetController(
        store,
        adapter: adapter,
        enabled: true,
      );
      addTearDown(() async {
        controller.dispose();
        await store.dispose();
      });

      // Full app: glass off, so the window stays the opaque system window.
      await controller.syncGlass(dark: true);
      expect(adapter.glassEnabled, isFalse);
      expect(adapter.glassDark, isTrue);

      controller.isWidgetMode = true;
      await controller.setWidgetOpacity(0);
      expect(adapter.glassEnabled, isTrue);
      // 100% 透明必须是满强度磨砂：alphaValue 一低，原生模糊会整体失效，
      // 桌面原图（文件名、图标）就直接露出来了，比不透明更难看。
      expect(
        adapter.glassFrost,
        closeTo(DesktopWidgetController.maxFrost, 0.001),
      );

      await controller.setWidgetOpacity(1);
      expect(
        adapter.glassFrost,
        closeTo(DesktopWidgetController.minFrost, 0.001),
      );
    });
  });

  group('native glass', () {
    test(
      'a platform default of "off" keeps the card opaque until opted in',
      () async {
        final store = LocalStore.memory();
        await store.putMeta(DesktopWidgetController.modeKey, '1');
        final adapter = _FakeAdapter()
          ..glassSupported = true
          ..glassDefault = false; // 用户主动关掉了磨砂
        final controller = DesktopWidgetController(
          store,
          adapter: adapter,
          enabled: true,
        )..isWidgetMode = true;

        await controller.initialize();
        expect(controller.canOfferGlass, isTrue);
        expect(controller.supportsNativeGlass, isFalse);

        await controller.setNativeGlass(true);
        expect(controller.supportsNativeGlass, isTrue);
        expect(adapter.glassEnabled, isTrue);
        expect(await store.metaValue(DesktopWidgetController.glassKey), '1');

        await controller.setNativeGlass(false);
        expect(controller.supportsNativeGlass, isFalse);
        expect(adapter.glassEnabled, isFalse);
        expect(await store.metaValue(DesktopWidgetController.glassKey), '0');
      },
    );

    test('no native support hides the glass entry entirely', () async {
      final store = LocalStore.memory();
      final adapter = _FakeAdapter()
        ..glassSupported = false
        ..glassDefault = true;
      final controller = DesktopWidgetController(
        store,
        adapter: adapter,
        enabled: true,
      )..isWidgetMode = true;

      await controller.initialize();
      await controller.setNativeGlass(true);

      expect(controller.canOfferGlass, isFalse);
      expect(controller.supportsNativeGlass, isFalse);
      // Nothing was sent to the runner, so the window keeps its opaque frame.
      expect(adapter.glassEnabled, isNull);
    });

    test('windows tint follows the transparency slider', () async {
      final store = LocalStore.memory();
      final adapter = _FakeAdapter()..glassDefault = true;
      final controller = DesktopWidgetController(
        store,
        adapter: adapter,
        enabled: true,
      )..isWidgetMode = true;
      addTearDown(() async {
        controller.dispose();
        await store.dispose();
      });
      await controller.setNativeGlass(true);

      // 100% 透明：薄玻璃，壁纸的颜色和明暗都还看得见。深色烟熏只有这一
      // 层，所以下限不能太低，否则浅色壁纸上的白字会浮不住。
      await controller.setWidgetOpacity(0);
      expect(adapter.glassTint, closeTo(0.34, 0.001));

      // 实心卡片：浓烟，几乎不透。
      await controller.setWidgetOpacity(1);
      expect(adapter.glassTint, closeTo(0.76, 0.001));
    });

    test('a glass preference saved by the old runner resets once', () async {
      final store = LocalStore.memory();
      // 旧实现里磨砂是「点了没反应」的：用户关掉它只是为了回到能用。
      await store.putMeta(DesktopWidgetController.glassKey, '0');
      final adapter = _FakeAdapter()..glassDefault = true;
      final controller = DesktopWidgetController(
        store,
        adapter: adapter,
        enabled: true,
      )..isWidgetMode = true;
      addTearDown(() async {
        controller.dispose();
        await store.dispose();
      });

      await controller.initialize();
      // 版本戳缺失 → 忽略旧的 0，回到平台默认（开）。
      expect(controller.supportsNativeGlass, isTrue);
      expect(
        await store.metaValue(DesktopWidgetController.glassRevisionKey),
        DesktopWidgetController.glassRevision,
      );

      // 之后的主动选择必须能存住，不能被迁移逻辑反复覆盖。
      await controller.setNativeGlass(false);
      final reloaded = DesktopWidgetController(
        store,
        adapter: adapter,
        enabled: true,
      )..isWidgetMode = true;
      await reloaded.initialize();
      addTearDown(reloaded.dispose);
      expect(reloaded.supportsNativeGlass, isFalse);
    });

    test('a refused acrylic enable drops back to the opaque card', () async {
      final store = LocalStore.memory();
      await store.putMeta(DesktopWidgetController.modeKey, '1');
      final adapter = _FakeAdapter()
        ..glassDefault = true
        ..glassApplyFails = true;
      final controller = DesktopWidgetController(
        store,
        adapter: adapter,
        enabled: true,
      )..isWidgetMode = true;
      addTearDown(() async {
        controller.dispose();
        await store.dispose();
      });
      var notifications = 0;
      controller.addListener(() => notifications++);

      await controller.syncGlass();

      // The runner said no: the card must repaint as an opaque panel instead of
      // leaving white text over an unblurred (often black) window.
      expect(controller.canOfferGlass, isFalse);
      expect(controller.supportsNativeGlass, isFalse);
      expect(notifications, greaterThan(0));
    });
  });

  group('leaving the widget places the full app', () {
    // 1440x900 的屏幕，顶部 25pt 菜单栏，没有程序坞。工作区因此从 y=25 起。
    const workArea = Rect.fromLTWH(0, 25, 1440, 875);

    test('centers the app when it was never open in full mode', () async {
      final store = LocalStore.memory();
      final adapter = _FakeAdapter()
        ..size = const Size(340, 268)
        // 卡片贴着屏幕右下角：原地放大就会有一大半挂在屏幕外。
        ..position = const Offset(1080, 620)
        ..workArea = workArea;
      final controller = DesktopWidgetController(
        store,
        adapter: adapter,
        enabled: true,
      )..isWidgetMode = true;

      await controller.setWidgetMode(false);

      final style = adapter.styles.last;
      expect(style.widgetMode, isFalse);
      expect(style.size, DesktopWidgetController.defaultAppSize);
      // 默认 1100x760 在 1440x875 的工作区正中：x=(1440-1100)/2，
      // y=25+(875-760)/2。左上角不再是卡片的 (1080,620)。
      expect(style.position, const Offset(170, 82.5));
      // 卡片自己的位置仍然留给组件模式下次使用。
      expect(
        await store.metaValue(DesktopWidgetController.positionKey),
        '1080,620',
      );
    });

    test('returns to the spot the full app was left at', () async {
      final store = LocalStore.memory();
      final adapter = _FakeAdapter()
        ..size = const Size(900, 700)
        ..position = const Offset(120, 90)
        ..workArea = workArea;
      final controller = DesktopWidgetController(
        store,
        adapter: adapter,
        enabled: true,
      );

      await controller.setWidgetMode(true);
      expect(
        await store.metaValue(DesktopWidgetController.appPositionKey),
        '120,90',
      );
      expect(
        await store.metaValue(DesktopWidgetController.appSizeKey),
        '900,700',
      );

      // 用户把卡片拖到了另一头。
      adapter.position = const Offset(1090, 610);
      await controller.setWidgetMode(false);

      // 完全模式回到自己原来的位置，而不是跟着卡片跑。
      expect(adapter.styles.last.position, const Offset(120, 90));
      expect(adapter.styles.last.size, const Size(900, 700));
    });

    test('pulls a remembered spot back inside the work area', () async {
      final store = LocalStore.memory();
      await store.putMeta(DesktopWidgetController.appSizeKey, '900,700');
      // 记录来自以前那块更大的显示器，现在已经越界。
      await store.putMeta(DesktopWidgetController.appPositionKey, '1350,900');
      final adapter = _FakeAdapter()
        ..size = const Size(340, 268)
        ..workArea = workArea;
      final controller = DesktopWidgetController(
        store,
        adapter: adapter,
        enabled: true,
      )..isWidgetMode = true;

      await controller.setWidgetMode(false);

      // 右边缘 1440-900=540，下边缘 25+875-700=200。
      expect(adapter.styles.last.position, const Offset(540, 200));
    });

    test('fitInside handles a window larger than the work area', () {
      const tinyArea = Rect.fromLTWH(0, 25, 800, 600);
      final position = DesktopWidgetController.fitInside(
        const Size(1100, 760),
        tinyArea,
      );
      // 放不下时贴左上角，至少标题栏可见，用户可以自己放大/移动。
      expect(position, const Offset(0, 25));
    });

    test('fitInside keeps an already visible spot untouched', () {
      final position = DesktopWidgetController.fitInside(
        const Size(900, 700),
        workArea,
        preferred: const Offset(300, 100),
      );
      expect(position, const Offset(300, 100));
    });

    test('startup pulls an off-screen full-app spot back on screen', () async {
      final store = LocalStore.memory();
      await store.putMeta(DesktopWidgetController.appSizeKey, '900,700');
      // 上次停在一块已经拔掉的外接屏上。
      await store.putMeta(DesktopWidgetController.appPositionKey, '1500,40');
      final adapter = _FakeAdapter()..workArea = workArea;
      final controller = DesktopWidgetController(
        store,
        adapter: adapter,
        enabled: true,
      );

      await controller.initialize();
      await controller.applyWindowStateAfterFirstFrame();

      expect(adapter.styles.single.widgetMode, isFalse);
      expect(adapter.styles.single.position, const Offset(540, 40));
    });

    test('startup leaves an unknown full-app spot to the system', () async {
      final store = LocalStore.memory();
      final adapter = _FakeAdapter()..workArea = workArea;
      final controller = DesktopWidgetController(
        store,
        adapter: adapter,
        enabled: true,
      );

      await controller.initialize();
      await controller.applyWindowStateAfterFirstFrame();

      // 没有历史位置就别乱搬窗口，交给系统给的默认位置。
      expect(adapter.styles.single.position, isNull);
      expect(
        adapter.styles.single.size,
        DesktopWidgetController.defaultAppSize,
      );
    });
  });

  group('title bar restore when leaving the widget', () {
    test(
      'macOS restores through the runner, never the crashing plugin call',
      () async {
        final windowCalls = <String>[];
        final appearanceCalls = <String>[];
        final bridge =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        bridge.setMockMethodCallHandler(const MethodChannel('window_manager'), (
          call,
        ) async {
          windowCalls.add(call.method);
          return null;
        });
        bridge.setMockMethodCallHandler(
          const MethodChannel('caldav_free/window_appearance'),
          (call) async {
            appearanceCalls.add(call.method);
            return true;
          },
        );
        addTearDown(() {
          bridge.setMockMethodCallHandler(
            const MethodChannel('window_manager'),
            null,
          );
          bridge.setMockMethodCallHandler(
            const MethodChannel('caldav_free/window_appearance'),
            null,
          );
        });

        await WindowManagerAdapter(host: DesktopHost.macos).apply(
          const DesktopWindowStyle(widgetMode: false, size: Size(900, 700)),
        );

        // window_manager 0.5.2 的 macOS setTitleBarStyle() 会硬解包
        // (standardWindowButton(.closeButton)?.superview)!.superview!；组件模式
        // 藏起标题栏后这条链可能为 nil，Swift 直接 Fatal error 杀进程。
        expect(windowCalls, isNot(contains('setTitleBarStyle')));
        expect(appearanceCalls, contains('restoreTitleBar'));
      },
    );

    test('Windows keeps using its real title bar through the plugin', () async {
      final windowCalls = <String>[];
      final appearanceCalls = <String>[];
      final bridge =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      bridge.setMockMethodCallHandler(const MethodChannel('window_manager'), (
        call,
      ) async {
        windowCalls.add(call.method);
        return null;
      });
      bridge.setMockMethodCallHandler(
        const MethodChannel('caldav_free/window_appearance'),
        (call) async {
          appearanceCalls.add(call.method);
          return true;
        },
      );
      addTearDown(() {
        bridge.setMockMethodCallHandler(
          const MethodChannel('window_manager'),
          null,
        );
        bridge.setMockMethodCallHandler(
          const MethodChannel('caldav_free/window_appearance'),
          null,
        );
      });

      await WindowManagerAdapter(host: DesktopHost.windows).apply(
        const DesktopWindowStyle(widgetMode: false, size: Size(900, 700)),
      );

      expect(windowCalls, contains('setTitleBarStyle'));
      expect(appearanceCalls, isNot(contains('restoreTitleBar')));
    });
  });
}
