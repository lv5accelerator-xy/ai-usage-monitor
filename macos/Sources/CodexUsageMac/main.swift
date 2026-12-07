import AppKit
import Combine
import ServiceManagement
import SwiftUI

final class UsageStore: ObservableObject {
    @Published var providers: [ProviderStatus] = []
    @Published var refreshing = false
    private let claude = ClaudeReader()
    private let queue = DispatchQueue(label: "usage.refresh")

    func refresh() {
        if refreshing { return }
        refreshing = true
        queue.async { [weak self] in
            guard let self else { return }
            let codex = CodexReader.read()
            let claude = self.claude.read()
            DispatchQueue.main.async {
                self.providers = [codex, claude]
                self.refreshing = false
            }
        }
    }
}

final class DragHostingView<Content: View>: NSHostingView<Content> {
    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class GlassPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The desktop widget grid, read from the system widgets' own windows
/// (owned by Notification Center): each window is one cell, the visible
/// widget sits `inset` points inside it.
struct WidgetGrid {
    var cell: CGFloat = 180
    var inset: CGFloat = 8
    var origin: CGPoint? = nil          // top-left of the first cell, in top-left screen coordinates
    var occupied: [CGRect] = []         // other widgets' windows, top-left screen coordinates
    var small: CGFloat { cell - inset * 2 }
    var medium: CGSize { CGSize(width: small * 2 + inset * 2, height: small) }

    static func detect() -> WidgetGrid {
        var grid = WidgetGrid()
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").first?.processIdentifier,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return grid }
        let rects = list.compactMap { w -> CGRect? in
            guard (w[kCGWindowOwnerPID as String] as? Int32) == pid,
                  let layer = w[kCGWindowLayer as String] as? Int, layer < 0,
                  let bounds = w[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds),
                  rect.width >= 100, rect.height >= 100, rect.width < 1200, rect.height < 1200 else { return nil }
            return rect
        }
        guard let cell = rects.map({ min($0.width, $0.height) }).min() else { return grid }
        grid.cell = cell
        grid.origin = CGPoint(x: rects.map(\.minX).min()!, y: rects.map(\.minY).min()!)
        grid.occupied = rects
        return grid
    }

    /// Top-left of the visible medium widget in the free slot nearest to `point`
    /// (top-left coordinates), staying inside `bounds`. Nil when there is no grid.
    func freeSlot(near point: CGPoint, in bounds: CGRect) -> CGPoint? {
        guard let origin else { return nil }
        let cols = Int(((bounds.maxX - origin.x) / cell).rounded(.down)), rows = Int(((bounds.maxY - origin.y) / cell).rounded(.down))
        let firstCol = Int(((bounds.minX - origin.x) / cell).rounded(.up)), firstRow = Int(((bounds.minY - origin.y) / cell).rounded(.up))
        var best: CGPoint?, bestDistance = CGFloat.infinity
        guard cols - 2 >= firstCol, rows - 1 >= firstRow else { return nil }
        for row in firstRow...(rows - 1) {
            for col in firstCol...(cols - 2) {
                let slot = CGRect(x: origin.x + CGFloat(col) * cell, y: origin.y + CGFloat(row) * cell, width: cell * 2, height: cell)
                if occupied.contains(where: { $0.insetBy(dx: 1, dy: 1).intersects(slot) }) { continue }
                let corner = CGPoint(x: slot.minX + inset, y: slot.minY + inset)
                let distance = hypot(corner.x - point.x, corner.y - point.y)
                if distance < bestDistance { best = corner; bestDistance = distance }
            }
        }
        return best
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    static let widgetLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 2)
    static let cornerRadius: CGFloat = 22

    let store = UsageStore()
    var statusItem: NSStatusItem!
    var panel: GlassPanel!
    var hosting: DragHostingView<PanelView>!
    var grid = WidgetGrid()
    var timer: Timer?
    var snapTimer: Timer?
    var snapping = false
    var bag = Set<AnyCancellable>()
    let defaults = UserDefaults.standard

    func applicationDidFinishLaunching(_ notification: Notification) {
        defaults.register(defaults: ["showPanel": true, "pinDesktop": false])
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "gauge.with.dots.needle.67percent", accessibilityDescription: "AI 用量")
        statusItem.button?.imagePosition = .imageLeading
        statusItem.button?.title = " …"
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        buildPanel()
        store.$providers.receive(on: DispatchQueue.main).sink { [weak self] providers in
            self?.updateStatusTitle(providers)
        }.store(in: &bag)

        store.refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.store.refresh() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.store.refresh()
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.applySize()
        }
    }

    // MARK: Glass panel (a medium desktop widget)

    func buildPanel() {
        grid = WidgetGrid.detect()
        let size = grid.medium
        panel = GlassPanel(contentRect: NSRect(origin: .zero, size: size),
                           styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isMovableByWindowBackground = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false          // system widgets have no window shadow
        panel.hidesOnDeactivate = false
        panel.delegate = self
        applyPinMode()

        let view = DragHostingView(rootView: PanelView(store: store, size: size))
        hosting = view
        let contextMenu = NSMenu()
        contextMenu.delegate = self
        view.menu = contextMenu
        panel.contentView = Self.glassBackground(around: view)
        panel.contentView?.menu = contextMenu

        if !panel.setFrameUsingName("WidgetPanel") {
            if let origin = grid.origin, let screen = NSScreen.screens.first {
                // First run: the row below the top-left widget.
                let top = origin.y + grid.inset + grid.cell
                panel.setFrameOrigin(NSPoint(x: origin.x + grid.inset, y: screen.frame.height - top - size.height))
            } else if let screen = NSScreen.main {
                let f = screen.visibleFrame
                panel.setFrameOrigin(NSPoint(x: f.minX + 16, y: f.maxY - size.height - 16))
            }
        }
        panel.setContentSize(size)
        panel.setFrameAutosaveName("WidgetPanel")
        if defaults.bool(forKey: "showPanel") { panel.orderFrontRegardless() }
        DispatchQueue.main.async { [weak self] in self?.snapToGrid() }   // never cover another widget
    }

    /// Liquid Glass with a dark tint matches the system desktop widgets (macOS 26+).
    /// Older systems fall back to the HUD vibrancy material.
    static func glassBackground(around content: NSView) -> NSView {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.tintColor = NSColor.black.withAlphaComponent(0.35)
            glass.cornerRadius = cornerRadius
            glass.appearance = NSAppearance(named: .darkAqua)
            glass.contentView = content
            return glass
        }
        #endif
        let effect = NSVisualEffectView()
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.appearance = NSAppearance(named: .vibrantDark)
        effect.maskImage = roundedMask(radius: cornerRadius)
        content.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            content.topAnchor.constraint(equalTo: effect.topAnchor),
            content.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])
        return effect
    }

    static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }

    /// Re-reads the widget grid (display or widget changes) and keeps the panel medium-sized.
    func applySize() {
        grid = WidgetGrid.detect()
        let size = grid.medium
        hosting.rootView = PanelView(store: store, size: size)
        var frame = panel.frame
        let top = frame.maxY
        frame.size = size
        frame.origin.y = top - size.height
        panel.setFrame(frame, display: true)
        snapToGrid()
    }

    /// Floating: above every window. Pinned: the same level as the system
    /// desktop widgets, below all app windows.
    func applyPinMode() {
        let pinned = defaults.bool(forKey: "pinDesktop")
        panel.isFloatingPanel = !pinned
        panel.level = pinned ? Self.widgetLevel : .floating
        panel.collectionBehavior = pinned
            ? [.canJoinAllSpaces, .stationary, .ignoresCycle]
            : [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        if panel.isVisible { panel.orderFrontRegardless() }
    }

    // MARK: Snap to the widget grid after a drag (pinned mode)

    func windowDidMove(_ notification: Notification) {
        guard !snapping, defaults.bool(forKey: "pinDesktop") else { return }
        snapTimer?.invalidate()
        snapTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] timer in
            guard NSEvent.pressedMouseButtons == 0 else { return }   // still dragging
            timer.invalidate()
            self?.snapToGrid()
        }
    }

    func snapToGrid() {
        guard defaults.bool(forKey: "pinDesktop"), let primary = NSScreen.screens.first else { return }
        grid = WidgetGrid.detect()
        let screenHeight = primary.frame.height
        let frame = panel.frame
        let top = screenHeight - frame.maxY                         // top-left coordinates, like the widget windows
        // Usable area of the panel's screen in top-left coordinates (below the menu bar).
        let visible = (panel.screen ?? primary).visibleFrame
        let bounds = CGRect(x: visible.minX, y: screenHeight - visible.maxY, width: visible.width, height: visible.height)
        guard let target = grid.freeSlot(near: CGPoint(x: frame.minX, y: top), in: bounds),
              abs(target.x - frame.minX) > 0.5 || abs(target.y - top) > 0.5 else { return }
        snapping = true
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.18
            panel.animator().setFrameOrigin(NSPoint(x: target.x, y: screenHeight - target.y - frame.height))
        }, completionHandler: { [weak self] in self?.snapping = false })
    }

    // MARK: Menu bar

    func updateStatusTitle(_ providers: [ProviderStatus]) {
        let parts = providers.compactMap { p -> String? in
            guard let low = p.lowest else { return nil }
            return "\(Int(low.rounded()))%"
        }
        statusItem.button?.title = parts.isEmpty ? " —" : " " + parts.joined(separator: " · ")
        statusItem.button?.toolTip = providers.map { p in
            p.windows.isEmpty ? "\(p.name)：\(p.error ?? "无数据")"
                : "\(p.name)：" + p.windows.map { "\($0.label) \(Int($0.remaining.rounded()))%" }.joined(separator: "，")
        }.joined(separator: "\n")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for p in store.providers {
            let header = NSMenuItem(title: p.plan.map { "\(p.name) · \($0)" } ?? p.name, action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            if p.windows.isEmpty {
                menu.addItem(info("   \(p.error ?? "无数据")"))
            }
            for w in p.windows {
                let reset = w.resetsAt == nil ? "" : "   \(resetText(w.resetsAt))重置"
                menu.addItem(info("   \(w.label)  剩余 \(Int(w.remaining.rounded()))%\(reset)"))
            }
            menu.addItem(.separator())
        }
        let toggle = NSMenuItem(title: "显示悬浮窗", action: #selector(togglePanel), keyEquivalent: "")
        toggle.state = panel.isVisible ? .on : .off
        toggle.target = self
        menu.addItem(toggle)
        let pin = NSMenuItem(title: "钉在桌面（在所有窗口下面）", action: #selector(togglePin), keyEquivalent: "")
        pin.state = defaults.bool(forKey: "pinDesktop") ? .on : .off
        pin.target = self
        menu.addItem(pin)
        let refresh = NSMenuItem(title: store.refreshing ? "正在刷新…" : "立即刷新", action: #selector(refreshNow), keyEquivalent: "r")
        refresh.target = self
        menu.addItem(refresh)
        let login = NSMenuItem(title: "开机自动启动", action: #selector(toggleLogin), keyEquivalent: "")
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        login.target = self
        menu.addItem(login)
        menu.addItem(.separator())
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        menu.addItem(info("AI 用量 v\(version)"))
        let quit = NSMenuItem(title: "退出", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    func info(_ text: String) -> NSMenuItem {
        let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    @objc func togglePanel() {
        if panel.isVisible { panel.orderOut(nil) } else { panel.orderFrontRegardless() }
        defaults.set(panel.isVisible, forKey: "showPanel")
    }

    @objc func togglePin() {
        defaults.set(!defaults.bool(forKey: "pinDesktop"), forKey: "pinDesktop")
        applyPinMode()
        if !panel.isVisible { panel.orderFrontRegardless(); defaults.set(true, forKey: "showPanel") }
        snapToGrid()
    }

    @objc func refreshNow() { store.refresh() }

    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            let alert = NSAlert()
            alert.messageText = "无法设置开机启动"
            alert.informativeText = "请把应用拖到“应用程序”文件夹后再试。\n\(error.localizedDescription)"
            alert.runModal()
        }
    }
}

// Self-check: prints what the app would show, then exits.
if CommandLine.arguments.contains("--dump") {
    for p in [CodexReader.read(), ClaudeReader().read()] {
        let windows = p.windows.map { "\($0.label)=\(Int($0.remaining.rounded()))% \(resetText($0.resetsAt))" }.joined(separator: ", ")
        print("\(p.name) [\(p.plan ?? "-")] \(windows) \(p.error ?? "")")
    }
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
