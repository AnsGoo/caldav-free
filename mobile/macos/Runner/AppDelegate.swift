import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  /// 关掉窗口不等于退出：这是常驻的日历/待办应用，点红按钮只把窗口收起来，
  /// 同步、提醒和桌面小组件（悬浮窗）继续在后台跑。真正退出走 Cmd+Q 或
  /// 菜单「退出」。
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return false
  }

  /// 窗口藏起来之后，点 Dock 图标要能把它拿回来。没有可见窗口时 macOS 会
  /// 调这里，而不是普通的「激活应用」。
  override func applicationShouldHandleReopen(
    _ sender: NSApplication, hasVisibleWindows flag: Bool
  ) -> Bool {
    if !flag { AppDelegate.showMainWindow() }
    return true
  }

  /// 应用从后台被激活（Dock、Spotlight、通知）但仍然没有可见窗口时，
  /// 把主窗口带回来。收起来的窗口对象还活着（releasedWhenClosed="NO"），
  /// 所以这里只需要重新排到前面，不需要重建。
  override func applicationDidBecomeActive(_ notification: Notification) {
    super.applicationDidBecomeActive(notification)
    if !NSApp.windows.contains(where: { $0.isVisible }) {
      AppDelegate.showMainWindow()
    }
  }

  private static func showMainWindow() {
    let window =
      NSApp.windows.first(where: { $0 is MainFlutterWindow })
      ?? NSApp.windows.first(where: { $0.canBecomeMain })
    window?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
