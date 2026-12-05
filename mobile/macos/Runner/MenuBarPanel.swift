import Cocoa
import FlutterMacOS

/// One row of the menu bar panel. Only what AppKit has to draw: the task data
/// itself stays in Dart, which pushes this snapshot over the channel.
struct MenuBarTask {
  let id: String
  let title: String
  let time: String
}

/// macOS 菜单栏上的「今日待办」入口。
///
/// 关掉窗口后应用继续在后台跑，菜单栏图标就是它唯一的常驻入口：图标后面
/// 跟今日未完成条数，鼠标悬浮展开面板，点一条待办会让 Dart 切回完整窗口并
/// 定位到那条任务。数据由 Dart 推上来（`caldav_free/menubar` 的 `update`），
/// 原生只负责显示和点击回传，避免在 Swift 里重读一遍 SQLite。
final class MenuBarController: NSObject, NSPopoverDelegate {
  private let statusItem: NSStatusItem
  private let popover = NSPopover()
  private let panel = TodayPanelViewController()
  private let channel: FlutterMethodChannel

  private var tasks: [MenuBarTask] = []
  private var total = 0

  /// 悬浮展开/收回都带一点延迟：路过菜单栏不该弹面板，从图标移向面板
  /// 的途中也不该把它关掉。
  private var hoverWork: DispatchWorkItem?
  private var closeWork: DispatchWorkItem?
  private var localMonitor: Any?
  private var globalMonitor: Any?

  init(messenger: FlutterBinaryMessenger) {
    statusItem = NSStatusBar.system.statusItem(
      withLength: NSStatusItem.variableLength
    )
    channel = FlutterMethodChannel(
      name: "caldav_free/menubar",
      binaryMessenger: messenger
    )
    super.init()
    configureStatusItem()
    configurePopover()
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "update" else {
        result(FlutterMethodNotImplemented)
        return
      }
      self?.apply(call.arguments)
      result(nil)
    }
  }

  deinit {
    hoverWork?.cancel()
    closeWork?.cancel()
    if let monitor = localMonitor { NSEvent.removeMonitor(monitor) }
    if let monitor = globalMonitor { NSEvent.removeMonitor(monitor) }
    NSStatusBar.system.removeStatusItem(statusItem)
  }

  // MARK: - 设置

  private func configureStatusItem() {
    guard let button = statusItem.button else { return }
    button.image = statusImage()
    button.imagePosition = .imageLeading
    button.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    button.target = self
    button.action = #selector(statusItemClicked(_:))
    button.sendAction(on: [.leftMouseUp])
    button.toolTip = "历记 · 今日待办"
    // 用一层不接收点击的透明视图做悬浮探测：NSStatusBarButton 是系统造的，
    // 没法子类化去重写 mouseEntered，而 tracking area 交给视图自己最稳。
    let hover = HoverTrackingView(frame: button.bounds)
    hover.autoresizingMask = [.width, .height]
    hover.onHover = { [weak self] inside in
      guard let self = self else { return }
      if inside {
        self.cancelClose()
        let work = DispatchWorkItem {
          [weak self] in self?.showPopover(activate: false)
        }
        self.hoverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
      } else {
        self.hoverWork?.cancel()
        self.scheduleClose()
      }
    }
    button.addSubview(hover)
  }

  /// 菜单栏图标：把 AppIcon 里那个方形「⊏」符号抽出来，按矢量重画成 template
  /// 图像——透明背景、不带颜色，系统会按菜单栏深浅自动上黑/白。
  ///
  /// 几何量自 `app_icon_256.png`（白色符号的包围盒归一化到 0…1）：顶/左/底三条边，
  /// 右侧上下各一小段，中间一个小方块，右腰留出开口。App 图标里的蓝底不要。
  private func statusImage() -> NSImage {
    let side: CGFloat = 18
    let image = NSImage(
      size: NSSize(width: side, height: side),
      flipped: true
    ) { rect in
      // 18pt 画布留 1pt 呼吸，符号画在中间 16pt 里。
      let box = rect.insetBy(dx: 1, dy: 1)
      func part(
        _ x: CGFloat,
        _ y: CGFloat,
        _ width: CGFloat,
        _ height: CGFloat
      ) -> NSRect {
        NSRect(
          x: box.minX + x * box.width,
          y: box.minY + y * box.height,
          width: width * box.width,
          height: height * box.height
        )
      }
      let path = NSBezierPath()
      path.appendRect(part(0, 0, 1, 0.20))           // 上边
      path.appendRect(part(0, 0, 0.20, 1))           // 左边
      path.appendRect(part(0, 0.80, 1, 0.20))        // 下边
      path.appendRect(part(0.80, 0, 0.20, 0.25))     // 右上短竖
      path.appendRect(part(0.80, 0.75, 0.20, 0.25))  // 右下短竖
      path.appendRect(part(0.40, 0.40, 0.20, 0.20))  // 中心方块
      NSColor.black.setFill()
      path.fill()
      return true
    }
    image.isTemplate = true
    MainFlutterWindow.log("menubar icon template side=\(side)")
    return image
  }

  private func configurePopover() {
    popover.contentViewController = panel
    // .applicationDefined 而不是 .transient：瞬态 popover 会在点图标那一下
    // 先自己关掉，按钮的 action 随后又把面板弹回来（点了像没反应）。关合
    // 全部由下面的监听器决定，点图标就是干脆地开关。
    popover.behavior = .applicationDefined
    popover.animates = false
    popover.delegate = self
    panel.onSelect = { [weak self] task in
      guard let self = self else { return }
      self.dismiss()
      self.channel.invokeMethod("openTask", arguments: task.id)
    }
    panel.onOpenApp = { [weak self] in
      self?.dismiss()
      self?.revealMainWindow()
    }
    panel.onHoverChange = { [weak self] inside in
      if inside {
        self?.cancelClose()
      } else {
        self?.scheduleClose()
      }
    }
    installDismissMonitors()
  }

  /// 点面板和图标以外的地方收起面板（含点别的 app、桌面）。
  private func installDismissMonitors() {
    localMonitor = NSEvent.addLocalMonitorForEvents(matching: [
      .leftMouseDown, .rightMouseDown,
    ]) { [weak self] event in
      guard let self = self, self.popover.isShown else { return event }
      if self.isInsidePopover(event) || self.isStatusButtonEvent(event) {
        return event
      }
      self.dismiss()
      return event
    }
    globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [
      .leftMouseDown, .rightMouseDown,
    ]) { [weak self] _ in
      DispatchQueue.main.async { self?.dismiss() }
    }
  }

  private func isInsidePopover(_ event: NSEvent) -> Bool {
    guard let contentWindow = popover.contentViewController?.view.window else {
      return false
    }
    return event.window === contentWindow
  }

  /// 事件窗口有时不是状态栏窗口本身，所以再用屏幕坐标兜一层。
  private func isStatusButtonEvent(_ event: NSEvent) -> Bool {
    guard let button = statusItem.button, let window = button.window else {
      return false
    }
    if event.window === window { return true }
    let point: NSPoint
    if let eventWindow = event.window {
      point = eventWindow.convertPoint(toScreen: event.locationInWindow)
    } else {
      point = NSEvent.mouseLocation
    }
    return window.convertToScreen(button.convert(button.bounds, to: nil))
      .contains(point)
  }

  // MARK: - 数据

  private func apply(_ arguments: Any?) {
    guard let map = arguments as? [String: Any] else { return }
    total = map["count"] as? Int ?? 0
    let rows = map["items"] as? [[String: Any]] ?? []
    tasks = rows.compactMap { item in
      guard let id = item["id"] as? String,
        let title = item["title"] as? String
      else { return nil }
      return MenuBarTask(
        id: id,
        title: title,
        time: item["time"] as? String ?? ""
      )
    }
    guard let button = statusItem.button else { return }
    button.title = total > 0 ? " \(total)" : ""
    MainFlutterWindow.log("menubar update count=\(total) rows=\(tasks.count)")
    if popover.isShown {
      panel.reload(tasks: tasks, total: total)
      popover.contentSize = panel.preferredSize
    }
  }

  // MARK: - 展开与收起

  @objc private func statusItemClicked(_ sender: Any?) {
    MainFlutterWindow.log("menubar click shown=\(popover.isShown) total=\(total)")
    if popover.isShown {
      dismiss()
      return
    }
    showPopover(activate: true)
  }

  private func showPopover(activate: Bool) {
    guard let button = statusItem.button, !popover.isShown else { return }
    panel.reload(tasks: tasks, total: total)
    popover.contentSize = panel.preferredSize
    if activate { NSApp.activate(ignoringOtherApps: true) }
    popover.show(
      relativeTo: button.bounds,
      of: button,
      preferredEdge: .minY
    )
    MainFlutterWindow.log(
      "menubar show activate=\(activate) size=\(panel.preferredSize)"
    )
  }

  private func dismiss() {
    hoverWork?.cancel()
    closeWork?.cancel()
    popover.performClose(nil)
  }

  private func scheduleClose(after delay: TimeInterval = 0.4) {
    closeWork?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let self = self else { return }
      self.popover.performClose(nil)
    }
    closeWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
  }

  private func cancelClose() {
    closeWork?.cancel()
    closeWork = nil
  }

  func popoverDidClose(_ notification: Notification) {
    cancelClose()
    hoverWork?.cancel()
  }

  // MARK: - 打开主窗口

  /// 「打开历记」只是把已经存在的窗口叫回来，不重建任何东西。
  private func revealMainWindow() {
    NSApp.activate(ignoringOtherApps: true)
    let window =
      NSApp.windows.first(where: { $0 is MainFlutterWindow })
      ?? NSApp.windows.first(where: { $0.canBecomeMain })
    window?.makeKeyAndOrderFront(nil)
  }
}

// MARK: - 面板

/// 悬浮在菜单栏图标下方的今日待办面板。
///
/// 用 NSPopover（而不是 NSMenu）：菜单一旦弹出就进入追踪循环，鼠标离开图标
/// 也无法自然收回；popover 可以按鼠标位置自己开合，而且能画图标和两列文字。
final class TodayPanelViewController: NSViewController {
  var onSelect: ((MenuBarTask) -> Void)?
  var onOpenApp: (() -> Void)?
  var onHoverChange: ((Bool) -> Void)?

  private let width: CGFloat = 316
  private let inset: CGFloat = 16
  private let rowHeight: CGFloat = 34
  /// 行/hover 底色比正文多探出去一点，点起来更宽松，也留出圆角呼吸。
  private let rowBleed: CGFloat = 8
  private var tasks: [MenuBarTask] = []
  private var total = 0

  private(set) var preferredSize = NSSize(width: 316, height: 200)

  private let background = PanelBackgroundView()

  override func loadView() {
    background.frame = NSRect(x: 0, y: 0, width: width, height: 200)
    background.owner = self
    view = background
  }

  func reload(tasks: [MenuBarTask], total: Int) {
    self.tasks = tasks
    self.total = total
    render()
  }

  /// 从上往下排：标题 → 数量徽章 → 分隔线 → 待办行 → 分隔线 → 底部入口。
  private func render() {
    _ = view  // 确保 loadView() 已经跑过
    for subview in background.subviews {
      subview.removeFromSuperview()
    }

    let title = NSTextField(labelWithString: "今天")
    title.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
    title.textColor = .labelColor
    title.frame = NSRect(x: inset, y: 15, width: 120, height: 20)
    background.addSubview(title)

    let date = NSTextField(labelWithString: Self.dateLabel())
    date.font = NSFont.systemFont(ofSize: 11.5)
    date.textColor = .secondaryLabelColor
    date.alignment = .right
    date.lineBreakMode = .byClipping
    date.frame = NSRect(x: width - inset - 170, y: 19, width: 170, height: 16)
    background.addSubview(date)

    let badge = PillBadgeView(
      text: total == 0 ? "全部完成" : "\(total) 项待办",
      tint: total == 0 ? .secondaryLabelColor : .controlAccentColor
    )
    let badgeSize = badge.intrinsicContentSize
    badge.frame = NSRect(
      x: inset,
      y: 43,
      width: badgeSize.width,
      height: badgeSize.height
    )
    background.addSubview(badge)

    var y = addSeparator(at: 43 + badgeSize.height + 13)
    y += 8

    if tasks.isEmpty {
      y = addEmptyState(at: y)
    } else {
      for (index, task) in tasks.enumerated() {
        let row = TaskRowView(task: task, index: index)
        row.onTap = { [weak self] tapped in
          guard let self = self, tapped >= 0, tapped < self.tasks.count else {
            return
          }
          self.onSelect?(self.tasks[tapped])
        }
        row.frame = NSRect(
          x: inset - rowBleed,
          y: y,
          width: width - (inset - rowBleed) * 2,
          height: rowHeight
        )
        background.addSubview(row)
        y += rowHeight
      }
      if total > tasks.count {
        let more = NSTextField(
          labelWithString: "还有 \(total - tasks.count) 项未列出"
        )
        more.font = NSFont.systemFont(ofSize: 11)
        more.textColor = .tertiaryLabelColor
        more.frame = NSRect(
          x: inset + 6,
          y: y + 3,
          width: width - inset * 2 - 6,
          height: 16
        )
        background.addSubview(more)
        y += 16 + 8
      }
    }

    y += 4
    y = addSeparator(at: y)
    y += 6

    let footer = FooterLinkView(title: "打开历记")
    footer.onTap = { [weak self] in self?.onOpenApp?() }
    footer.frame = NSRect(
      x: inset - rowBleed,
      y: y,
      width: width - (inset - rowBleed) * 2,
      height: 30
    )
    background.addSubview(footer)
    y += 30 + 9

    preferredSize = NSSize(width: width, height: y)
    background.frame = NSRect(x: 0, y: 0, width: width, height: y)
  }

  /// 一条 1pt 的系统分隔线；NSBox 会自己跟着浅色/深色外观走，比手填 CGColor 稳。
  private func addSeparator(at y: CGFloat) -> CGFloat {
    let line = NSBox(
      frame: NSRect(x: inset, y: y, width: width - inset * 2, height: 1)
    )
    line.boxType = .separator
    background.addSubview(line)
    return y + 1
  }

  /// 空状态：留一块安静的空白，而不是一行灰字贴在标题下面。
  private func addEmptyState(at y: CGFloat) -> CGFloat {
    if let symbol = NSImage(
      systemSymbolName: "checkmark.circle",
      accessibilityDescription: nil
    ) {
      let config = NSImage.SymbolConfiguration(pointSize: 22, weight: .regular)
      let image = symbol.withSymbolConfiguration(config) ?? symbol
      image.isTemplate = true
      let icon = NSImageView(image: image)
      icon.contentTintColor = .tertiaryLabelColor
      icon.frame = NSRect(x: (width - 26) / 2, y: y + 14, width: 26, height: 26)
      background.addSubview(icon)
    }

    let label = NSTextField(labelWithString: "今天没有待办")
    label.font = NSFont.systemFont(ofSize: 13, weight: .medium)
    label.textColor = .secondaryLabelColor
    label.alignment = .center
    label.frame = NSRect(x: inset, y: y + 46, width: width - inset * 2, height: 18)
    background.addSubview(label)

    let hint = NSTextField(labelWithString: "享受一下空闲时间")
    hint.font = NSFont.systemFont(ofSize: 11)
    hint.textColor = .tertiaryLabelColor
    hint.alignment = .center
    hint.frame = NSRect(x: inset, y: y + 66, width: width - inset * 2, height: 15)
    background.addSubview(hint)

    return y + 88
  }

  private static func dateLabel() -> String {
    let comps = Calendar(identifier: .gregorian).dateComponents(
      [.month, .day, .weekday],
      from: Date()
    )
    guard let month = comps.month, let day = comps.day,
      let weekday = comps.weekday
    else { return "" }
    let names = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
    return "\(month)月\(day)日 \(names[(weekday - 1) % 7])"
  }

  fileprivate func hover(_ inside: Bool) {
    onHoverChange?(inside)
  }
}

/// 不接收点击的悬浮探测层。盖在状态栏按钮上，只把 mouseEntered/Exited 转成
/// 闭包——NSStatusBarButton 由系统创建，没法子类化去重写这两个方法。hitTest
/// 返回 nil，点击照常落到下面的按钮上。
final class HoverTrackingView: NSView {
  var onHover: ((Bool) -> Void)?

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    for area in trackingAreas {
      removeTrackingArea(area)
    }
    addTrackingArea(
      NSTrackingArea(
        rect: .zero,
        options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
        owner: self,
        userInfo: nil
      )
    )
  }

  override func mouseEntered(with event: NSEvent) { onHover?(true) }
  override func mouseExited(with event: NSEvent) { onHover?(false) }
}

/// 透明背景、坐标翻转（从左上角往下排），并负责把鼠标进出转给控制器。
final class PanelBackgroundView: NSView {
  weak var owner: TodayPanelViewController?

  override var isFlipped: Bool { true }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    for area in trackingAreas {
      removeTrackingArea(area)
    }
    addTrackingArea(
      NSTrackingArea(
        rect: .zero,
        options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
        owner: self,
        userInfo: nil
      )
    )
  }

  override func mouseEntered(with event: NSEvent) {
    owner?.hover(true)
  }

  override func mouseExited(with event: NSEvent) {
    owner?.hover(false)
  }
}

/// 标题下面那颗「3 项待办」的胶囊标签。
final class PillBadgeView: NSView {
  private let text: String
  private let tint: NSColor
  private let font = NSFont.systemFont(ofSize: 11, weight: .medium)

  init(text: String, tint: NSColor) {
    self.text = text
    self.tint = tint
    super.init(frame: .zero)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override var isFlipped: Bool { true }

  private var attributes: [NSAttributedString.Key: Any] {
    [.font: font, .foregroundColor: tint]
  }

  override var intrinsicContentSize: NSSize {
    let measured = (text as NSString).size(withAttributes: attributes)
    return NSSize(width: ceil(measured.width) + 18, height: 20)
  }

  override func draw(_ dirtyRect: NSRect) {
    let pill = NSBezierPath(
      roundedRect: bounds,
      xRadius: bounds.height / 2,
      yRadius: bounds.height / 2
    )
    tint.withAlphaComponent(0.14).setFill()
    pill.fill()

    let measured = (text as NSString).size(withAttributes: attributes)
    (text as NSString).draw(
      at: NSPoint(
        x: (bounds.width - measured.width) / 2,
        y: (bounds.height - measured.height) / 2
      ),
      withAttributes: attributes
    )
  }
}

/// 一条待办：空心圆 + 时间列 + 标题，hover 时整行淡底并浮出箭头。
///
/// 自绘而不是 NSButton + attributedTitle：时间列要右对齐、标题要截断、hover
/// 要高亮圆角，用按钮的 attributedTitle 拼不出这种对齐。
final class TaskRowView: NSView {
  private let task: MenuBarTask
  private let index: Int
  var onTap: ((Int) -> Void)?

  private var hovering = false {
    didSet { needsDisplay = true }
  }

  init(task: MenuBarTask, index: Int) {
    self.task = task
    self.index = index
    super.init(frame: .zero)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override var isFlipped: Bool { true }

  /// 应用在后台时第一下点击也要能直接选中，不用先点一下「激活」。
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    for area in trackingAreas { removeTrackingArea(area) }
    addTrackingArea(
      NSTrackingArea(
        rect: .zero,
        options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
        owner: self,
        userInfo: nil
      )
    )
  }

  override func mouseEntered(with event: NSEvent) { hovering = true }
  override func mouseExited(with event: NSEvent) { hovering = false }

  override func mouseUp(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    guard bounds.contains(point) else { return }
    onTap?(index)
  }

  override func draw(_ dirtyRect: NSRect) {
    let height = bounds.height

    if hovering {
      NSColor.labelColor.withAlphaComponent(0.07).setFill()
      NSBezierPath(
        roundedRect: NSRect(
          x: 0,
          y: 1,
          width: bounds.width,
          height: height - 2
        ),
        xRadius: 8,
        yRadius: 8
      ).fill()
    }

    // 未完成的小空心圆，比实心圆点更像「待办清单」。
    let circle = NSBezierPath(
      ovalIn: NSRect(x: 14, y: (height - 13) / 2, width: 13, height: 13)
    )
    NSColor.secondaryLabelColor
      .withAlphaComponent(hovering ? 0.8 : 0.5)
      .setStroke()
    circle.lineWidth = 1.3
    circle.stroke()

    // 时间列右对齐 + 等宽数字，标题起点才不会每行抖动。
    var timeAttrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
      .foregroundColor: NSColor.secondaryLabelColor,
    ]
    let timePara = NSMutableParagraphStyle()
    timePara.alignment = .right
    timeAttrs[.paragraphStyle] = timePara
    let time = task.time.isEmpty ? "全天" : task.time
    (time as NSString).draw(
      in: NSRect(x: 38, y: (height - 15) / 2, width: 46, height: 15),
      withAttributes: timeAttrs
    )

    var titleAttrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: 13),
      .foregroundColor: NSColor.labelColor,
    ]
    let titlePara = NSMutableParagraphStyle()
    titlePara.lineBreakMode = .byTruncatingTail
    titleAttrs[.paragraphStyle] = titlePara
    let title = task.title.isEmpty ? "（无标题）" : task.title
    (title as NSString).draw(
      in: NSRect(
        x: 92,
        y: (height - 17) / 2,
        width: max(0, bounds.width - 92 - 24),
        height: 17
      ),
      withAttributes: titleAttrs
    )

    if hovering {
      let arrowAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 15, weight: .regular),
        .foregroundColor: NSColor.tertiaryLabelColor,
      ]
      ("›" as NSString).draw(
        at: NSPoint(x: bounds.width - 18, y: (height - 17) / 2),
        withAttributes: arrowAttrs
      )
    }
  }
}

/// 面板底部的「打开历记」，整行可点、hover 有底色。
final class FooterLinkView: NSView {
  private let title: String
  var onTap: (() -> Void)?

  private var hovering = false {
    didSet { needsDisplay = true }
  }

  init(title: String) {
    self.title = title
    super.init(frame: .zero)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override var isFlipped: Bool { true }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    for area in trackingAreas { removeTrackingArea(area) }
    addTrackingArea(
      NSTrackingArea(
        rect: .zero,
        options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
        owner: self,
        userInfo: nil
      )
    )
  }

  override func mouseEntered(with event: NSEvent) { hovering = true }
  override func mouseExited(with event: NSEvent) { hovering = false }

  override func mouseUp(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    guard bounds.contains(point) else { return }
    onTap?()
  }

  override func draw(_ dirtyRect: NSRect) {
    if hovering {
      NSColor.labelColor.withAlphaComponent(0.07).setFill()
      NSBezierPath(
        roundedRect: NSRect(
          x: 0,
          y: 1,
          width: bounds.width,
          height: bounds.height - 2
        ),
        xRadius: 7,
        yRadius: 7
      ).fill()
    }

    let textAttrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: 12, weight: .medium),
      .foregroundColor: NSColor.controlAccentColor,
    ]
    (title as NSString).draw(
      at: NSPoint(x: 14, y: (bounds.height - 15) / 2),
      withAttributes: textAttrs
    )

    let arrowAttrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: 13, weight: .regular),
      .foregroundColor: NSColor.controlAccentColor,
    ]
    ("→" as NSString).draw(
      at: NSPoint(x: bounds.width - 22, y: (bounds.height - 15) / 2),
      withAttributes: arrowAttrs
    )
  }
}
