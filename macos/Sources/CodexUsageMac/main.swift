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

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let store = UsageStore()
    var statusItem: NSStatusItem!
    var panel: GlassPanel!
    var hosting: NSView!
    var timer: Timer?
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
            self?.resizePanel()
        }.store(in: &bag)

        store.refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.store.refresh() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.store.refresh()
        }
    }

    // MARK: Floating glass panel

    func buildPanel() {
        panel = GlassPanel(contentRect: NSRect(x: 0, y: 0, width: 260, height: 120),
                           styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        applyPinMode()
        panel.isMovableByWindowBackground = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false

        let glass = NSVisualEffectView()
        glass.material = .hudWindow
        glass.blendingMode = .behindWindow
        glass.state = .active
        glass.appearance = NSAppearance(named: .vibrantDark)
        glass.maskImage = Self.roundedMask(radius: 16)
        panel.contentView = glass

        let view = DragHostingView(rootView: PanelView(store: store))
        view.translatesAutoresizingMaskIntoConstraints = false
        glass.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: glass.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: glass.trailingAnchor),
            view.topAnchor.constraint(equalTo: glass.topAnchor),
            view.bottomAnchor.constraint(equalTo: glass.bottomAnchor),
        ])
        hosting = view

        let contextMenu = NSMenu()
        contextMenu.delegate = self
        glass.menu = contextMenu
        view.menu = contextMenu

        if !panel.setFrameUsingName("FloatingPanel"), let screen = NSScreen.main {
            let f = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: f.maxX - 300, y: f.maxY - 160))
        }
        panel.setFrameAutosaveName("FloatingPanel")
        if defaults.bool(forKey: "showPanel") { panel.orderFrontRegardless() }
    }

    /// Floating: above every window. Pinned: just above the desktop icons and
    /// below all app windows, so the panel reads like a desktop widget.
    func applyPinMode() {
        let pinned = defaults.bool(forKey: "pinDesktop")
        panel.isFloatingPanel = !pinned
        panel.level = pinned ? NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1) : .floating
        panel.collectionBehavior = pinned
            ? [.canJoinAllSpaces, .stationary, .ignoresCycle]
            : [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        if panel.isVisible { panel.orderFrontRegardless() }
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

    func resizePanel() {
        DispatchQueue.main.async { [self] in
            let size = hosting.fittingSize
            guard size.width > 0, size.height > 0 else { return }
            var frame = panel.frame
            let top = frame.maxY
            frame.size = size
            frame.origin.y = top - size.height   // keep the top edge where the user left it
            panel.setFrame(frame, display: true)
            panel.invalidateShadow()
        }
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
