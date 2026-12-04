import Cocoa
import FlutterMacOS

/// 纯装饰层，绝不接收鼠标事件。它一旦被 AppKit 排到 FlutterView 前面，
/// 整张卡片（含钉住按钮）就全部点不动——这里从根上掐掉这种可能。
final class PassthroughVisualEffectView: NSVisualEffectView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override var acceptsFirstResponder: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }
}

class MainFlutterWindow: NSWindow {
  /// 必须持有引用，否则 channel 释放后 Dart 侧调用会一直无响应。
  private var badgeChannel: FlutterMethodChannel?
  private var appearanceChannel: FlutterMethodChannel?

  /// 垫在 Flutter 视图下面的磨砂玻璃。窗口不透明时整层隐藏，只有组件模式
  /// 才显示——完整版窗口保持系统外观。
  private var glassView: PassthroughVisualEffectView?

  /// 和 Dart 侧卡片的 ClipRRect 保持一致，避免玻璃层露出直角色块。
  private let glassCornerRadius: CGFloat = 14

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    flutterViewController.view.wantsLayer = true
    flutterViewController.view.layer?.backgroundColor =
      NSColor.windowBackgroundColor.cgColor

    RegisterGeneratedPlugins(registry: flutterViewController)

    // NSVisualEffectView 的模糊是「取窗口背后」的，必须和 FlutterView 平级
    // 且排在其下：Flutter 把所有内容画进自己的 backing layer，子视图只会
    // 盖在内容上面，所以这里插到 contentView 的父视图（theme frame）里。
    let glass = PassthroughVisualEffectView()
    glass.blendingMode = .behindWindow
    glass.state = .active
    glass.material = .underWindowBackground
    glass.isHidden = true
    glass.maskImage = Self.roundedMask(radius: glassCornerRadius)
    glassView = glass

    // window_manager 0.5.2 的 setAsFrameless() 会把 isOpaque 置为 true、
    // setTitleBarStyle(normal) 又留成 false，两种模式都必须由 runner 显式
    // 声明，否则完整版标题栏发白或残留透明。
    let appearance = FlutterMethodChannel(
      name: "caldav_free/window_appearance",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    appearance.setMethodCallHandler { [weak self] call, result in
      guard call.method == "setGlass" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let self = self else {
        result(nil)
        return
      }
      let arguments = call.arguments as? [String: Any] ?? [:]
      self.applyGlass(
        enabled: arguments["enabled"] as? Bool ?? false,
        frost: arguments["frost"] as? Double ?? 1.0,
        dark: arguments["dark"] as? Bool ?? false
      )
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

  /// 组件模式：窗口真正半透明 + 磨砂，桌面只透成一团模糊光斑；完整版：
  /// 恢复不透明系统窗口，标题栏和内容都不受组件透明度影响。
  private func applyGlass(enabled: Bool, frost: Double, dark: Bool) {
    let flutterView = contentViewController?.view
    let flutterLayer = flutterView?.layer

    guard enabled, let glass = glassView, let flutterView = flutterView else {
      restoreOpaqueWindow(flutterLayer)
      return
    }

    installGlass(glass, over: flutterView)
    // 玻璃层没插进层级（或没能压在 FlutterView 下面）就绝不能放开
    // isOpaque：前者会直接露出壁纸原图，后者会让卡片点不动。
    guard isGlassBehindFlutter(glass, flutterView: flutterView) else {
      restoreOpaqueWindow(flutterLayer)
      return
    }

    glass.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    // `.underWindowBackground` 基本就是窗口底色，暗色下压在深色壁纸上等于
    // 一块纯黑面板，看起来和不透明没区别。HUD / 侧栏材质本身是半透明灰，
    // 比背景更亮，才读得出「玻璃」。
    glass.material = dark ? .hudWindow : .sidebar
    // frost 就是磨砂浓度：越低越通透，越高越看不清壁纸细节。
    glass.alphaValue = CGFloat(min(max(frost, 0.05), 1.0))
    glass.isHidden = false

    isOpaque = false
    ignoresMouseEvents = false
    backgroundColor = .clear
    flutterLayer?.backgroundColor = NSColor.clear.cgColor
  }

  private func restoreOpaqueWindow(_ flutterLayer: CALayer?) {
    glassView?.isHidden = true
    isOpaque = true
    ignoresMouseEvents = false
    backgroundColor = NSColor.windowBackgroundColor
    flutterLayer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
  }

  /// 插到 FlutterView 的兄弟位置并压在它下面。父视图（theme frame）在
  /// awakeFromNib 时可能还没装好，所以这里每次都确认一次层级。
  private func installGlass(
    _ glass: PassthroughVisualEffectView,
    over flutterView: NSView
  ) {
    guard let frameView = flutterView.superview else { return }
    glass.frame = frameView.bounds
    glass.autoresizingMask = [.width, .height]
    if glass.superview !== frameView {
      frameView.addSubview(glass, positioned: .below, relativeTo: flutterView)
    } else if !isGlassBehindFlutter(glass, flutterView: flutterView) {
      // 尺寸变化或 AppKit 重排把它顶到前面时，重新压回下面。
      glass.removeFromSuperview()
      frameView.addSubview(glass, positioned: .below, relativeTo: flutterView)
    }
  }

  private func isGlassBehindFlutter(
    _ glass: PassthroughVisualEffectView,
    flutterView: NSView
  ) -> Bool {
    guard let frameView = flutterView.superview, glass.superview === frameView
    else { return false }
    guard let glassIndex = frameView.subviews.firstIndex(of: glass),
      let flutterIndex = frameView.subviews.firstIndex(of: flutterView)
    else { return false }
    return glassIndex < flutterIndex
  }

  /// 九宫格拉伸的圆角蒙版：四角保持固定半径，中间区域随窗口尺寸拉伸。
  private static func roundedMask(radius: CGFloat) -> NSImage {
    let edge = radius * 2 + 2
    let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) {
      rect in
      NSColor.black.setFill()
      NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
      return true
    }
    image.capInsets = NSEdgeInsets(
      top: radius, left: radius, bottom: radius, right: radius
    )
    image.resizingMode = .stretch
    return image
  }
}
