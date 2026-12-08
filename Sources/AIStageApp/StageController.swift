#if os(macOS)
import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers
import AIStageCore

enum OverviewFilter: String, CaseIterable, Identifiable {
    case all
    case attention
    case running
    case installed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部"
        case .attention: return "待处理"
        case .running: return "运行中"
        case .installed: return "已启动"
        }
    }

    var systemImage: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .attention: return "bell.badge"
        case .running: return "bolt.fill"
        case .installed: return "power.circle"
        }
    }
}

final class StageController: ObservableObject {
    @Published private(set) var config: StageConfig
    @Published private(set) var snapshots: [UUID: AppRuntimeSnapshot] = [:]
    @Published private(set) var icons: [UUID: NSImage] = [:]
    @Published private(set) var selectedAppID: UUID?
    @Published private(set) var secondaryAppID: UUID?
    @Published private(set) var previousSelectedAppID: UUID?
    @Published private(set) var accessibilityTrusted = false
    @Published private(set) var loadStatus: LoadStatus = .loaded
    @Published private(set) var hasCompletedFirstPoll = false
    @Published private(set) var statusMessage: String?
    @Published private(set) var overviewPresented = false
    @Published private(set) var stripVisible = true
    @Published private(set) var hoveredAppID: UUID?
    @Published private(set) var hoveredCardID: UUID?
    @Published var overviewSearchQuery = ""
    @Published var overviewFilter: OverviewFilter = .all
    @Published var promptDraft = ""

    private let windowBridge = WindowBridge()
    private let probe = ProcessProbe()
    private let sessions = SessionProbe()
    private let hotkeys = HotkeyCenter()
    private let iconRepo = IconRepository()
    private let notifier = NotificationService()
    private let configURL: URL

    private var stripWindow: StripWindowController?
    private var overviewWindow: OverviewWindowController?
    private var settingsWindow: SettingsWindowController?
    private var tasksWindow: TasksWindowController?
    let guiJobs = GuiJobServer()
    private var orchestratorCoreStorage: OrchestratorSupervisor?

    /// Created on the main thread the first time the app launches or opens 任务调度.
    var orchestratorCore: OrchestratorSupervisor {
        if let orchestratorCoreStorage {
            return orchestratorCoreStorage
        }
        let created = MainActor.assumeIsolated { OrchestratorSupervisor() }
        orchestratorCoreStorage = created
        return created
    }
    private var statusItem: StatusItemController?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var pollTimer: Timer?
    private var trustTimer: Timer?
    private var refreshWork: DispatchWorkItem?
    private var saveWork: DispatchWorkItem?
    private var statusClear: DispatchWorkItem?
    private var snapRetries: [DispatchWorkItem] = []

    private var lastUserActionAt = Date.distantPast
    private let appStartedAt = Date()
    private var pollPending = false
    private var pollInFlight = false
    private var pollCount = 0
    private var lastMenuSummary: (Int, Int, Int)?
    private var statusFileCache: [String: (FileFingerprint, Data)] = [:]
    private var lastObservations: [UUID: ProcessObservation] = [:]
    private var trackers: [UUID: ActivityTrackerState] = [:]
    private var hiddenBundleIDs: Set<String> = []
    private var parkedIDs: Set<UUID> = []
    private var guiPinnedBundles: Set<String> = []
    private var dragOrigin: Rect?
    private var suppressFollowUntil = Date.distantPast
    private var awaitingInitialSnapAppID: UUID?
    private var awaitingInitialSnapUntil = Date.distantPast

    init(configURL: URL = ConfigStore.fileURL(home: FileManager.default.homeDirectoryForCurrentUser)) {
        self.configURL = configURL
        config = .factory()
    }

    var isSplitActive: Bool {
        selectedAppID != nil && secondaryAppID != nil && selectedAppID != secondaryAppID
    }

    var filteredApps: [ManagedApp] {
        let query = overviewSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return config.apps.filter { app in
            if !query.isEmpty {
                let matchesName = app.displayName.lowercased().contains(query)
                let matchesBundle = app.bundleIdentifier.lowercased().contains(query)
                let matchesTitle = (snapshots[app.id]?.windowTitle?.lowercased().contains(query) == true)
                guard matchesName || matchesBundle || matchesTitle else { return false }
            }
            let snap = snapshot(for: app)
            switch overviewFilter {
            case .all:
                return true
            case .attention:
                guard snap.tracksWorkStatus else { return false }
                return snap.workState == .awaitingReview || snap.workState == .finished || snap.unread
            case .running:
                guard snap.tracksWorkStatus else { return false }
                return snap.workState == .running || snap.workState == .launching
            case .installed:
                return snap.lifecycle != .notRunning
            }
        }
    }

    func start() {
        let loaded = ConfigStore.load(from: configURL)
        config = loaded.config
        loadStatus = loaded.status
        let savedWorkspace = loaded.config.workspace
        if loaded.status == .missing {
            config.workspace = windowBridge.fittedWorkspace(
                layout: config.layout,
                expanded: config.sidebarExpanded
            )
        }
        clampWorkspace(moveWindow: false)
        if loaded.status != .loaded || !config.workspace.approximatelyEquals(savedWorkspace, tolerance: 0.5) {
            _ = try? ConfigStore.save(config, to: configURL)
        }
        reloadIcons()

        notifier.configureIfAvailable()
        notifier.onSelectApp = { [weak self] appID in
            self?.selectApp(id: appID)
        }

        windowBridge.onFrameChanged = { [weak self] in
            self?.syncFromActiveWindow()
        }
        windowBridge.onWindowCreated = { [weak self] pid in
            self?.handleWatchedWindowCreated(pid: pid)
        }

        buildInterface()
        guiJobs.stage = self
        guiJobs.start()
        MainActor.assumeIsolated {
            orchestratorCore.configuredCommand = config.orchestratorCommand
            orchestratorCore.startIfNeeded()
        }
        stripWindow?.setFloating(config.stripAlwaysOnTop)
        overviewWindow?.setFloating(config.stripAlwaysOnTop)
        tasksWindow?.setFloating(config.stripAlwaysOnTop)

        HotkeyCenter.handler = { [weak self] number in
            self?.handleShortcut(number)
        }
        hotkeys.register()
        observeWorkspaceNotifications()
        refreshTrust(announce: false)
        publishPresence()
        showStrip()
        lastUserActionAt = Date()
        poll()
        schedulePollTimer()
        if !windowBridge.isTrusted() {
            openOverview()
        }
    }

    func shutdown() {
        MainActor.assumeIsolated { orchestratorCore.stop() }
        guiJobs.stop()
        pollTimer?.invalidate()
        trustTimer?.invalidate()
        refreshWork?.cancel()
        saveWork?.cancel()
        cancelSnapRetries()

        // Always unhide and unpark every managed app on exit regardless of current toggle state.
        unhideAllTracked()
        unparkAllTracked(cascade: true)

        _ = try? ConfigStore.save(config, to: configURL)
        hotkeys.unregister()
        windowBridge.unwatch()
        for token in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
    }

    func snapshot(for app: ManagedApp) -> AppRuntimeSnapshot {
        if let snapshot = snapshots[app.id] { return snapshot }
        return AppRuntimeSnapshot(
            id: app.id,
            bundleIdentifier: app.bundleIdentifier,
            lifecycle: .notRunning,
            activity: .idle,
            unread: false,
            windowTitle: nil,
            cpuPercent: 0,
            memoryMB: 0,
            uptimeSeconds: nil,
            dockBadge: nil,
            lastFocusedAt: nil,
            lastSignalAt: nil,
            pid: nil,
            bundleExists: FileManager.default.fileExists(atPath: app.path),
            tracksWorkStatus: BuiltinCatalog.tracksWorkStatus(app)
        )
    }

    // MARK: - Shortcuts & Switching

    func handleShortcut(_ number: Int) {
        if number == 0 {
            toggleOverview()
            return
        }
        if number == HotkeyCenter.quickSwapIdentifier {
            swapWithPreviousApp()
            return
        }
        guard let app = AppListEditor.app(forShortcut: number, in: config.apps) else { return }
        selectApp(id: app.id)
    }

    func swapWithPreviousApp() {
        if let prev = previousSelectedAppID,
           prev != selectedAppID,
           config.apps.contains(where: { $0.id == prev }) {
            selectApp(id: prev)
            return
        }
        let runningApps = config.apps.filter { snapshot(for: $0).lifecycle != .notRunning }
        if let fallback = runningApps.first(where: { $0.id != selectedAppID }) ?? config.apps.first(where: { $0.id != selectedAppID }) {
            selectApp(id: fallback.id)
        }
    }

    func selectApp(id: UUID) {
        guard let app = config.apps.first(where: { $0.id == id }) else { return }
        noteUserAction()

        if secondaryAppID == id {
            // Clicking the secondary pane promotes it to primary and swaps them cleanly
            let oldPrimary = selectedAppID
            selectedAppID = id
            secondaryAppID = oldPrimary
            acknowledgeApp(id: id)
            closeOverview(restore: false)
            layoutStageWindows()
            return
        }

        let previous = selectedAppID
        if let previous, previous != id {
            previousSelectedAppID = previous
        }
        closeOverview(restore: false)
        selectedAppID = id
        acknowledgeApp(id: id)

        let runningNow = windowBridge.runningApplication(for: app) != nil
        if runningNow {
            if var tracker = trackers[id] {
                tracker.launchPendingSince = nil
                trackers[id] = tracker
            }
        } else {
            trackers[id] = StatusEngine.noteLaunchRequested(trackers[id] ?? .initial, now: Date())
            awaitingInitialSnapAppID = id
            awaitingInitialSnapUntil = Date().addingTimeInterval(4.5)
        }
        lastObservations[id] = windowBridge.presenceObservation(for: app)
        recompute(id: id)

        let steps = SwitchSequencer.steps(
            targetIsRunning: runningNow,
            accessibilityTrusted: windowBridge.isTrusted(),
            autoHideOthers: config.autoHideOthers,
            previousIsDifferent: previous != nil && previous != id
        )
        if steps.contains(.hidePrevious), let previous, previous != id, previous != secondaryAppID, runningNow {
            conceal(previous)
        }

        let targetFrame = targetFrameForApp(id: id)
        windowBridge.reveal(app) { [weak self] running in
            guard let self, self.selectedAppID == id else { return }
            if let running {
                self.hiddenBundleIDs.remove(app.bundleIdentifier)
                self.parkedIDs.remove(id)
                if self.windowBridge.isTrusted() {
                    let snapped = self.snap(pid: running.processIdentifier, to: targetFrame)
                    if snapped {
                        self.awaitingInitialSnapAppID = nil
                    } else {
                        self.awaitingInitialSnapAppID = id
                        self.awaitingInitialSnapUntil = Date().addingTimeInterval(3.5)
                    }
                    self.scheduleSnapRetries(appID: id)
                    self.windowBridge.watch(pid: running.processIdentifier)
                }
            } else if !runningNow {
                self.note("无法打开 \(app.displayName)。请确认它仍在原来的路径。")
            }
            if !runningNow, self.config.autoHideOthers {
                self.concealInactiveApps()
            }
            if self.isSplitActive {
                self.snapSecondaryIfNeeded()
            }
            self.publishPresence()
            self.pollSoon()
        }
    }

    // MARK: - Split Stage (Dual AI Side-by-Side)

    func toggleSplitApp(_ id: UUID) {
        guard config.apps.contains(where: { $0.id == id }) else { return }
        noteTrustProbe()
        guard windowBridge.isTrusted() else {
            note("需要开启辅助功能权限才能使用双栏分屏")
            windowBridge.promptTrust()
            return
        }
        if secondaryAppID == id {
            exitSplitMode()
            return
        }
        if selectedAppID == nil {
            selectApp(id: id)
            return
        }
        if selectedAppID == id {
            if let other = config.apps.first(where: { $0.id != id && snapshot(for: $0).lifecycle != .notRunning })
                ?? config.apps.first(where: { $0.id != id }) {
                secondaryAppID = other.id
            } else {
                note("至少需要两个应用才能开启分屏对比")
                return
            }
        } else {
            secondaryAppID = id
        }

        if let secID = secondaryAppID, let secApp = config.apps.first(where: { $0.id == secID }) {
            acknowledgeApp(id: secID)
            closeOverview(restore: false)
            if config.autoHideOthers {
                concealInactiveApps()
            }
            windowBridge.reveal(secApp) { [weak self] running in
                guard let self else { return }
                if running != nil {
                    self.hiddenBundleIDs.remove(secApp.bundleIdentifier)
                    self.parkedIDs.remove(secID)
                }
                self.layoutStageWindows()
                self.note("已开启双栏分屏：并排对比两个 AI")
            }
        }
    }

    func swapSplitPanes() {
        guard let primary = selectedAppID, let secondary = secondaryAppID else { return }
        selectedAppID = secondary
        secondaryAppID = primary
        layoutStageWindows()
        note("已交换左右分屏位置")
    }

    func exitSplitMode() {
        guard let oldSecondary = secondaryAppID else { return }
        secondaryAppID = nil
        if config.autoHideOthers {
            conceal(oldSecondary)
        }
        layoutStageWindows()
        note("已退出双栏分屏")
    }

    // MARK: - Prompt Broadcast / Quick Launcher

    func sendPromptToApp(_ id: UUID, text: String? = nil) {
        let content = (text ?? promptDraft).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else {
            selectApp(id: id)
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(content, forType: .string)
        selectApp(id: id)
        let name = config.apps.first(where: { $0.id == id })?.displayName ?? "目标 AI"
        note("已复制提示词并切换到 \(name)，按 ⌘V 即可发送")
    }

    func copyPromptAndLaunchRunning() {
        let content = promptDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(content, forType: .string)
        if let target = selectedAppID ?? config.apps.first?.id {
            selectApp(id: target)
        }
        note("提示词已复制到剪贴板（可用 ⌥1–⌥9 或 ⌥` 快速切换粘贴对比）")
    }

    // MARK: - App Lifecycle & List Editing

    func launch(_ id: UUID) {
        guard let app = config.apps.first(where: { $0.id == id }) else { return }
        noteUserAction()
        if windowBridge.runningApplication(for: app) != nil {
            selectApp(id: id)
            return
        }
        trackers[id] = StatusEngine.noteLaunchRequested(trackers[id] ?? .initial, now: Date())
        recompute(id: id)
        windowBridge.launch(app) { [weak self] launched in
            guard let self else { return }
            if !launched {
                self.note("无法启动 \(app.displayName)")
            }
            self.pollSoon()
        }
    }

    func quitApp(_ id: UUID) {
        guard let app = config.apps.first(where: { $0.id == id }),
              let running = windowBridge.runningApplication(for: app) else { return }
        hiddenBundleIDs.remove(app.bundleIdentifier)
        parkedIDs.remove(id)
        windowBridge.terminate(running)
        noteUserAction()
        if secondaryAppID == id {
            secondaryAppID = nil
            layoutStageWindows()
        }
        if selectedAppID == id {
            selectedAppID = secondaryAppID
            secondaryAppID = nil
            windowBridge.unwatch()
            layoutStageWindows()
        }
    }

    func revealInFinder(_ id: UUID) {
        guard let app = config.apps.first(where: { $0.id == id }) else { return }
        let url = URL(fileURLWithPath: app.path)
        guard FileManager.default.fileExists(atPath: url.path) else {
            note("未找到 \(app.path)")
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func removeApp(_ id: UUID) {
        if let app = config.apps.first(where: { $0.id == id }) {
            if hiddenBundleIDs.contains(app.bundleIdentifier) {
                windowBridge.runningApplication(for: app)?.unhide()
                hiddenBundleIDs.remove(app.bundleIdentifier)
            }
            if parkedIDs.contains(id), let running = windowBridge.runningApplication(for: app) {
                windowBridge.snap(pid: running.processIdentifier, to: config.workspace)
                parkedIDs.remove(id)
            }
        }
        config.apps = AppListEditor.removing(id: id, from: config.apps)
        trackers[id] = nil
        snapshots[id] = nil
        icons[id] = nil
        if secondaryAppID == id {
            secondaryAppID = nil
        }
        if selectedAppID == id {
            selectedAppID = secondaryAppID
            secondaryAppID = nil
            windowBridge.unwatch()
        }
        reloadIcons()
        saveSoon()
    }

    func moveApp(_ id: UUID, by offset: Int) {
        config.apps = AppListEditor.moving(id: id, by: offset, in: config.apps)
        saveSoon()
    }

    func discoverInstalledApps() {
        let discovered = AppDiscoveryService.scanInstalledAIApps(excluding: config.apps)
        guard !discovered.isEmpty else {
            note("未发现新的已安装 AI 应用（可通过「添加应用」手动选择任意 .app）")
            return
        }
        var apps = config.apps
        var addedNames: [String] = []
        for candidate in discovered {
            if case let .success(next) = AppListEditor.adding(candidate, to: apps) {
                apps = next
                addedNames.append(candidate.displayName)
            }
        }
        config.apps = apps
        reloadIcons()
        publishPresence()
        pollSoon()
        saveSoon()
        note("已自动发现并添加 \(addedNames.count) 款应用：\(addedNames.joined(separator: "、"))")
    }

    func resetCatalogToDefaults() {
        config.apps = BuiltinCatalog.apps
        reloadIcons()
        publishPresence()
        pollSoon()
        saveSoon()
        note("已恢复预置 AI 应用列表")
    }

    func exportConfiguration() {
        NSApp.activate()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "aistage-config.json"
        panel.prompt = "导出配置"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try ConfigStore.save(config, to: url)
            note("配置已导出至 \(url.lastPathComponent)")
        } catch {
            note("导出配置失败")
        }
    }

    func importConfiguration() {
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.prompt = "导入配置"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let data = try? Data(contentsOf: url),
              let outcome = try? ConfigStore.decode(data) else {
            note("配置文件格式无效，无法导入")
            return
        }
        config = outcome.config
        clampWorkspace(moveWindow: true)
        stripWindow?.setFloating(config.stripAlwaysOnTop)
        overviewWindow?.setFloating(config.stripAlwaysOnTop)
        tasksWindow?.setFloating(config.stripAlwaysOnTop)
        reloadIcons()
        publishPresence()
        pollSoon()
        saveSoon()
        note("已成功导入配置（共 \(config.apps.count) 款应用）")
    }

    func launchAll() {
        let now = Date()
        var count = 0
        for app in config.apps where windowBridge.runningApplication(for: app) == nil {
            guard FileManager.default.fileExists(atPath: app.path) else { continue }
            count += 1
            trackers[app.id] = StatusEngine.noteLaunchRequested(trackers[app.id] ?? .initial, now: now)
            recompute(id: app.id)
            windowBridge.launch(app) { _ in }
        }
        note(count > 0 ? "正在启动 \(count) 款未运行的本地 AI…" : "所有已安装的 AI 应用均已在运行")
        noteUserAction()
    }

    func hideAll() {
        selectedAppID = nil
        secondaryAppID = nil
        windowBridge.unwatch()
        for app in config.apps {
            conceal(app.id, forceEvenIfSelected: true)
        }
        note("已隐藏列表中的应用")
        noteUserAction()
    }

    func markAllIdle() {
        let now = Date()
        for app in config.apps where BuiltinCatalog.tracksWorkStatus(app) {
            let obs = lastObservations[app.id]
            trackers[app.id] = StatusEngine.markIdle(
                trackers[app.id] ?? .initial,
                now: now,
                statusToken: obs?.statusDrop?.token,
                currentBadge: obs?.dockBadge
            )
        }
        recomputeAll()
        note("已将 AI 应用标记为已读")
    }

    // MARK: - Workspace & Settings

    func toggleExpanded() {
        config.sidebarExpanded.toggle()
        clampWorkspace(moveWindow: true)
        saveSoon()
    }

    func setLayout(_ layout: DockLayout) {
        config.layout = layout
        clampWorkspace(moveWindow: true)
        saveSoon()
    }

    func setStripAlwaysOnTop(_ enabled: Bool) {
        config.stripAlwaysOnTop = enabled
        stripWindow?.setFloating(enabled)
        overviewWindow?.setFloating(enabled)
        tasksWindow?.setFloating(enabled)
        saveSoon()
        note(enabled ? "控制条和总览已固定在最前" : "控制条和总览已恢复普通层级")
    }

    func setNotificationsEnabled(_ enabled: Bool) {
        config.notificationsEnabled = enabled
        if enabled {
            notifier.requestPermissionIfNeeded()
        }
        saveSoon()
    }

    func setNotificationSound(_ enabled: Bool) {
        config.notificationSound = enabled
        saveSoon()
    }

    func applyWorkspacePreset(_ preset: WorkspacePreset) {
        noteTrustProbe()
        guard windowBridge.isTrusted() else {
            note("需要开启辅助功能权限才能自动调整和对齐窗口")
            windowBridge.promptTrust()
            return
        }
        let screen = windowBridge.visibleFrame(containing: config.workspace)
        config.workspace = WorkspaceGeometry.rect(
            for: preset,
            on: screen,
            layout: config.layout,
            sidebarExpanded: config.sidebarExpanded
        )
        saveSoon()
        applyFrames(moveManagedWindow: false)
        alignVisibleWindows()
        note("已按「\(preset.title)」对齐工作区")
    }

    func alignAllRunningWindows() {
        noteTrustProbe()
        guard windowBridge.isTrusted() else {
            note("需要开启辅助功能权限才能自动调整和对齐窗口")
            windowBridge.promptTrust()
            return
        }
        alignVisibleWindows()
        note("已重新对齐当前窗口")
    }

    func setAutoHideOthers(_ enabled: Bool) {
        config.autoHideOthers = enabled
        if !enabled {
            unhideAllTracked()
            unparkAllTracked(cascade: false)
        }
        saveSoon()
    }

    func setParkInsteadOfHide(_ enabled: Bool) {
        config.parkInsteadOfHide = enabled
        if !enabled {
            // Immediately rescue any off-screen parked windows so they never stay stranded at -16000
            let rescued = parkedIDs
            unparkAllTracked(cascade: false)
            if config.autoHideOthers {
                for id in rescued where id != selectedAppID && id != secondaryAppID {
                    conceal(id)
                }
            }
        } else {
            unhideAllTracked()
        }
        saveSoon()
    }

    func toggleOverview() {
        if overviewPresented {
            closeOverview(restore: true)
        } else {
            openOverview()
        }
    }

    func openOverview() {
        let shouldConceal = !overviewPresented
        overviewPresented = true
        if shouldConceal, config.autoHideOthers {
            if let selectedAppID { conceal(selectedAppID, forceEvenIfSelected: true) }
            if let secondaryAppID { conceal(secondaryAppID, forceEvenIfSelected: true) }
        }
        NSApp.activate()
        overviewWindow?.show(frame: appKitRect(for: config.workspace))
    }

    func closeOverview(restore: Bool) {
        let wasOpen = overviewPresented
        overviewPresented = false
        overviewWindow?.orderOut()
        if restore && wasOpen {
            restoreSelected()
        }
    }

    func openSettings() {
        noteTrustProbe()
        NSApp.activate()
        settingsWindow?.show()
    }

    func openTasks() {
        NSApp.activate()
        MainActor.assumeIsolated {
            orchestratorCore.configuredCommand = config.orchestratorCommand
            orchestratorCore.startIfNeeded()
        }
        tasksWindow?.show()
    }

    /// Unhides and focuses an app for one orchestrator GUI send. While pinned, auto-hide will not conceal it.
    @discardableResult
    func revealGuiApp(bundleIdentifier: String) -> Bool {
        guiPinnedBundles.insert(bundleIdentifier)
        hiddenBundleIDs.remove(bundleIdentifier)
        if let app = config.apps.first(where: { $0.bundleIdentifier == bundleIdentifier }) {
            parkedIDs.remove(app.id)
        }
        windowBridge.refreshRunningApplications()
        guard let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first else {
            return false
        }
        windowBridge.unhide(running)
        if windowBridge.isTrusted() {
            _ = windowBridge.snap(pid: running.processIdentifier, to: config.workspace, raise: true)
        }
        _ = running.activate(from: .current, options: [.activateAllWindows])
        return true
    }

    func launchGuiApp(appPath: String, completion: @escaping (Bool) -> Void) {
        let url = URL(fileURLWithPath: appPath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            completion(false)
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { running, _ in
            DispatchQueue.main.async {
                completion(running != nil)
            }
        }
    }

    func releaseGuiApp(bundleIdentifier: String) {
        guiPinnedBundles.remove(bundleIdentifier)
    }

    /// Not running counts as hidden, so a client we had to launch does not stay in front.
    func guiWasHidden(bundleIdentifier: String) -> Bool {
        guard let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first else {
            return true
        }
        return running.isHidden
    }

    func restoreGuiApp(bundleIdentifier: String, wasHidden: Bool) {
        guiPinnedBundles.remove(bundleIdentifier)
        guard wasHidden else { return }
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first?.hide()
    }

    func openAccessibilitySettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility",
        ]
        for item in candidates {
            if let url = URL(string: item), NSWorkspace.shared.open(url) { return }
        }
    }

    func showStrip() {
        stripVisible = true
        applyFrames(moveManagedWindow: false)
        stripWindow?.show()
    }

    func hideStrip() {
        stripVisible = false
        stripWindow?.orderOut()
    }

    func toggleStrip() {
        stripVisible ? hideStrip() : showStrip()
    }

    func markAwaitingReview(_ id: UUID) {
        guard let app = config.apps.first(where: { $0.id == id }), BuiltinCatalog.tracksWorkStatus(app) else { return }
        trackers[id] = StatusEngine.markAwaitingReview(trackers[id] ?? .initial)
        recompute(id: id)
    }

    func markIdle(_ id: UUID) {
        guard let app = config.apps.first(where: { $0.id == id }), BuiltinCatalog.tracksWorkStatus(app) else { return }
        let obs = lastObservations[id]
        trackers[id] = StatusEngine.markIdle(
            trackers[id] ?? .initial,
            now: Date(),
            statusToken: obs?.statusDrop?.token,
            currentBadge: obs?.dockBadge
        )
        recompute(id: id)
    }

    func setStripHover(_ id: UUID, hovering: Bool) {
        if hovering {
            if hoveredAppID != id { hoveredAppID = id }
        } else if hoveredAppID == id {
            hoveredAppID = nil
        }
    }

    func setCardHover(_ id: UUID, hovering: Bool) {
        if hovering {
            if hoveredCardID != id { hoveredCardID = id }
        } else if hoveredCardID == id {
            hoveredCardID = nil
        }
    }

    func openAccessibilitySettings() {
        windowBridge.openAccessibilitySettings()
    }

    func recheckAccessibility() {
        if !windowBridge.isTrusted() {
            windowBridge.promptTrust()
        }
        refreshTrust(announce: true)
    }

    func pickAndAddApplications() {
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.prompt = "添加"
        panel.message = "选择要纳入 AI Stage 的本地 macOS 应用"
        guard panel.runModal() == .OK else { return }
        addApplications(at: panel.urls)
    }

    func beginWorkspaceDrag() {
        dragOrigin = config.workspace
    }

    func updateWorkspaceDrag(dx: Double, dy: Double) {
        guard let dragOrigin else { return }
        let moved = WorkspaceGeometry.translating(dragOrigin, dx: dx, dy: dy)
        let screen = windowBridge.visibleFrame(containing: moved)
        config.workspace = WorkspaceGeometry.clamped(
            workspace: moved,
            to: screen,
            layout: config.layout,
            sidebarExpanded: config.sidebarExpanded
        )
        applyFrames(moveManagedWindow: true)
    }

    func endWorkspaceDrag() {
        dragOrigin = nil
        saveSoon()
    }

    // MARK: - Internal Window & Layout Mechanics

    private func buildInterface() {
        let strip = StripWindowController(stage: self)
        let overview = OverviewWindowController(stage: self)
        let settings = SettingsWindowController(stage: self)
        strip.onClose = { [weak self] in
            self?.hideStrip()
        }
        strip.onDeminiaturize = { [weak self] in
            self?.applyFrames(moveManagedWindow: false)
        }
        strip.onUserMove = { [weak self] frame in
            self?.followStripDrag(frame)
        }
        overview.onClose = { [weak self] in
            guard let self, self.overviewPresented else { return }
            self.overviewPresented = false
            self.restoreSelected()
        }
        stripWindow = strip
        overviewWindow = overview
        settingsWindow = settings
        tasksWindow = TasksWindowController(stage: self, server: guiJobs)
        statusItem = StatusItemController(stage: self)
    }

    private func acknowledgeApp(id: UUID) {
        let obs = lastObservations[id]
        trackers[id] = StatusEngine.acknowledgeFocus(
            trackers[id] ?? .initial,
            now: Date(),
            statusToken: obs?.statusDrop?.token,
            currentBadge: obs?.dockBadge
        )
        if var snapshot = snapshots[id] {
            snapshot.unread = false
            if snapshot.activity == .recentActivity {
                snapshot.activity = .idle
            }
            snapshot.lastFocusedAt = Date()
            snapshots[id] = snapshot
        }
    }

    private func targetFrameForApp(id: UUID) -> Rect {
        guard isSplitActive else { return config.workspace }
        let split = WorkspaceGeometry.splitFrames(in: config.workspace)
        return id == secondaryAppID ? split.secondary : split.primary
    }

    private func layoutStageWindows() {
        guard windowBridge.isTrusted() else { return }
        if isSplitActive {
            let split = WorkspaceGeometry.splitFrames(in: config.workspace)
            if let secID = secondaryAppID,
               let secApp = config.apps.first(where: { $0.id == secID }),
               let secRunning = windowBridge.runningApplication(for: secApp) {
                windowBridge.unhide(secRunning)
                hiddenBundleIDs.remove(secApp.bundleIdentifier)
                parkedIDs.remove(secID)
                _ = snap(pid: secRunning.processIdentifier, to: split.secondary, raise: true)
            }
            if let priID = selectedAppID,
               let priApp = config.apps.first(where: { $0.id == priID }),
               let priRunning = windowBridge.runningApplication(for: priApp) {
                windowBridge.unhide(priRunning)
                hiddenBundleIDs.remove(priApp.bundleIdentifier)
                parkedIDs.remove(priID)
                windowBridge.activate(priRunning)
                _ = snap(pid: priRunning.processIdentifier, to: split.primary, raise: true)
                windowBridge.watch(pid: priRunning.processIdentifier)
            }
        } else if let priID = selectedAppID,
                  let priApp = config.apps.first(where: { $0.id == priID }),
                  let priRunning = windowBridge.runningApplication(for: priApp) {
            windowBridge.unhide(priRunning)
            hiddenBundleIDs.remove(priApp.bundleIdentifier)
            parkedIDs.remove(priID)
            windowBridge.activate(priRunning)
            _ = snap(pid: priRunning.processIdentifier, to: config.workspace, raise: true)
            windowBridge.watch(pid: priRunning.processIdentifier)
        }
    }

    private func snapSecondaryIfNeeded() {
        guard isSplitActive,
              let secID = secondaryAppID,
              let secApp = config.apps.first(where: { $0.id == secID }),
              let secRunning = windowBridge.runningApplication(for: secApp) else { return }
        let split = WorkspaceGeometry.splitFrames(in: config.workspace)
        _ = snap(pid: secRunning.processIdentifier, to: split.secondary, raise: false)
    }

    private func concealInactiveApps() {
        for app in config.apps where app.id != selectedAppID && app.id != secondaryAppID {
            conceal(app.id)
        }
    }

    private func unhideAllTracked() {
        for bundle in hiddenBundleIDs {
            NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first?.unhide()
        }
        hiddenBundleIDs.removeAll()
    }

    private func unparkAllTracked(cascade: Bool) {
        guard !parkedIDs.isEmpty else { return }
        for (index, app) in config.apps.enumerated() where parkedIDs.contains(app.id) {
            guard let running = windowBridge.runningApplication(for: app) else { continue }
            var frame = config.workspace
            if cascade {
                frame.x += Double(index) * 24
                frame.y += Double(index) * 24
            }
            windowBridge.snap(pid: running.processIdentifier, to: frame, raise: false)
        }
        parkedIDs.removeAll()
    }

    private func handleWatchedWindowCreated(pid: pid_t) {
        guard !overviewPresented,
              let selectedAppID,
              let app = config.apps.first(where: { $0.id == selectedAppID }),
              let running = windowBridge.runningApplication(for: app),
              running.processIdentifier == pid else { return }
        // Snap newly created Electron / native main windows into the Stage workspace instead of letting
        // their initial default frame overwrite `config.workspace`.
        let frame = targetFrameForApp(id: selectedAppID)
        if snap(pid: pid, to: frame) {
            awaitingInitialSnapAppID = nil
        }
    }

    private func publishPresence() {
        var next = lastObservations
        for app in config.apps {
            var observation = windowBridge.presenceObservation(for: app)
            if let previous = next[app.id] {
                observation.cpuPercent = previous.cpuPercent
                observation.memoryMB = previous.memoryMB
                observation.uptimeSeconds = previous.uptimeSeconds
                observation.childCount = previous.childCount
                observation.activeWorkerCount = previous.activeWorkerCount
                observation.dockBadge = previous.dockBadge
                observation.windowTitle = previous.windowTitle
                observation.hasReviewPrompt = previous.hasReviewPrompt
                observation.hasBusyIndicator = previous.hasBusyIndicator
                observation.hasStandardWindow = previous.hasStandardWindow
                observation.statusDrop = previous.statusDrop
                observation.sessionActivity = previous.sessionActivity
                observation.sessionDetail = previous.sessionDetail
            }
            observation = windowBridge.decorateFrontmostTitle(observation)
            next[app.id] = observation
        }
        lastObservations = next
        recomputeAll()
        hasCompletedFirstPoll = true
    }

    @discardableResult
    private func snap(pid: pid_t, to rect: Rect? = nil, raise: Bool = true) -> Bool {
        if !windowBridge.isTrusted() {
            noteTrustProbe()
            return false
        }
        suppressFollowUntil = Date().addingTimeInterval(0.6)
        return windowBridge.snap(pid: pid, to: rect ?? config.workspace, raise: raise)
    }

    private func conceal(_ id: UUID, forceEvenIfSelected: Bool = false) {
        if !forceEvenIfSelected && (id == selectedAppID || id == secondaryAppID) {
            return
        }
        guard let app = config.apps.first(where: { $0.id == id }),
              let running = windowBridge.runningApplication(for: app) else { return }
        if guiPinnedBundles.contains(app.bundleIdentifier) {
            return
        }
        if config.parkInsteadOfHide {
            if windowBridge.park(pid: running.processIdentifier) {
                parkedIDs.insert(id)
            }
        } else {
            windowBridge.hide(running)
            hiddenBundleIDs.insert(app.bundleIdentifier)
        }
    }

    private func restoreSelected() {
        guard selectedAppID != nil else { return }
        layoutStageWindows()
        if let selectedAppID {
            scheduleSnapRetries(appID: selectedAppID)
        }
    }

    private func alignVisibleWindows() {
        if isSplitActive {
            layoutStageWindows()
            return
        }
        for app in config.apps {
            guard let running = windowBridge.runningApplication(for: app) else { continue }
            let selected = app.id == selectedAppID
            let visible = !running.isHidden && !parkedIDs.contains(app.id)
            guard visible || selected else { continue }
            if selected && (running.isHidden || parkedIDs.contains(app.id)) {
                windowBridge.unhide(running)
                hiddenBundleIDs.remove(app.bundleIdentifier)
                parkedIDs.remove(app.id)
                windowBridge.activate(running)
            }
            _ = snap(pid: running.processIdentifier, to: config.workspace, raise: selected)
            if selected {
                scheduleSnapRetries(appID: app.id)
                windowBridge.watch(pid: running.processIdentifier)
            }
        }
    }

    private func cancelSnapRetries() {
        for item in snapRetries { item.cancel() }
        snapRetries.removeAll()
    }

    private func scheduleSnapRetries(appID: UUID) {
        cancelSnapRetries()
        let delays: [TimeInterval] = [0.22, 0.55, 1.1, 2.0, 3.2]
        for delay in delays {
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.selectedAppID == appID,
                      let app = self.config.apps.first(where: { $0.id == appID }),
                      let running = self.windowBridge.runningApplication(for: app) else { return }
                let target = self.targetFrameForApp(id: appID)
                if self.snap(pid: running.processIdentifier, to: target) {
                    self.awaitingInitialSnapAppID = nil
                    self.windowBridge.watch(pid: running.processIdentifier, forceRefreshWindows: true)
                    self.cancelSnapRetries()
                }
            }
            snapRetries.append(work)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    private func syncFromActiveWindow() {
        guard !overviewPresented, !isSplitActive, dragOrigin == nil, Date() >= suppressFollowUntil else { return }
        guard let selectedAppID,
              let app = config.apps.first(where: { $0.id == selectedAppID }),
              let running = windowBridge.runningApplication(for: app),
              !running.isHidden else { return }

        if awaitingInitialSnapAppID == selectedAppID, Date() < awaitingInitialSnapUntil {
            if snap(pid: running.processIdentifier, to: config.workspace) {
                awaitingInitialSnapAppID = nil
            }
            return
        }

        guard let frame = windowBridge.currentFrame(pid: running.processIdentifier) else { return }
        if frame.x < -4_000 || frame.width < 200 || frame.height < 200 { return }
        if frame.approximatelyEquals(config.workspace, tolerance: 1.5) { return }
        config.workspace = frame
        applyFrames(moveManagedWindow: false)
        saveSoon()
    }

    private func followStripDrag(_ frame: CGRect) {
        guard stripVisible else { return }
        let quartz = ScreenMapping(primaryHeight: windowBridge.primaryHeight()).appKitToQuartz(
            Rect(x: frame.origin.x, y: frame.origin.y, width: frame.size.width, height: frame.size.height)
        )
        let aligned = WorkspaceGeometry.workspace(
            matching: quartz,
            layout: config.layout,
            sidebarExpanded: config.sidebarExpanded,
            workspaceSize: config.workspace
        )
        if aligned.approximatelyEquals(config.workspace, tolerance: 0.5) { return }
        let screen = windowBridge.visibleFrame(containing: aligned)
        config.workspace = WorkspaceGeometry.clamped(
            workspace: aligned,
            to: screen,
            layout: config.layout,
            sidebarExpanded: config.sidebarExpanded
        )
        applyFrames(moveManagedWindow: true)
        saveSoon()
    }

    private func clampWorkspace(moveWindow: Bool) {
        let screen = windowBridge.visibleFrame(containing: config.workspace)
        config.workspace = WorkspaceGeometry.clamped(
            workspace: config.workspace,
            to: screen,
            layout: config.layout,
            sidebarExpanded: config.sidebarExpanded
        )
        applyFrames(moveManagedWindow: moveWindow)
    }

    private func applyFrames(moveManagedWindow: Bool) {
        guard stripVisible else { return }
        let frames = WorkspaceGeometry.frames(
            workspace: config.workspace,
            layout: config.layout,
            sidebarExpanded: config.sidebarExpanded
        )
        var strip = frames.strip
        let screen = windowBridge.visibleFrame(containing: config.workspace)
        if config.layout == .leftSidebar {
            strip.x = max(screen.x, min(strip.x, screen.maxX - strip.width))
        } else {
            strip.y = max(screen.y, min(strip.y, screen.maxY - strip.height))
        }
        stripWindow?.setFrame(appKitRect(for: strip))
        if overviewPresented {
            overviewWindow?.setFrame(appKitRect(for: frames.workspace))
        }
        guard moveManagedWindow, !overviewPresented else { return }
        if isSplitActive {
            let split = WorkspaceGeometry.splitFrames(in: config.workspace)
            if let priID = selectedAppID,
               let priApp = config.apps.first(where: { $0.id == priID }),
               let priRunning = windowBridge.runningApplication(for: priApp),
               !priRunning.isHidden {
                _ = snap(pid: priRunning.processIdentifier, to: split.primary, raise: false)
            }
            if let secID = secondaryAppID,
               let secApp = config.apps.first(where: { $0.id == secID }),
               let secRunning = windowBridge.runningApplication(for: secApp),
               !secRunning.isHidden {
                _ = snap(pid: secRunning.processIdentifier, to: split.secondary, raise: false)
            }
        } else if let selectedAppID,
                  let app = config.apps.first(where: { $0.id == selectedAppID }),
                  let running = windowBridge.runningApplication(for: app),
                  !running.isHidden {
            _ = snap(pid: running.processIdentifier, to: config.workspace)
        }
    }

    private func appKitRect(for quartz: Rect) -> CGRect {
        let mapped = ScreenMapping(primaryHeight: windowBridge.primaryHeight()).quartzToAppKit(quartz)
        return CGRect(x: mapped.x, y: mapped.y, width: mapped.width, height: mapped.height)
    }

    // MARK: - Polling & Telemetry

    private func poll() {
        guard !pollInFlight else {
            pollPending = true
            return
        }
        pollInFlight = true
        pollCount += 1
        windowBridge.refreshRunningApplications()
        syncFromActiveWindow()
        let states = trackedWorkStates()
        let hot = states.contains(where: PollSchedule.isHot)
        var collected: [UUID: ProcessObservation] = [:]
        var statusPids: [UUID: pid_t] = [:]
        for app in config.apps {
            let tracks = BuiltinCatalog.tracksWorkStatus(app)
            var observation = windowBridge.presenceObservation(for: app)
            if tracks, let previous = lastObservations[app.id] {
                observation.cpuPercent = previous.cpuPercent
                observation.memoryMB = previous.memoryMB
                observation.uptimeSeconds = previous.uptimeSeconds
                observation.childCount = previous.childCount
                observation.activeWorkerCount = previous.activeWorkerCount
                observation.windowTitle = previous.windowTitle
                observation.dockBadge = previous.dockBadge
                observation.hasReviewPrompt = previous.hasReviewPrompt
                observation.hasBusyIndicator = previous.hasBusyIndicator
                observation.hasStandardWindow = previous.hasStandardWindow
                observation.statusDrop = previous.statusDrop
                observation.sessionActivity = previous.sessionActivity
                observation.sessionDetail = previous.sessionDetail
            }
            collected[app.id] = observation
            if tracks, observation.isRunning, let pid = observation.pid {
                statusPids[app.id] = pid
            }
        }
        let budget = PollSchedule.axBudget(pollIndex: pollCount, anyRunning: !statusPids.isEmpty, hot: hot)
        if budget.walkDock, windowBridge.isTrusted() {
            let badges = windowBridge.dockBadgesByTitle()
            for app in config.apps where BuiltinCatalog.tracksWorkStatus(app) {
                collected[app.id]?.dockBadge = badges[app.displayName] ?? badges[bundleFileName(app.path)]
            }
        }
        if budget.inspectWindows, windowBridge.isTrusted() {
            for app in config.apps where BuiltinCatalog.tracksWorkStatus(app) {
                guard collected[app.id]?.isRunning == true, let pid = collected[app.id]?.pid else { continue }
                let hint = windowBridge.reviewHint(pid: pid)
                collected[app.id]?.hasReviewPrompt = hint.prompt
                collected[app.id]?.hasBusyIndicator = hint.busy
                collected[app.id]?.hasStandardWindow = hint.hasWindow
                if let title = hint.title {
                    collected[app.id]?.windowTitle = title
                }
            }
        }
        for app in config.apps where BuiltinCatalog.tracksWorkStatus(app) {
            if var observation = collected[app.id] {
                observation = windowBridge.decorateFrontmostTitle(observation)
                collected[app.id] = observation
            }
        }
        lastObservations = collected
        recomputeAll()
        if !hasCompletedFirstPoll {
            hasCompletedFirstPoll = true
        }
        let wanted = statusPids
        let trackedApps = BuiltinCatalog.appsTrackingWorkStatus(config.apps)
        let bundleIDs = trackedApps.map(\.bundleIdentifier)
        let queries = trackedApps.map { app in
            SessionQuery(
                bundleIdentifier: app.bundleIdentifier,
                background: lastObservations[app.id]?.isFrontmost != true,
                lastFocusedAt: trackers[app.id]?.lastFocusedAt,
                wasRunning: snapshots[app.id]?.workState == .running,
                appStartedAt: appStartedAt
            )
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let readTree = PollSchedule.shouldReadProcessTree(runningCount: wanted.count, pollIndex: pollCount, hot: hot)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            self.probe.prune(keeping: Set(wanted.values))
            let nodes = readTree ? self.probe.processTree() : []
            let now = Date()
            let drops = self.statusDrops(for: bundleIDs, now: now)
            let sessionReadings = self.sessions.readings(for: queries, home: home, now: now)
            var measured: [UUID: ProbeMeasure] = [:]
            if readTree {
                for (id, pid) in wanted {
                    measured[id] = self.probe.measureTree(root: pid, nodes: nodes, now: now)
                }
            }
            let measures = measured
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pollInFlight = false
                for app in self.config.apps where BuiltinCatalog.tracksWorkStatus(app) {
                    self.lastObservations[app.id]?.statusDrop = drops[app.bundleIdentifier]
                    let reading = sessionReadings[app.bundleIdentifier] ?? .quiet
                    self.lastObservations[app.id]?.sessionActivity = reading.activity
                    self.lastObservations[app.id]?.sessionDetail = reading.detail
                }
                for app in self.config.apps where !BuiltinCatalog.tracksWorkStatus(app) {
                    self.lastObservations[app.id]?.statusDrop = nil
                    self.lastObservations[app.id]?.sessionActivity = .quiet
                    self.lastObservations[app.id]?.sessionDetail = nil
                    self.lastObservations[app.id]?.dockBadge = nil
                    self.lastObservations[app.id]?.hasReviewPrompt = false
                    self.lastObservations[app.id]?.hasBusyIndicator = false
                    self.lastObservations[app.id]?.windowTitle = nil
                    self.lastObservations[app.id]?.cpuPercent = 0
                    self.lastObservations[app.id]?.memoryMB = 0
                    self.lastObservations[app.id]?.uptimeSeconds = nil
                    self.lastObservations[app.id]?.childCount = 0
                    self.lastObservations[app.id]?.activeWorkerCount = 0
                }
                for (id, measure) in measures {
                    guard self.lastObservations[id]?.isRunning == true,
                          self.lastObservations[id]?.pid == wanted[id] else { continue }
                    self.lastObservations[id]?.cpuPercent = measure.cpuPercent
                    self.lastObservations[id]?.memoryMB = measure.memoryMB
                    self.lastObservations[id]?.uptimeSeconds = measure.uptime
                    self.lastObservations[id]?.childCount = measure.childCount
                    self.lastObservations[id]?.activeWorkerCount = measure.activeWorkerCount
                }
                self.recomputeAll()
                self.schedulePollTimer()
                if self.pollPending {
                    self.pollPending = false
                    self.refreshSoon()
                }
            }
        }
    }

    private func statusDrops(for bundleIDs: [String], now: Date) -> [String: AgentStatusDrop] {
        let directory = ConfigStore.directoryURL(home: FileManager.default.homeDirectoryForCurrentUser)
            .appendingPathComponent("status", isDirectory: true)
        var drops: [String: AgentStatusDrop] = [:]
        for bundleID in bundleIDs {
            let url = directory.appendingPathComponent("\(bundleID).json")
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let modified = attributes[.modificationDate] as? Date
            else { continue }
            let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
            let stamp = FileFingerprint(modifiedAt: modified, size: size)
            let data: Data
            if let cached = statusFileCache[bundleID], cached.0 == stamp {
                data = cached.1
            } else if let read = try? Data(contentsOf: url) {
                statusFileCache[bundleID] = (stamp, read)
                data = read
            } else {
                continue
            }
            guard let drop = AgentStatusFile.parse(data: data, now: now, fileModifiedAt: modified) else { continue }
            drops[bundleID] = drop
        }
        return drops
    }

    private func pollSoon() {
        refreshSoon()
    }

    private func noteUserAction() {
        lastUserActionAt = Date()
        schedulePollTimer()
        refreshSoon()
    }

    private func refreshSoon() {
        refreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.poll()
        }
        refreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + PollSchedule.eventDebounce, execute: work)
    }

    private func trackedWorkStates() -> [AgentWorkState] {
        config.apps.compactMap { app in
            guard BuiltinCatalog.tracksWorkStatus(app) else { return nil }
            return snapshots[app.id]?.workState ?? .notRunning
        }
    }

    private func schedulePollTimer() {
        let states = trackedWorkStates()
        let interval = PollSchedule.interval(states: states, now: Date(), lastActionAt: lastUserActionAt)
        pollTimer?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            self?.poll()
        }
        timer.tolerance = PollSchedule.tolerance(for: interval)
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func recomputeAll() {
        for app in config.apps {
            recompute(id: app.id)
        }
        refreshMenuBadge()
    }

    private func recompute(id: UUID) {
        guard let app = config.apps.first(where: { $0.id == id }) else { return }
        var observation = lastObservations[id] ?? ProcessObservation.notRunning
        if lastObservations[id] == nil {
            observation.bundleExists = FileManager.default.fileExists(atPath: app.path)
        }
        let previousSnapshot = snapshots[id]
        let result = StatusEngine.makeSnapshot(
            app: app,
            observation: observation,
            state: trackers[id] ?? .initial,
            isSelected: selectedAppID == id || secondaryAppID == id,
            now: Date()
        )
        trackers[id] = result.state
        let stable = PublishGate.stabilized(result.snapshot, previous: previousSnapshot)
        if snapshots[id] != stable {
            snapshots[id] = stable
        }
        if hasCompletedFirstPoll,
           stable.tracksWorkStatus,
           let alert = TransitionNotifier.evaluate(previous: previousSnapshot, current: stable, appName: app.displayName) {
            notifier.notify(alert, enabled: config.notificationsEnabled, playSound: config.notificationSound)
        }
    }

    private func refreshMenuBadge() {
        let summary = FleetMetrics.summarize(Array(snapshots.values))
        let next = (summary.awaitingReview, summary.working, summary.justFinished)
        if let lastMenuSummary, lastMenuSummary == next { return }
        lastMenuSummary = next
        statusItem?.setAttention(review: summary.awaitingReview, working: summary.working, finished: summary.justFinished)
    }

    private func reloadIcons() {
        let next = iconRepo.icons(for: config.apps)
        var changed = icons.count != next.count
        if !changed {
            for (id, image) in next where icons[id] !== image {
                changed = true
                break
            }
        }
        if changed {
            icons = next
        }
    }

    private func addApplications(at urls: [URL]) {
        var apps = config.apps
        var skipped: [String] = []
        for url in urls where url.pathExtension.lowercased() == "app" {
            let bundle = Bundle(url: url)
            let bundleID = bundle?.bundleIdentifier ?? ""
            let name = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? url.deletingPathExtension().lastPathComponent
            guard !bundleID.isEmpty else {
                skipped.append(name)
                continue
            }
            let app = ManagedApp(
                id: UUID(),
                displayName: name,
                bundleIdentifier: bundleID,
                path: url.path,
                order: apps.count
            )
            switch AppListEditor.adding(app, to: apps) {
            case let .success(next):
                apps = next
            case .failure:
                skipped.append(name)
            }
        }
        config.apps = apps
        reloadIcons()
        publishPresence()
        saveSoon()
        if skipped.isEmpty {
            note("已添加本地应用")
        } else {
            note("已跳过：\(skipped.joined(separator: "、"))")
        }
    }

    private func observeWorkspaceNotifications() {
        let names: [Notification.Name] = [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didHideApplicationNotification,
            NSWorkspace.didUnhideApplicationNotification,
            NSWorkspace.didActivateApplicationNotification
        ]
        let center = NSWorkspace.shared.notificationCenter
        for name in names {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                switch name {
                case NSWorkspace.didActivateApplicationNotification,
                     NSWorkspace.didLaunchApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification:
                    self?.noteUserAction()
                default:
                    self?.refreshSoon()
                }
            }
            workspaceObservers.append(token)
        }
    }

    private func refreshTrust(announce: Bool) {
        let trusted = windowBridge.isTrusted()
        if trusted {
            stopTrustWatch()
            if !accessibilityTrusted {
                accessibilityTrusted = true
                if announce {
                    note("辅助功能权限已开启")
                }
            }
            return
        }
        if accessibilityTrusted {
            accessibilityTrusted = false
        }
        startTrustWatch()
    }

    private func noteTrustProbe() {
        refreshTrust(announce: false)
    }

    private func startTrustWatch() {
        guard trustTimer == nil else { return }
        let timer = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
            self?.refreshTrust(announce: true)
        }
        timer.tolerance = 0.4
        RunLoop.main.add(timer, forMode: .common)
        trustTimer = timer
    }

    private func stopTrustWatch() {
        trustTimer?.invalidate()
        trustTimer = nil
    }

    private func saveSoon() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            _ = try? ConfigStore.save(self.config, to: self.configURL)
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func note(_ message: String) {
        statusMessage = message
        statusClear?.cancel()
        let work = DispatchWorkItem { [weak self] in
            if self?.statusMessage == message {
                self?.statusMessage = nil
            }
        }
        statusClear = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
    }

    private func bundleFileName(_ path: String) -> String {
        URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
    }
}
#endif
