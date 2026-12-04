import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:provider/provider.dart';

import 'app_state.dart';
import 'design/app_theme.dart';
import 'features/desktop_widget/desktop_widget_page.dart';
import 'features/home/home_shell.dart';
import 'platform/desktop_widget_window.dart';

class CalDavApp extends StatefulWidget {
  const CalDavApp({super.key, this.onReady});

  /// Runs after the first frame, once the native window handle exists.
  /// window_manager APIs must not be called during app startup on Windows.
  final Future<void> Function()? onReady;

  @override
  State<CalDavApp> createState() => _CalDavAppState();
}

class _CalDavAppState extends State<CalDavApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.onReady != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        widget.onReady!();
      });
    }
  }

  @override
  void reassemble() {
    super.reassemble();
    // Hot reload rebuilds the tree but never reruns startup, so the native
    // window would keep its old shape/size. Re-apply it on every hot reload.
    widget.onReady?.call();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    // 用户可能刚从系统设置把通知权限打开，回来时重新读一次并补排期。
    final app = context.read<AppState>();
    app.refreshNotificationPermission();
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final desktopMode = watchDesktopWidgetController(context);
    final accent = parseAccent(app.accent);
    return MaterialApp(
      title: 'caldav-free',
      debugShowCheckedModeBanner: false,
      locale: const Locale('zh'),
      supportedLocales: const [Locale('zh'), Locale('en')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: buildAppTheme(Brightness.light, accent: accent),
      darkTheme: buildAppTheme(Brightness.dark, accent: accent),
      themeMode: ThemeMode.system,
      // 窗口始终不透明：MainFlutterWindow 的 appearance channel 会修正
      // window_manager 留下的 isOpaque=false，组件卡片只透出应用内背板；
      // 这里仍保留一层内容拖动面作为保险：window_manager 的 frameless 往返后
      // 系统标题栏不一定能可靠抓住拖拽。放在 MaterialApp.builder 里，
      // 也就是 Navigator 之上，这样设置页、同步诊断这类 push 出来的页面同样能
      // 拖窗口；列表滚动、按钮点击等子手势仍然优先。悬浮卡片自己处理拖动。
      builder: (context, child) {
        final surface = child ?? const SizedBox.shrink();
        final mode = desktopMode;
        if (mode == null || !mode.dragsFromContent || mode.isWidgetMode) {
          return surface;
        }
        return GestureDetector(
          key: const ValueKey('window-drag-surface'),
          behavior: HitTestBehavior.translucent,
          onPanStart: (_) => mode.startDragging(),
          child: surface,
        );
      },
      home:
          desktopMode != null && desktopMode.enabled && desktopMode.isWidgetMode
          ? const DesktopWidgetPage()
          : const HomeShell(),
    );
  }
}
