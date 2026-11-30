#if os(macOS)
import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import AIStageCore

/// Accessibility + window-server adapter. macOS cannot reparent foreign windows, so AI Stage
/// raises, hides, and writes AXPosition / AXSize to keep every managed app in one rectangle.
final class WindowBridge {
    var onFrameChanged: (() -> Void)?
    var onWindowCreated: ((pid_t) -> Void)?

    private var observer: AXObserver?
    private var observedPID: pid_t = 0
    private var runningByBundle: [String: [NSRunningApplication]] = [:]
    private var runningList: [NSRunningApplication] = []

    deinit {
        unwatch()
    }

    func isTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    func promptTrust() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    func openAccessibilitySettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility"
        ]
        for raw in candidates {
            guard let url = URL(string: raw) else { continue }
            if NSWorkspace.shared.open(url) { return }
        }
    }

    func refreshRunningApplications() {
        let list = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }
        runningList = list
        runningByBundle = Dictionary(grouping: list) { $0.bundleIdentifier ?? "" }
    }

    func runningApplication(for app: ManagedApp) -> NSRunningApplication? {
        if let match = runningByBundle[app.bundleIdentifier]?.first {
            return match
        }
        let wantedPath = URL(fileURLWithPath: app.path).standardizedFileURL.path
        return runningList.first { running in
            running.bundleURL?.standardizedFileURL.path == wantedPath
        }
    }

    /// Process presence only. No Accessibility and no window-server scan, so startup status cannot block.
    func presenceObservation(for app: ManagedApp) -> ProcessObservation {
        let exists = FileManager.default.fileExists(atPath: app.path)
        guard let running = runningApplication(for: app) else {
            var stopped = ProcessObservation.notRunning
            stopped.bundleExists = exists
            return stopped
        }
        let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier == running.processIdentifier
        return ProcessObservation(
            isRunning: true,
            pid: running.processIdentifier,
            hasStandardWindow: true,
            isHidden: running.isHidden,
            isFrontmost: frontmost && !running.isHidden,
            windowTitle: nil,
            cpuPercent: 0,
            memoryMB: 0,
            uptimeSeconds: nil,
            dockBadge: nil,
            bundleExists: exists
        )
    }

    /// Unhide, ask macOS to reopen the main window, then activate. Works without Accessibility.
    func reveal(_ app: ManagedApp, completion: @escaping (NSRunningApplication?) -> Void) {
        let url = URL(fileURLWithPath: app.path)
        guard FileManager.default.fileExists(atPath: url.path) else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        if let running = runningApplication(for: app) {
            if running.isHidden {
                running.unhide()
            }
            unminimize(pid: running.processIdentifier)
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { running, _ in
            DispatchQueue.main.async {
                if let running {
                    _ = running.activate(from: .current, options: [.activateAllWindows])
                }
                completion(running)
            }
        }
    }

    func launch(_ app: ManagedApp, completion: @escaping (Bool) -> Void) {
        reveal(app) { completion($0 != nil) }
    }

    func activate(_ running: NSRunningApplication) {
        if running.isHidden {
            running.unhide()
        }
        unminimize(pid: running.processIdentifier)
        _ = running.activate(from: .current, options: [.activateAllWindows])
    }

    func unminimize(pid: pid_t) {
        guard isTrusted(), let window = preferredWindow(pid: pid) else { return }
        _ = AXUIElementSetAttributeValue(window, "AXMinimized" as CFString, kCFBooleanFalse)
        _ = AXUIElementPerformAction(window, "AXRaise" as CFString)
    }

    func hide(_ running: NSRunningApplication) {
        running.hide()
    }

    func unhide(_ running: NSRunningApplication) {
        running.unhide()
    }

    func terminate(_ running: NSRunningApplication) {
        _ = running.terminate()
    }

    /// Title only, and only for the frontmost app. Hidden apps keep the process-based status.
    func decorateFrontmostTitle(_ observation: ProcessObservation) -> ProcessObservation {
        guard isTrusted(), observation.isRunning, observation.isFrontmost, let pid = observation.pid else {
            return observation
        }
        var copy = observation
        if let title = windowTitle(pid: pid) {
            copy.windowTitle = title
        }
        return copy
    }

    /// One focused-window attribute read. Also reports whether any standard window exists.
    func reviewHint(pid: pid_t) -> (title: String?, prompt: Bool, busy: Bool, hasWindow: Bool) {
        guard isTrusted() else { return (nil, false, false, true) }
        let application = AXUIElementCreateApplication(pid)
        let focused = axElement(copy(application, "AXFocusedWindow"))
        let window = focused ?? preferredWindow(pid: pid)
        guard let window else {
            let hasCGWindow = !listedWindows(pid: pid).isEmpty
            return (nil, false, false, hasCGWindow)
        }
        let role = stringAttribute(window, "AXRole") ?? ""
        let subrole = stringAttribute(window, "AXSubrole") ?? ""
        let prompt = role == "AXSheet" || role == "AXDialog" || subrole == "AXDialog" || subrole == "AXSystemDialog"
        let title = cleaned(stringAttribute(window, "AXTitle"))
        return (title, prompt, looksBusy(window, role: role), true)
    }

    /// At most two levels and 24 nodes. Looks for a progress indicator or a Stop control.
    private func looksBusy(_ window: AXUIElement, role: String) -> Bool {
        if role == "AXProgressIndicator" || role == "AXBusyIndicator" { return true }
        var remaining = 24
        func walk(_ element: AXUIElement, depth: Int) -> Bool {
            if remaining <= 0 || depth > 2 { return false }
            remaining -= 1
            let nodeRole = stringAttribute(element, "AXRole") ?? ""
            if nodeRole == "AXProgressIndicator" || nodeRole == "AXBusyIndicator" { return true }
            let label = (stringAttribute(element, "AXTitle") ?? stringAttribute(element, "AXDescription") ?? "").lowercased()
            if label == "stop" || label == "cancel" || label.contains("停止") { return true }
            guard depth < 2, let children = copy(element, "AXChildren") as? [AXUIElement] else { return false }
            for child in children.prefix(6) where walk(child, depth: depth + 1) {
                return true
            }
            return false
        }
        return walk(window, depth: 0)
    }

    @discardableResult
    func snap(pid: pid_t, to quartz: Rect, raise: Bool = true) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        guard let window = preferredWindow(pid: pid) else { return false }
        _ = AXUIElementSetAttributeValue(window, "AXMinimized" as CFString, kCFBooleanFalse)
        _ = AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, kCFBooleanFalse)
        let frame = CGRect(x: quartz.x, y: quartz.y, width: quartz.width, height: quartz.height)
        // Size, then position, then size again. Electron windows ignore a position
        // written before the size, and a size written at the old origin clamps itself.
        writeAttribute(window, "AXSize", size: frame.size)
        writeAttribute(window, "AXPosition", point: frame.origin)
        writeAttribute(window, "AXSize", size: frame.size)
        if raise {
            _ = AXUIElementSetAttributeValue(window, "AXMain" as CFString, kCFBooleanTrue)
            _ = AXUIElementPerformAction(window, "AXRaise" as CFString)
        }
        guard let actual = readFrame(window) else { return true }
        return abs(actual.origin.x - frame.origin.x) < 12 && abs(actual.origin.y - frame.origin.y) < 12
    }

    @discardableResult
    func park(pid: pid_t) -> Bool {
        guard let window = preferredWindow(pid: pid), let current = readFrame(window) else { return false }
        var parked = current
        parked.origin.x = -16_000
        writeFrame(window, parked)
        return true
    }

    func currentFrame(pid: pid_t) -> Rect? {
        if let window = preferredWindow(pid: pid), let frame = readFrame(window) {
            return Rect(x: frame.origin.x, y: frame.origin.y, width: frame.width, height: frame.height)
        }
        guard let listed = listedWindows(pid: pid).first else { return nil }
        return Rect(
            x: listed.frame.origin.x,
            y: listed.frame.origin.y,
            width: listed.frame.width,
            height: listed.frame.height
        )
    }

    func watch(pid: pid_t, forceRefreshWindows: Bool = false) {
        if !forceRefreshWindows, pid == observedPID, observer != nil { return }
        unwatch()
        var created: AXObserver?
        let status = AXObserverCreate(pid, axNotificationCallback, &created)
        guard status == .success, let created else { return }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let application = AXUIElementCreateApplication(pid)
        let appNotes = ["AXWindowCreated", "AXFocusedWindowChanged", "AXMainWindowChanged", "AXTitleChanged"]
        for note in appNotes {
            AXObserverAddNotification(created, application, note as CFString, refcon)
        }
        for window in windowElements(pid: pid) {
            AXObserverAddNotification(created, window, "AXMoved" as CFString, refcon)
            AXObserverAddNotification(created, window, "AXResized" as CFString, refcon)
            AXObserverAddNotification(created, window, "AXTitleChanged" as CFString, refcon)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .commonModes)
        observer = created
        observedPID = pid
    }

    func unwatch() {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observer = nil
        observedPID = 0
    }

    fileprivate func handleAXEvent(notification: String) {
        let pid = observedPID
        guard pid > 0 else { return }
        if notification == "AXWindowCreated" {
            // Re-register window-level move/resize observers so newly created Electron windows are tracked
            watch(pid: pid, forceRefreshWindows: true)
            onWindowCreated?(pid)
        } else {
            onFrameChanged?()
        }
    }

    func dockBadgesByTitle() -> [String: String] {
        guard isTrusted(),
              let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
        else { return [:] }
        let application = AXUIElementCreateApplication(dock.processIdentifier)
        var found: [String: String] = [:]
        var remaining = 700
        func walk(_ element: AXUIElement, depth: Int) {
            if remaining <= 0 || depth > 6 { return }
            remaining -= 1
            let title = stringAttribute(element, "AXTitle") ?? stringAttribute(element, "AXDescription")
            if let title, let badge = StatusEngine.normalizedBadge(stringAttribute(element, "AXStatusLabel")) {
                found[title] = badge
            }
            guard let children = copy(element, "AXChildren") as? [AXUIElement] else { return }
            for child in children {
                walk(child, depth: depth + 1)
            }
        }
        walk(application, depth: 0)
        return found
    }

    func primaryHeight() -> Double {
        let screen = NSScreen.screens.first { $0.frame.origin == .zero } ?? NSScreen.main ?? NSScreen.screens.first
        return Double(screen?.frame.height ?? 900)
    }

    func mainVisibleQuartz() -> Rect {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            return Rect(x: 0, y: 0, width: 1440, height: 900)
        }
        return quartzVisibleFrame(of: screen)
    }

    func visibleFrame(containing workspace: Rect) -> Rect {
        let frames = NSScreen.screens.map { quartzVisibleFrame(of: $0) }
        if let match = frames.first(where: { frame in
            workspace.centerX >= frame.x && workspace.centerX <= frame.maxX
                && workspace.centerY >= frame.y && workspace.centerY <= frame.maxY
        }) {
            return match
        }
        return frames.first ?? mainVisibleQuartz()
    }

    func fittedWorkspace(layout: DockLayout, expanded: Bool) -> Rect {
        WorkspaceGeometry.fittedDefault(
            on: mainVisibleQuartz(),
            layout: layout,
            sidebarExpanded: expanded
        )
    }

    private func quartzVisibleFrame(of screen: NSScreen) -> Rect {
        let visible = screen.visibleFrame
        let rect = Rect(x: visible.origin.x, y: visible.origin.y, width: visible.width, height: visible.height)
        return ScreenMapping(primaryHeight: primaryHeight()).appKitToQuartz(rect)
    }

    private struct ListedWindow {
        var frame: CGRect
        var title: String
    }

    private func listedWindows(pid: pid_t) -> [ListedWindow] {
        guard let info = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return [] }
        return info.compactMap { item in
            guard intValue(item[kCGWindowOwnerPID as String]) == Int(pid) else { return nil }
            guard intValue(item[kCGWindowLayer as String]) ?? 0 == 0 else { return nil }
            guard let bounds = item[kCGWindowBounds as String] as? [String: Any],
                  let frame = cgRect(bounds) else { return nil }
            guard frame.width >= 240, frame.height >= 160 else { return nil }
            let alpha = doubleValue(item[kCGWindowAlpha as String]) ?? 1
            guard alpha > 0.01 else { return nil }
            let title = item[kCGWindowName as String] as? String ?? ""
            return ListedWindow(frame: frame, title: title)
        }
        .sorted { ($0.frame.width * $0.frame.height) > ($1.frame.width * $1.frame.height) }
    }

    private func windowElements(pid: pid_t) -> [AXUIElement] {
        let application = AXUIElementCreateApplication(pid)
        return copy(application, "AXWindows") as? [AXUIElement] ?? []
    }

    private func preferredWindow(pid: pid_t) -> AXUIElement? {
        let windows = windowElements(pid: pid)
        if let main = windows.first(where: { boolAttribute($0, "AXMain") }) {
            let frame = readFrame(main)
            if let frame, frame.width >= 200, frame.height >= 120 { return main }
        }
        return windows.max { lhs, rhs in
            area(readFrame(lhs)) < area(readFrame(rhs))
        }
    }

    private func windowTitle(pid: pid_t) -> String? {
        guard let window = preferredWindow(pid: pid) else { return nil }
        return cleaned(stringAttribute(window, "AXTitle"))
    }

    private func writeFrame(_ window: AXUIElement, _ frame: CGRect) {
        writeAttribute(window, "AXSize", size: frame.size)
        writeAttribute(window, "AXPosition", point: frame.origin)
        writeAttribute(window, "AXSize", size: frame.size)
    }

    private func writeAttribute(_ window: AXUIElement, _ attribute: String, size: CGSize) {
        var size = size
        guard let value = AXValueCreate(.cgSize, &size) else { return }
        _ = AXUIElementSetAttributeValue(window, attribute as CFString, value)
    }

    private func writeAttribute(_ window: AXUIElement, _ attribute: String, point: CGPoint) {
        var point = point
        guard let value = AXValueCreate(.cgPoint, &point) else { return }
        _ = AXUIElementSetAttributeValue(window, attribute as CFString, value)
    }

    private func readFrame(_ window: AXUIElement) -> CGRect? {
        guard let origin = pointAttribute(window, "AXPosition"),
              let size = sizeAttribute(window, "AXSize"),
              size.width > 1, size.height > 1 else { return nil }
        return CGRect(origin: origin, size: size)
    }

    private func axElement(_ raw: CFTypeRef?) -> AXUIElement? {
        guard let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }

    private func copy(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard error == .success else { return nil }
        return value
    }

    private func stringAttribute(_ element: AXUIElement, _ attribute: String) -> String? {
        guard let raw = copy(element, attribute) else { return nil }
        if let text = raw as? String { return text }
        return nil
    }

    private func boolAttribute(_ element: AXUIElement, _ attribute: String) -> Bool {
        guard let raw = copy(element, attribute) else { return false }
        if let value = raw as? Bool { return value }
        if let number = raw as? NSNumber { return number.boolValue }
        return false
    }

    private func pointAttribute(_ element: AXUIElement, _ attribute: String) -> CGPoint? {
        guard let raw = copy(element, attribute), CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        guard AXValueGetValue(raw as! AXValue, .cgPoint, &point) else { return nil }
        return point
    }

    private func sizeAttribute(_ element: AXUIElement, _ attribute: String) -> CGSize? {
        guard let raw = copy(element, attribute), CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var size = CGSize.zero
        guard AXValueGetValue(raw as! AXValue, .cgSize, &size) else { return nil }
        return size
    }

    private func area(_ frame: CGRect?) -> CGFloat {
        guard let frame else { return 0 }
        return frame.width * frame.height
    }

    private func cleaned(_ title: String?) -> String? {
        guard let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
        return title
    }

    private func cgRect(_ dictionary: [String: Any]) -> CGRect? {
        guard let x = doubleValue(dictionary["X"]),
              let y = doubleValue(dictionary["Y"]),
              let width = doubleValue(dictionary["Width"]),
              let height = doubleValue(dictionary["Height"]) else { return nil }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private func intValue(_ value: Any?) -> Int? {
        switch value {
        case let number as Int: return number
        case let number as Int32: return Int(number)
        case let number as NSNumber: return number.intValue
        default: return nil
        }
    }

    private func doubleValue(_ value: Any?) -> Double? {
        switch value {
        case let number as Double: return number
        case let number as CGFloat: return Double(number)
        case let number as Int: return Double(number)
        case let number as NSNumber: return number.doubleValue
        default: return nil
        }
    }
}

private func axNotificationCallback(
    _ observer: AXObserver,
    _ element: AXUIElement,
    _ notification: CFString,
    _ refcon: UnsafeMutableRawPointer?
) {
    guard let refcon else { return }
    let name = notification as String
    let bridge = Unmanaged<WindowBridge>.fromOpaque(refcon).takeUnretainedValue()
    DispatchQueue.main.async { [weak bridge] in
        bridge?.handleAXEvent(notification: name)
    }
}
#endif
