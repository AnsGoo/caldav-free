import Cocoa
import FlutterMacOS

/// 纯装饰层，绝不接收鼠标事件。它一旦挡在 FlutterView 前面，整张卡片
/// （含钉住按钮）就全部点不动——这里从根上掐掉这种可能。
final class PassthroughVisualEffectView: NSVisualEffectView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override var acceptsFirstResponder: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }
}

class MainFlutterWindow: NSWindow {
  /// 必须持有引用，否则 channel 释放后 Dart 侧调用会一直无响应。
  private var badgeChannel: FlutterMethodChannel?
  private var appearanceChannel: FlutterMethodChannel?

  /// 组件模式的磨砂玻璃。它是窗口的 contentView（FlutterView 的父视图），
  /// 不是 FlutterView 的兄弟节点——层级关系由父子结构保证，不依赖
  /// AppKit 对 subview 顺序的排序，也不会再出现「玻璃被排到前面」。
  private var glassView: PassthroughVisualEffectView?

  /// FlutterView 的背景色和窗口背景色是两套，且引擎每帧都会用它重刷自己的
  /// 图层（只改 view.layer.backgroundColor 会被覆盖）。所以透明与否必须
  /// 走这个属性，否则窗口透明了、玻璃也挂上了，面板依然是一块纯黑。
  private weak var flutterController: FlutterViewController?

  /// 和 Dart 侧卡片的 ClipRRect 保持一致，避免玻璃层露出直角色块。
  private let glassCornerRadius: CGFloat = 14

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)
    flutterController = flutterViewController

    flutterViewController.view.wantsLayer = true
    flutterViewController.view.layer?.backgroundColor =
      NSColor.windowBackgroundColor.cgColor

    RegisterGeneratedPlugins(registry: flutterViewController)

    // 应用角标：Dart 侧只有通知体里的 badgeNumber，清不掉旧角标，
    // 所以直接改 Dock 图标上的标签。
    let badge = FlutterMethodChannel(
      name: "caldav_free/badge",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    badge.setMethodCallHandler { call, result in
      guard call.method == "setBadge" else {
        result(FlutterMethodNotImplemented)
        return
      }
      let arguments = call.arguments as? [String: Any]
      let count = arguments?["count"] as? Int ?? 0
      NSApp.dockTile.badgeLabel = count > 0 ? String(count) : nil
      result(nil)
    }
    badgeChannel = badge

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
      let enabled = arguments["enabled"] as? Bool ?? false
      let frost = arguments["frost"] as? Double ?? 1.0
      let dark = arguments["dark"] as? Bool ?? false
      // 绝不能在这个 handler 里同步改视图层级：它可能在 Flutter 正在合成
      // 一帧的时候被调用，重排 FlutterView 会把引擎和主线程一起锁死
      // （现象是卡在第一帧、窗口永远不出现内容）。推到下一个 runloop 再动。
      DispatchQueue.main.async {
        self.applyGlass(enabled: enabled, frost: frost, dark: dark)
      }
      result(nil)
    }
    appearanceChannel = appearance

    super.awakeFromNib()
  }

  // MARK: - 玻璃容器

  /// 在 FlutterView 的父视图（theme frame）里插一层磨砂玻璃，排在 FlutterView
  /// 之下。
  ///
  /// 为什么不把 contentView 换成玻璃容器：那需要把 FlutterView 从一个父视图
  /// 挪进另一个，一旦发生在 Flutter 正在合成帧的时候（组件页 build 时就会
  /// 调过来），引擎和主线程会一起锁死——窗口停在第一帧、一片纯色、后续
  /// 原生调用全部不返回。插兄弟节点完全不碰 FlutterView，没有这个风险。
  private func ensureGlassBacking() -> PassthroughVisualEffectView? {
    guard let flutterView = contentViewController?.view,
      let frameView = flutterView.superview
    else { return nil }

    if let glass = glassView, glass.superview === frameView {
      // AppKit 在样式变化时可能重排子视图；一旦玻璃被顶到 FlutterView
      // 上面，它就会盖住内容（哪怕不接收点击也看不见内容）。压回下面。
      if let glassIndex = frameView.subviews.firstIndex(of: glass),
        let flutterIndex = frameView.subviews.firstIndex(of: flutterView),
        glassIndex < flutterIndex
      {
        return glass
      }
      glass.removeFromSuperview()
    }
    // FlutterView 就在窗口的 contentView 上时，它的父视图是 theme frame；
    // 没有父视图说明窗口还没装好，等下一次调用。
    return installGlass(in: frameView, below: flutterView)
  }

  private func installGlass(in frameView: NSView, below flutterView: NSView)
    -> PassthroughVisualEffectView
  {
    let glass = PassthroughVisualEffectView(frame: frameView.bounds)
    glass.blendingMode = .behindWindow
    glass.state = .active
    glass.material = .underWindowBackground
    glass.isHidden = true
    glass.autoresizingMask = [.width, .height]
    glass.maskImage = Self.roundedMask(radius: glassCornerRadius)
    frameView.addSubview(glass, positioned: .below, relativeTo: flutterView)
    glassView = glass
    Self.log(
      "install glass=\(glass.bounds) frame=\(frameView.bounds) "
        + "index=\(frameView.subviews.firstIndex(of: glass) ?? -1) "
        + "flutterIndex=\(frameView.subviews.firstIndex(of: flutterView) ?? -1)"
    )
    return glass
  }

  /// 组件模式：窗口真正半透明 + 磨砂，桌面只透成一团模糊光斑；完整版：
  /// 恢复不透明系统窗口，标题栏和内容都不受组件透明度影响。
  private func applyGlass(enabled: Bool, frost: Double, dark: Bool) {
    let flutterLayer = contentViewController?.view.layer

    guard enabled, let glass = ensureGlassBacking() else {
      restoreOpaqueWindow(flutterLayer)
      return
    }

    // 深色烟熏玻璃：.hudWindow + darkAqua 是半透明深色，壁纸颜色会明显透
    // 出来、细节仍被模糊掉，观感最接近系统深色小组件。浅色材质在深色壁纸上
    // 只会变成一块乳白板（实测橙色壁纸透过来只剩 218,212,201）。
    glass.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    glass.material = dark ? .hudWindow : .underWindowBackground
    // frost 就是磨砂浓度：越低越通透，越高越看不清壁纸细节。
    glass.alphaValue = CGFloat(min(max(frost, 0.05), 1.0))
    glass.isHidden = false

    isOpaque = false
    ignoresMouseEvents = false
    backgroundColor = .clear
    // 关键一步：FlutterView 实例化时背景被设成黑色，且引擎每帧都用
    // FlutterViewController.backgroundColor 重刷自己的图层。之前只设了
    // view.layer.backgroundColor，所以「窗口透明了、玻璃也挂上了，面板却
    // 还是纯黑」——黑的不是玻璃，是 Flutter 自己。
    flutterController?.backgroundColor = .clear
    flutterLayer?.backgroundColor = NSColor.clear.cgColor

    Self.log(
      "apply dark=\(dark) frost=\(glass.alphaValue) hidden=\(glass.isHidden) "
        + "appearance=\(glass.effectiveAppearance.name.rawValue) "
        + "material=\(glass.material.rawValue) "
        + "glassFrame=\(glass.bounds) windowOpaque=\(isOpaque) "
        + "flutterBg=\(flutterController?.backgroundColor.map { "\($0)" } ?? "nil")"
    )
  }

  private func restoreOpaqueWindow(_ flutterLayer: CALayer?) {
    glassView?.isHidden = true
    isOpaque = true
    ignoresMouseEvents = false
    backgroundColor = NSColor.windowBackgroundColor
    // 完整版窗口必须不透明，否则桌面会从 Flutter 的透明区域透出来。
    flutterController?.backgroundColor = NSColor.windowBackgroundColor
    flutterLayer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    Self.log("apply opaque")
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

  /// 同时写 NSLog 和容器里的日志文件：沙盒里读不到 unified log，文件可以。
  private static func log(_ message: String) {
    NSLog("CALDAV_GLASS %@", message)
    let path = NSHomeDirectory() + "/caldav_glass.log"
    let line = "\(Date()) \(message)\n"
    guard let data = line.data(using: .utf8) else { return }
    if let handle = FileHandle(forWritingAtPath: path) {
      handle.seekToEndOfFile()
      handle.write(data)
      handle.closeFile()
    } else {
      try? data.write(to: URL(fileURLWithPath: path))
    }
  }
}
