#if os(macOS)
import AppKit
import SwiftUI
import AIStageCore

final class ClearHostingView<Content: View>: NSHostingView<Content> {
    override var isOpaque: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class BorderlessStripWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

final class StripWindowController: NSObject, NSWindowDelegate {
    let window: NSWindow
    var onClose: (() -> Void)?
    var onDeminiaturize: (() -> Void)?
    var onUserMove: ((CGRect) -> Void)?
    private var settingFrame = false

    init(stage: StageController) {
        window = BorderlessStripWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 640),
            styleMask: [.borderless, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        super.init()
        window.title = "AI Stage"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.level = stage.config.stripAlwaysOnTop ? .floating : .normal
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .managed]
        window.isMovable = true
        window.isMovableByWindowBackground = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.animationBehavior = .none
        window.standardWindowButton(.closeButton)?.isHidden = true
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.delegate = self

        let host = ClearHostingView(rootView: StripRootView(stage: stage))
        host.safeAreaRegions = []
        host.wantsLayer = true
        host.layer?.cornerRadius = 18
        host.layer?.masksToBounds = true
        window.contentView = host
    }

    func setFloating(_ floating: Bool) {
        window.level = floating ? .floating : .normal
    }

    func setFrame(_ rect: CGRect) {
        guard rect.width > 1, rect.height > 1, !window.isMiniaturized else { return }
        settingFrame = true
        window.setFrame(rect, display: true)
        settingFrame = false
    }

    func show() {
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.orderFrontRegardless()
    }

    func orderOut() {
        window.orderOut(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        onClose?()
        return false
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        onDeminiaturize?()
    }

    func windowDidMove(_ notification: Notification) {
        guard !settingFrame else { return }
        onUserMove?(window.frame)
    }
}

final class OverviewWindowController: NSObject, NSWindowDelegate {
    let window: NSWindow
    var onClose: (() -> Void)?

    init(stage: StageController) {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1040, height: 740),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        super.init()
        window.title = "AI Stage 总览"
        window.subtitle = "本地多模型聚合工作台"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.isMovableByWindowBackground = false
        window.isReleasedWhenClosed = false
        window.level = stage.config.stripAlwaysOnTop ? .floating : .normal
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.minSize = NSSize(width: 780, height: 540)
        window.delegate = self
        window.contentView = NSHostingView(rootView: OverviewView(stage: stage))
    }

    func setFloating(_ floating: Bool) {
        window.level = floating ? .floating : .normal
    }

    func show(frame: CGRect) {
        if frame.width > 200, frame.height > 200 {
            window.setFrame(frame, display: false)
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func setFrame(_ rect: CGRect) {
        guard rect.width > 200, rect.height > 200 else { return }
        window.setFrame(rect, display: true)
    }

    func orderOut() {
        window.orderOut(nil)
    }

    func windowWillClose(_ notification: Notification) {
        onClose?()
    }
}

final class SettingsWindowController: NSObject {
    let window: NSWindow

    init(stage: StageController) {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 740),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        super.init()
        window.title = "AI Stage 设置"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 540, height: 600)
        window.contentView = NSHostingView(rootView: SettingsView(stage: stage))
    }

    func show() {
        if !window.isVisible {
            window.center()
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }
}

final class StatusItemController: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private weak var stage: StageController?

    init(stage: StageController) {
        self.stage = stage
        super.init()
        let image = NSImage(systemSymbolName: "sparkles.rectangle.stack.fill", accessibilityDescription: "AI Stage")
            ?? NSImage(systemSymbolName: "rectangle.3.group", accessibilityDescription: "AI Stage")
        image?.isTemplate = true
        item.button?.image = image
        item.button?.imagePosition = .imageLeading
        item.button?.toolTip = "AI Stage · 本地 AI 聚合工作台"
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
    }

    func setAttention(review: Int, working: Int, finished: Int) {
        guard let button = item.button else { return }
        if review == 0 && working == 0 && finished == 0 {
            item.length = NSStatusItem.squareLength
            button.title = ""
            button.toolTip = "AI Stage · 全部空闲"
            return
        }
        item.length = NSStatusItem.variableLength
        var segments: [String] = []
        if review > 0 { segments.append("审\(review)") }
        if working > 0 { segments.append("跑\(working)") }
        if finished > 0 { segments.append("完\(finished)") }
        button.title = " " + segments.joined(separator: " ")
        button.toolTip = "AI Stage · 等待审核 \(review)，运行中 \(working)，任务结束 \(finished)"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if let stage {
            let summary = FleetMetrics.summarize(Array(stage.snapshots.values))
            let badge = menu.addItem(
                withTitle: "运行 \(summary.working) · 待审 \(summary.awaitingReview) · 完成 \(summary.justFinished) · 内存 \(StageFormat.memory(summary.totalMemoryMB))",
                action: #selector(showOverview),
                keyEquivalent: "0"
            )
            badge.keyEquivalentModifierMask = [.option]
            badge.target = self
            menu.addItem(.separator())

            if !stage.config.apps.isEmpty {
                for app in stage.config.apps.prefix(9) {
                    let snap = stage.snapshot(for: app)
                    let title = snap.tracksWorkStatus
                        ? "\(app.displayName)  —  \(snap.workState.localizedTitle)"
                        : app.displayName
                    let item = menu.addItem(
                        withTitle: title,
                        action: #selector(selectAppFromMenu(_:)),
                        keyEquivalent: "\(app.order + 1)"
                    )
                    item.keyEquivalentModifierMask = [.option]
                    item.target = self
                    item.representedObject = app.id.uuidString
                    item.state = stage.selectedAppID == app.id ? .on : .off
                }
                menu.addItem(.separator())
            }
        }

        let toggleTitle = stage?.stripVisible == true ? "隐藏控制条" : "显示控制条"
        let stripToggle = menu.addItem(withTitle: toggleTitle, action: #selector(toggleStrip), keyEquivalent: "")
        stripToggle.target = self

        let pinItem = menu.addItem(withTitle: "控制条和总览始终置顶", action: #selector(togglePinStrip), keyEquivalent: "")
        pinItem.target = self
        pinItem.state = stage?.config.stripAlwaysOnTop == true ? .on : .off

        let overview = menu.addItem(withTitle: "打开总览工作台", action: #selector(showOverview), keyEquivalent: "")
        overview.target = self

        let tasks = menu.addItem(withTitle: "任务调度…", action: #selector(showTasks), keyEquivalent: "")
        tasks.target = self

        let discover = menu.addItem(withTitle: "扫描已安装的 AI 应用", action: #selector(scanApps), keyEquivalent: "")
        discover.target = self

        let alignMenu = NSMenu()
        for preset in WorkspacePreset.allCases {
            let item = alignMenu.addItem(withTitle: preset.menuTitle, action: #selector(applyPreset(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = preset.rawValue
        }
        alignMenu.addItem(.separator())
        let realign = alignMenu.addItem(withTitle: "重新对齐当前窗口", action: #selector(realignWindows), keyEquivalent: "")
        realign.target = self
        let align = NSMenuItem(title: "窗口布局与对齐", action: nil, keyEquivalent: "")
        align.submenu = alignMenu
        menu.addItem(align)

        let settings = menu.addItem(withTitle: "偏好设置…", action: #selector(showSettings), keyEquivalent: ",")
        settings.target = self

        let trustTitle = stage?.accessibilityTrusted == true ? "辅助功能：已授权 ✓" : "辅助功能：点击检查授权…"
        let trust = menu.addItem(withTitle: trustTitle, action: #selector(checkTrust), keyEquivalent: "")
        trust.target = self

        menu.addItem(.separator())
        let quit = menu.addItem(withTitle: "退出 AI Stage", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
    }

    @objc private func selectAppFromMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let id = UUID(uuidString: raw) else { return }
        stage?.selectApp(id: id)
    }
    @objc private func toggleStrip() { stage?.toggleStrip() }
    @objc private func togglePinStrip() {
        guard let stage else { return }
        stage.setStripAlwaysOnTop(!stage.config.stripAlwaysOnTop)
    }
    @objc private func scanApps() { stage?.discoverInstalledApps() }
    @objc private func showOverview() { stage?.openOverview() }
    @objc private func showTasks() { stage?.openTasks() }
    @objc private func showSettings() { stage?.openSettings() }
    @objc private func applyPreset(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let preset = WorkspacePreset(rawValue: raw) else { return }
        stage?.applyWorkspacePreset(preset)
    }
    @objc private func realignWindows() { stage?.alignAllRunningWindows() }
    @objc private func checkTrust() { stage?.recheckAccessibility() }
    @objc private func quit() { NSApp.terminate(nil) }
}
#endif
