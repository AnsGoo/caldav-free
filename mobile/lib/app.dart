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
      home:
          desktopMode != null && desktopMode.enabled && desktopMode.isWidgetMode
          ? const DesktopWidgetPage()
          : const HomeShell(),
    );
  }
}
