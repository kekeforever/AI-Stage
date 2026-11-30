import Foundation
import Testing
import AIStageCore

func expectClose(
    _ actual: Double,
    _ expected: Double,
    tolerance: Double = 0.001,
    sourceLocation: SourceLocation = #_sourceLocation
) {
    #expect(abs(actual - expected) <= tolerance, "Expected \(expected), got \(actual)", sourceLocation: sourceLocation)
}

func expectRect(
    _ actual: Rect,
    _ expected: Rect,
    sourceLocation: SourceLocation = #_sourceLocation
) {
    expectClose(actual.x, expected.x, sourceLocation: sourceLocation)
    expectClose(actual.y, expected.y, sourceLocation: sourceLocation)
    expectClose(actual.width, expected.width, sourceLocation: sourceLocation)
    expectClose(actual.height, expected.height, sourceLocation: sourceLocation)
}

func makeObservation(
    running: Bool = true,
    pid: Int32? = 42,
    window: Bool = true,
    hidden: Bool = false,
    front: Bool = false,
    title: String? = nil,
    cpu: Double = 0,
    memory: Double = 128,
    uptime: TimeInterval? = 30,
    badge: String? = nil,
    exists: Bool = true,
    children: Int = 0,
    workers: Int = 0,
    busyIndicator: Bool = false,
    reviewPrompt: Bool = false,
    statusDrop: AgentStatusDrop? = nil,
    session: SessionActivity = .quiet,
    sessionDetail: String? = nil
) -> ProcessObservation {
    ProcessObservation(
        isRunning: running,
        pid: running ? pid : nil,
        hasStandardWindow: window,
        isHidden: hidden,
        isFrontmost: front,
        windowTitle: title,
        cpuPercent: cpu,
        memoryMB: memory,
        uptimeSeconds: uptime,
        dockBadge: badge,
        bundleExists: exists,
        childCount: children,
        activeWorkerCount: workers,
        hasBusyIndicator: busyIndicator,
        hasReviewPrompt: reviewPrompt,
        statusDrop: statusDrop,
        sessionActivity: session,
        sessionDetail: sessionDetail
    )
}

func makeApp(name: String = "ChatGPT", bundle: String = "com.openai.codex", order: Int = 0) -> ManagedApp {
    ManagedApp(
        id: UUID(),
        displayName: name,
        bundleIdentifier: bundle,
        path: "/Applications/\(name).app",
        order: order
    )
}

func temporaryFolder() -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("aistage-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
