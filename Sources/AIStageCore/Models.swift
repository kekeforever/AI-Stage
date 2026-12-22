import Foundation

/// Quartz-style rectangle: origin is the top-left, Y grows downward.
/// Window frames exchanged with Accessibility and `CGWindowList` use this space.
public struct Rect: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var centerX: Double { x + width / 2 }
    public var centerY: Double { y + height / 2 }

    public func translated(dx: Double, dy: Double) -> Rect {
        Rect(x: x + dx, y: y + dy, width: width, height: height)
    }

    public func approximatelyEquals(_ other: Rect, tolerance: Double) -> Bool {
        abs(x - other.x) <= tolerance
            && abs(y - other.y) <= tolerance
            && abs(width - other.width) <= tolerance
            && abs(height - other.height) <= tolerance
    }
}

public struct CPUTickSample: Equatable, Sendable {
    public var totalNanoseconds: UInt64
    public var capturedAt: Date

    public init(totalNanoseconds: UInt64, capturedAt: Date) {
        self.totalNanoseconds = totalNanoseconds
        self.capturedAt = capturedAt
    }
}

public enum DockLayout: String, Codable, Equatable, Sendable {
    case leftSidebar
    case topTabStrip
    case island
}

public struct ManagedApp: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var displayName: String
    public var bundleIdentifier: String
    public var path: String
    public var order: Int

    public init(
        id: UUID,
        displayName: String,
        bundleIdentifier: String,
        path: String,
        order: Int
    ) {
        self.id = id
        self.displayName = displayName
        self.bundleIdentifier = bundleIdentifier
        self.path = path
        self.order = order
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case displayName
        case bundleIdentifier
        case path
        case order
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        displayName = try container.decode(String.self, forKey: .displayName)
        bundleIdentifier = try container.decode(String.self, forKey: .bundleIdentifier)
        path = try container.decode(String.self, forKey: .path)
        order = try container.decodeIfPresent(Int.self, forKey: .order) ?? 0
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(displayName, forKey: .displayName)
        try container.encode(bundleIdentifier, forKey: .bundleIdentifier)
        try container.encode(path, forKey: .path)
        try container.encode(order, forKey: .order)
    }
}

public struct StageConfig: Codable, Equatable, Sendable {
    public static let currentSchema = 2

    public var didAddWorkspaceTools = false

    public mutating func addWorkspaceToolsOnce(from installed: [ManagedApp]) {
        guard !didAddWorkspaceTools else { return }
        for tool in BuiltinCatalog.workspaceTools {
            guard var item = installed.first(where: { $0.bundleIdentifier == tool.bundleIdentifier }),
                  !apps.contains(where: { $0.path == item.path }) else { continue }
            item.displayName = tool.displayName
            if case let .success(updated) = AppListEditor.adding(item, to: apps) {
                apps = updated
            }
        }
        didAddWorkspaceTools = true
    }

    public var schemaVersion: Int
    public var apps: [ManagedApp]
    public var workspace: Rect
    public var layout: DockLayout
    public var sidebarExpanded: Bool
    public var autoHideOthers: Bool
    public var parkInsteadOfHide: Bool
    public var stripAlwaysOnTop: Bool
    public var notificationsEnabled: Bool
    public var notificationSound: Bool

    public init(
        schemaVersion: Int = StageConfig.currentSchema,
        apps: [ManagedApp],
        workspace: Rect,
        layout: DockLayout,
        sidebarExpanded: Bool,
        autoHideOthers: Bool,
        parkInsteadOfHide: Bool,
        stripAlwaysOnTop: Bool = true,
        notificationsEnabled: Bool = true,
        notificationSound: Bool = false
    ) {
        self.schemaVersion = schemaVersion
        self.apps = apps
        self.workspace = workspace
        self.layout = layout
        self.sidebarExpanded = sidebarExpanded
        self.autoHideOthers = autoHideOthers
        self.parkInsteadOfHide = parkInsteadOfHide
        self.stripAlwaysOnTop = stripAlwaysOnTop
        self.notificationsEnabled = notificationsEnabled
        self.notificationSound = notificationSound
    }

    public static let factoryWorkspace = Rect(x: 180, y: 90, width: 1120, height: 760)

    public static func factory() -> StageConfig {
        StageConfig(
            schemaVersion: currentSchema,
            apps: BuiltinCatalog.apps,
            workspace: factoryWorkspace,
            layout: .leftSidebar,
            sidebarExpanded: true,
            autoHideOthers: true,
            parkInsteadOfHide: false,
            stripAlwaysOnTop: true,
            notificationsEnabled: true,
            notificationSound: false
        )
    }

    private enum CodingKeys: String, CodingKey {
        case didAddWorkspaceTools
        case schemaVersion
        case apps
        case workspace
        case layout
        case sidebarExpanded
        case autoHideOthers
        case parkInsteadOfHide
        case stripAlwaysOnTop
        case notificationsEnabled
        case notificationSound
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        didAddWorkspaceTools = try container.decodeIfPresent(Bool.self, forKey: .didAddWorkspaceTools) ?? false
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? StageConfig.currentSchema
        let decodedApps = try container.decodeIfPresent([ManagedApp].self, forKey: .apps) ?? []
        apps = AppListEditor.normalized(decodedApps)
        workspace = try container.decodeIfPresent(Rect.self, forKey: .workspace) ?? StageConfig.factoryWorkspace
        layout = try container.decodeIfPresent(DockLayout.self, forKey: .layout) ?? .leftSidebar
        sidebarExpanded = try container.decodeIfPresent(Bool.self, forKey: .sidebarExpanded) ?? true
        autoHideOthers = try container.decodeIfPresent(Bool.self, forKey: .autoHideOthers) ?? true
        parkInsteadOfHide = try container.decodeIfPresent(Bool.self, forKey: .parkInsteadOfHide) ?? false
        stripAlwaysOnTop = try container.decodeIfPresent(Bool.self, forKey: .stripAlwaysOnTop) ?? true
        notificationsEnabled = try container.decodeIfPresent(Bool.self, forKey: .notificationsEnabled) ?? true
        notificationSound = try container.decodeIfPresent(Bool.self, forKey: .notificationSound) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(didAddWorkspaceTools, forKey: .didAddWorkspaceTools)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(apps, forKey: .apps)
        try container.encode(workspace, forKey: .workspace)
        try container.encode(layout, forKey: .layout)
        try container.encode(sidebarExpanded, forKey: .sidebarExpanded)
        try container.encode(autoHideOthers, forKey: .autoHideOthers)
        try container.encode(parkInsteadOfHide, forKey: .parkInsteadOfHide)
        try container.encode(stripAlwaysOnTop, forKey: .stripAlwaysOnTop)
        try container.encode(notificationsEnabled, forKey: .notificationsEnabled)
        try container.encode(notificationSound, forKey: .notificationSound)
    }
}

public enum AppLifecycle: String, Codable, Equatable, Sendable {
    case notRunning
    case launching
    case ready
    case background
    case noWindow

    public var localizedTitle: String {
        switch self {
        case .notRunning: return "未启动"
        case .launching: return "启动中"
        case .ready: return "运行中（已就绪）"
        case .background: return "后台运行"
        case .noWindow: return "无窗口"
        }
    }
}

public enum ActivitySignal: String, Codable, Equatable, Sendable {
    case idle
    case active
    case recentActivity

    public var localizedTitle: String {
        switch self {
        case .idle: return "空闲"
        case .active: return "活跃中"
        case .recentActivity: return "刚有动态"
        }
    }
}

public struct ProcessObservation: Equatable, Sendable {
    public var isRunning: Bool
    public var pid: Int32?
    public var hasStandardWindow: Bool
    public var isHidden: Bool
    public var isFrontmost: Bool
    public var windowTitle: String?
    public var cpuPercent: Double
    public var memoryMB: Double
    public var uptimeSeconds: TimeInterval?
    public var dockBadge: String?
    public var bundleExists: Bool
    /// Descendants under the app's root process. Hidden and parked apps are included.
    public var childCount: Int
    /// Helper, renderer, or tool processes in that tree that are actually using CPU.
    public var activeWorkerCount: Int
    /// Accessibility reported AXProgressIndicator or AXBusy. Best-effort.
    public var hasBusyIndicator: Bool
    /// Focused window is a sheet or dialog. Best-effort, only when Accessibility is trusted.
    public var hasReviewPrompt: Bool
    /// Fresh optional drop-in from `status/<bundleId>.json`. Nil means use heuristics.
    public var statusDrop: AgentStatusDrop?
    /// Parsed local session/task signal. CPU spikes never set this.
    public var sessionActivity: SessionActivity
    public var sessionDetail: String?

    public init(
        isRunning: Bool,
        pid: Int32?,
        hasStandardWindow: Bool,
        isHidden: Bool,
        isFrontmost: Bool,
        windowTitle: String?,
        cpuPercent: Double,
        memoryMB: Double,
        uptimeSeconds: TimeInterval?,
        dockBadge: String?,
        bundleExists: Bool = true,
        childCount: Int = 0,
        activeWorkerCount: Int = 0,
        hasBusyIndicator: Bool = false,
        hasReviewPrompt: Bool = false,
        statusDrop: AgentStatusDrop? = nil,
        sessionActivity: SessionActivity = .quiet,
        sessionDetail: String? = nil
    ) {
        self.isRunning = isRunning
        self.pid = pid
        self.hasStandardWindow = hasStandardWindow
        self.isHidden = isHidden
        self.isFrontmost = isFrontmost
        self.windowTitle = windowTitle
        self.cpuPercent = cpuPercent
        self.memoryMB = memoryMB
        self.uptimeSeconds = uptimeSeconds
        self.dockBadge = dockBadge
        self.bundleExists = bundleExists
        self.childCount = childCount
        self.activeWorkerCount = activeWorkerCount
        self.hasBusyIndicator = hasBusyIndicator
        self.hasReviewPrompt = hasReviewPrompt
        self.statusDrop = statusDrop
        self.sessionActivity = sessionActivity
        self.sessionDetail = sessionDetail
    }

    public static let notRunning = ProcessObservation(
        isRunning: false,
        pid: nil,
        hasStandardWindow: false,
        isHidden: false,
        isFrontmost: false,
        windowTitle: nil,
        cpuPercent: 0,
        memoryMB: 0,
        uptimeSeconds: nil,
        dockBadge: nil,
        bundleExists: true
    )
}

public struct ActivityTrackerState: Equatable, Sendable {
    public var activity: ActivitySignal
    public var unread: Bool
    public var burstStartedAt: Date?
    public var previousTitle: String?
    public var previousBadge: String?
    public var acknowledgedBadge: String?
    public var hasBadgeBaseline: Bool
    public var lastFocusedAt: Date?
    public var lastSignalAt: Date?
    public var launchPendingSince: Date?
    /// Consecutive polls that looked like real work. One spike does not start a task.
    public var elevatedPolls: Int
    public var candidateBusySince: Date?
    public var taskStartedAt: Date?
    public var finishedTaskDuration: TimeInterval?
    /// User explicitly marked 等待审核.
    public var manualReview: Bool
    /// User marked 已读. Holds idle until a new confirmed task or a new status token.
    public var pinnedIdle: Bool
    public var acknowledgedStatusToken: String?

    public init(
        activity: ActivitySignal,
        unread: Bool,
        burstStartedAt: Date?,
        previousTitle: String?,
        previousBadge: String?,
        hasBadgeBaseline: Bool,
        lastFocusedAt: Date?,
        lastSignalAt: Date?,
        launchPendingSince: Date?,
        elevatedPolls: Int = 0,
        candidateBusySince: Date? = nil,
        taskStartedAt: Date? = nil,
        finishedTaskDuration: TimeInterval? = nil,
        manualReview: Bool = false,
        pinnedIdle: Bool = false,
        acknowledgedStatusToken: String? = nil,
        acknowledgedBadge: String? = nil
    ) {
        self.activity = activity
        self.unread = unread
        self.burstStartedAt = burstStartedAt
        self.previousTitle = previousTitle
        self.previousBadge = previousBadge
        self.acknowledgedBadge = acknowledgedBadge
        self.hasBadgeBaseline = hasBadgeBaseline
        self.lastFocusedAt = lastFocusedAt
        self.lastSignalAt = lastSignalAt
        self.launchPendingSince = launchPendingSince
        self.elevatedPolls = elevatedPolls
        self.candidateBusySince = candidateBusySince
        self.taskStartedAt = taskStartedAt
        self.finishedTaskDuration = finishedTaskDuration
        self.manualReview = manualReview
        self.pinnedIdle = pinnedIdle
        self.acknowledgedStatusToken = acknowledgedStatusToken
    }

    public static let initial = ActivityTrackerState(
        activity: .idle,
        unread: false,
        burstStartedAt: nil,
        previousTitle: nil,
        previousBadge: nil,
        hasBadgeBaseline: false,
        lastFocusedAt: nil,
        lastSignalAt: nil,
        launchPendingSince: nil
    )
}

public struct AppRuntimeSnapshot: Equatable, Identifiable, Sendable {
    public var id: UUID
    public var bundleIdentifier: String
    public var lifecycle: AppLifecycle
    public var activity: ActivitySignal
    public var unread: Bool
    public var windowTitle: String?
    public var cpuPercent: Double
    public var memoryMB: Double
    public var uptimeSeconds: TimeInterval?
    public var dockBadge: String?
    public var lastFocusedAt: Date?
    public var lastSignalAt: Date?
    public var pid: Int32?
    public var bundleExists: Bool
    public var childCount: Int
    public var activeWorkerCount: Int
    public var hasBusyIndicator: Bool
    public var taskStartedAt: Date?
    public var finishedTaskDuration: TimeInterval?
    public var workState: AgentWorkState
    public var stateReason: String
    /// False for managed apps that are not AI clients. Presence stays available for
    /// launching and snapping; task labels and fleet status counts ignore the snapshot.
    public var tracksWorkStatus: Bool

    public init(
        id: UUID,
        bundleIdentifier: String,
        lifecycle: AppLifecycle,
        activity: ActivitySignal,
        unread: Bool,
        windowTitle: String?,
        cpuPercent: Double,
        memoryMB: Double,
        uptimeSeconds: TimeInterval?,
        dockBadge: String?,
        lastFocusedAt: Date?,
        lastSignalAt: Date?,
        pid: Int32?,
        bundleExists: Bool,
        childCount: Int = 0,
        activeWorkerCount: Int = 0,
        hasBusyIndicator: Bool = false,
        taskStartedAt: Date? = nil,
        finishedTaskDuration: TimeInterval? = nil,
        workState: AgentWorkState = .idle,
        stateReason: String = "",
        tracksWorkStatus: Bool = true
    ) {
        self.id = id
        self.bundleIdentifier = bundleIdentifier
        self.lifecycle = lifecycle
        self.activity = activity
        self.unread = unread
        self.windowTitle = windowTitle
        self.cpuPercent = cpuPercent
        self.memoryMB = memoryMB
        self.uptimeSeconds = uptimeSeconds
        self.dockBadge = dockBadge
        self.lastFocusedAt = lastFocusedAt
        self.lastSignalAt = lastSignalAt
        self.pid = pid
        self.bundleExists = bundleExists
        self.childCount = childCount
        self.activeWorkerCount = activeWorkerCount
        self.hasBusyIndicator = hasBusyIndicator
        self.taskStartedAt = taskStartedAt
        self.finishedTaskDuration = finishedTaskDuration
        self.workState = workState
        self.stateReason = stateReason
        self.tracksWorkStatus = tracksWorkStatus
    }

    public func taskElapsed(at now: Date) -> TimeInterval? {
        guard activity == .active, let taskStartedAt else { return nil }
        return max(0, now.timeIntervalSince(taskStartedAt))
    }

    public var lastActiveAt: Date? {
        switch (lastSignalAt, lastFocusedAt) {
        case let (signal?, focused?):
            return max(signal, focused)
        case let (signal?, nil):
            return signal
        case let (nil, focused?):
            return focused
        case (nil, nil):
            return nil
        }
    }
}

public struct FleetSummary: Equatable, Sendable {
    public var total: Int
    public var running: Int
    public var busy: Int
    public var unread: Int
    public var totalMemoryMB: Double
    public var totalCPUPercent: Double
    public var backgroundBusy: Int
    public var justFinished: Int
    public var working: Int
    public var awaitingReview: Int
    public var idle: Int

    public init(
        total: Int,
        running: Int,
        busy: Int,
        unread: Int,
        totalMemoryMB: Double,
        backgroundBusy: Int = 0,
        justFinished: Int = 0,
        working: Int = 0,
        awaitingReview: Int = 0,
        idle: Int = 0,
        totalCPUPercent: Double = 0
    ) {
        self.total = total
        self.running = running
        self.busy = busy
        self.unread = unread
        self.totalMemoryMB = totalMemoryMB
        self.totalCPUPercent = totalCPUPercent
        self.backgroundBusy = backgroundBusy
        self.justFinished = justFinished
        self.working = working
        self.awaitingReview = awaitingReview
        self.idle = idle
    }
}

public struct SwitchPlan: Equatable, Sendable {
    public var shouldLaunch: Bool
    public var shouldActivate: Bool
    public var shouldSnap: Bool
    public var shouldHidePrevious: Bool
    public var shouldClearUnread: Bool
    public var deferHideUntilSnapped: Bool

    public init(
        shouldLaunch: Bool,
        shouldActivate: Bool,
        shouldSnap: Bool,
        shouldHidePrevious: Bool,
        shouldClearUnread: Bool,
        deferHideUntilSnapped: Bool
    ) {
        self.shouldLaunch = shouldLaunch
        self.shouldActivate = shouldActivate
        self.shouldSnap = shouldSnap
        self.shouldHidePrevious = shouldHidePrevious
        self.shouldClearUnread = shouldClearUnread
        self.deferHideUntilSnapped = deferHideUntilSnapped
    }
}

public struct LayoutFrames: Equatable, Sendable {
    public var strip: Rect
    public var workspace: Rect
    public var union: Rect

    public init(strip: Rect, workspace: Rect, union: Rect) {
        self.strip = strip
        self.workspace = workspace
        self.union = union
    }
}

public struct SplitFrames: Equatable, Sendable {
    public var primary: Rect
    public var secondary: Rect

    public init(primary: Rect, secondary: Rect) {
        self.primary = primary
        self.secondary = secondary
    }
}

public struct ProcessSample: Equatable, Sendable {
    public var pid: Int32
    public var cpuPercent: Double
    public var residentMemoryMB: Double
    public var uptime: TimeInterval?

    public init(pid: Int32, cpuPercent: Double, residentMemoryMB: Double, uptime: TimeInterval?) {
        self.pid = pid
        self.cpuPercent = cpuPercent
        self.residentMemoryMB = residentMemoryMB
        self.uptime = uptime
    }
}

public enum AppListError: Error, Equatable {
    case duplicateBundleIdentifier(String)
}

public enum ConfigError: Error, Equatable {
    case invalidFormat
    case ioFailure
}

public struct DecodeOutcome: Equatable {
    public var config: StageConfig
    public var migrated: Bool

    public init(config: StageConfig, migrated: Bool) {
        self.config = config
        self.migrated = migrated
    }
}

public enum LoadStatus: String, Equatable, Sendable {
    case loaded
    case missing
    case migrated
    case recoveredFromCorrupt
}

public struct LoadedConfig: Equatable {
    public var config: StageConfig
    public var status: LoadStatus
    public var backupURL: URL?

    public init(config: StageConfig, status: LoadStatus, backupURL: URL? = nil) {
        self.config = config
        self.status = status
        self.backupURL = backupURL
    }
}
