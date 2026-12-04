import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  /// 必须持有引用，否则 channel 释放后 Dart 侧调用会一直无响应。
  private var badgeChannel: FlutterMethodChannel?
  private var appearanceChannel: FlutterMethodChannel?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    // 桌面壁纸绝不能透过组件窗口。Flutter 视图自带的 backing layer 可能
    // 带有自己的画刷，NSWindow 的背景色也要明确设成不透明系统色；卡片
    // 半透明时透出来的只能是 Dart 侧画的那层不透明背板。
    flutterViewController.view.wantsLayer = true
    flutterViewController.view.layer?.backgroundColor =
      NSColor.windowBackgroundColor.cgColor

    RegisterGeneratedPlugins(registry: flutterViewController)

    // window_manager 0.5.2 在 setTitleBarStyle(normal) 之后会把 isOpaque
    // 置为 false（完整版标题栏发白、残留透明窗口）。两种模式都要求窗口
    // 不透明，所以由 Dart 侧在每次切换窗口形状后重新声明一次。
    // 注意：这里刻意不提供「变透明」的能力——组件卡片只能透出应用自己
    // 画的背板，不能 composite 桌面。
    let appearance = FlutterMethodChannel(
      name: "caldav_free/window_appearance",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    appearance.setMethodCallHandler { [weak self] call, result in
      guard call.method == "ensureOpaque" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let window = self else {
        result(nil)
        return
      }
      window.isOpaque = true
      window.backgroundColor = NSColor.windowBackgroundColor
      result(nil)
    }
    appearanceChannel = appearance

    // 应用角标：Dart 侧只有通知体里的 badgeNumber，清不掉旧角标，
    // 所以直接改 Dock 图标上的标签。
    let channel = FlutterMethodChannel(
      name: "caldav_free/badge",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    channel.setMethodCallHandler { call, result in
      guard call.method == "setBadge" else {
        result(FlutterMethodNotImplemented)
        return
      }
      let arguments = call.arguments as? [String: Any]
      let count = arguments?["count"] as? Int ?? 0
      NSApp.dockTile.badgeLabel = count > 0 ? String(count) : nil
      result(nil)
    }
    badgeChannel = channel

    super.awakeFromNib()
  }
}
