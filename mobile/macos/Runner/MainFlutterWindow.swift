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

  /// 菜单栏常驻入口（今日待办）。窗口关掉、退到后台时它是唯一的入口，
  /// 必须由窗口强引用，否则状态项和 channel 会一起被释放。
  private var menuBar: MenuBarController?

  /// 和 Dart 侧卡片的 ClipRRect 保持一致，避免玻璃层露出直角色块。
  private let glassCornerRadius: CGFloat = 14

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)
    flutterController = flutterViewController

    // 系统标题栏会拿 CFBundleName（「历记」）当窗口标题画在红绿灯旁边，
    // 而我们自己的界面顶部已经有标题了。清空标题文本并只隐藏文字，
    // 标题栏高度和红绿灯都不受影响。
    title = ""
    titleVisibility = .hidden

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
      guard let self = self else {
        result(nil)
        return
      }
      switch call.method {
      case "setGlass":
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
      case "restoreTitleBar":
        DispatchQueue.main.async {
          self.restoreTitleBarChrome()
        }
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    appearanceChannel = appearance

    // 菜单栏常驻入口：Dart 推今日待办，点条目回传 openTask。
    menuBar = MenuBarController(
      messenger: flutterViewController.engine.binaryMessenger
    )

    super.awakeFromNib()
  }

  // MARK: - 关闭即后台

  /// 红按钮和 Cmd+W 不再真的关窗，只把窗口收起来（orderOut）。
  ///
  /// 走「隐藏」而不是「关闭」：FlutterView 和引擎都留在原窗口里，下次从
  /// Dock 回来时不用重建渲染表面，组件模式的钉住/尺寸状态也都还在。
  /// 真正退出仍然走 Cmd+Q 或菜单「退出」。
  override func performClose(_ sender: Any?) {
    orderOut(nil)
  }

  // MARK: - 标题栏恢复

  /// 组件 → 完整版时把标题栏还原。
  ///
  /// 不用 window_manager 的 setTitleBarStyle()：它内部是
  /// `(standardWindowButton(.closeButton)?.superview)!.superview!` 硬解包。
  /// 组件模式藏起标题栏视图之后，这条链一旦为 nil（实测在 macOS 26 +
  /// 玻璃层 + 输入焦点变化之后就会发生），Swift 直接 Fatal error 杀进程，
  /// Dart 侧拦不住——现象就是「由组件模式切到完整版，app 意外退出」。
  /// 这里用可选链做同样的事，并把 styleMask 里缺的位补回去，绝不崩。
  private func restoreTitleBarChrome() {
    // 先补齐窗口样式位：.closable / .miniaturizable 缺失时
    // standardWindowButton() 会返回 nil，红绿灯也就不会出现。
    styleMask.insert(.titled)
    styleMask.insert(.closable)
    styleMask.insert(.miniaturizable)
    styleMask.insert(.resizable)
    styleMask.remove(.fullSizeContentView)
    // 不显示标题文字：CFBundleName（「历记」）会被 AppKit 画在红绿灯
    // 左侧，和卡片/侧栏自己的标题重复。只藏文字，标题栏高度、红绿灯
    // 位置与整窗行为都不变。
    title = ""
    titleVisibility = .hidden
    titlebarAppearsTransparent = false
    hasShadow = true

    // 万一标题栏容器已经被摘掉，开关一次 .titled 让 AppKit 重建整套窗口框。
    if standardWindowButton(.closeButton) == nil {
      styleMask.remove(.titled)
      styleMask.insert(.titled)
    }

    let titleBarView = standardWindowButton(.closeButton)?.superview?.superview
    titleBarView?.isHidden = false
    for button in [
      NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton,
    ] {
      standardWindowButton(button)?.isHidden = false
    }

    Self.log(
      "restoreTitleBar mask=\(styleMask.rawValue) "
        + "close=\(standardWindowButton(.closeButton) != nil) "
        + "title=\"\(title)\" titleVisibility=\(titleVisibility.rawValue) "
        + "titleBar=\(titleBarView == nil ? "nil" : "found")"
    )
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
  /// 菜单栏（MenuBarPanel.swift）也复用这份日志，方便排查 channel 有没有通。
  static func log(_ message: String) {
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
