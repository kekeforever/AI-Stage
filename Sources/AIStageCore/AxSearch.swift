import Foundation

public struct AxNode: Equatable, Sendable {
    public var role: String
    public var title: String
    public var detail: String
    public var value: String
    public var enabled: Bool
    public var editable: Bool
    public var children: [AxNode]

    public init(
        role: String,
        title: String = "",
        detail: String = "",
        value: String = "",
        enabled: Bool = true,
        editable: Bool = false,
        children: [AxNode] = []
    ) {
        self.role = role
        self.title = title
        self.detail = detail
        self.value = value
        self.enabled = enabled
        self.editable = editable
        self.children = children
    }
}

public struct AxHit: Equatable, Sendable {
    public var role: String
    public var title: String
    public var detail: String
    public var value: String
    public var depth: Int
    public var enabled: Bool

    public init(role: String, title: String, detail: String, value: String, depth: Int, enabled: Bool) {
        self.role = role
        self.title = title
        self.detail = detail
        self.value = value
        self.depth = depth
        self.enabled = enabled
    }
}

public enum GuiWindowPlan: Equatable, Sendable {
    case useExisting
    case reopenThenWait
    case waiting
    case timedOut
}

public enum AxSearch {
    public static let maxDepth = 64
    public static let nodeBudget = 8000
    public static let inputRetryInterval: TimeInterval = 0.4
    public static let inputRetryWindow: TimeInterval = 8
    public static let confirmWait: TimeInterval = 5
    public static let reopenWait: TimeInterval = 5

    public static func labelMatches(title: String, detail: String, labels: [String]) -> Bool {
        if labels.isEmpty { return true }
        let haystack = "\(title)\n\(detail)"
        return labels.contains { haystack.localizedCaseInsensitiveContains($0) }
    }

    public static func shouldSkipMode(title: String, detail: String, skipWhenContains: String) -> Bool {
        let needle = skipWhenContains.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return false }
        return "\(title)\n\(detail)".localizedCaseInsensitiveContains(needle)
    }

    /// Dry-run should not press New Chat when this window is already a blank conversation.
    public static func alreadyEmptyNewChat(
        windowTitle: String,
        titleNeedle: String,
        inputValue: String?,
        foundInput: Bool,
        emptyUnreliable: Bool
    ) -> Bool {
        let needle = titleNeedle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !needle.isEmpty {
            guard windowTitle.localizedCaseInsensitiveContains(needle) else { return false }
            if emptyUnreliable || !foundInput { return true }
            return (inputValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard foundInput, !emptyUnreliable else { return false }
        return (inputValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Zero windows after unhide means the process is up but has no UI. Reopen once, then wait.
    public static func windowPlan(windowCount: Int, didReopen: Bool, elapsed: TimeInterval) -> GuiWindowPlan {
        if windowCount > 0 { return .useExisting }
        if !didReopen { return .reopenThenWait }
        if elapsed >= reopenWait { return .timedOut }
        return .waiting
    }

    /// Search each AXWindow on its own. A match at depth 31 from the window is kept.
    public static func find(in roots: [AxNode], role: String, labels: [String]) -> AxHit? {
        let windows = roots.flatMap { collectWindows($0) }
        let scopes = windows.isEmpty ? roots : windows
        for scope in scopes {
            var budget = nodeBudget
            if let hit = walk(scope, role: role, labels: labels, depth: 0, remaining: &budget) {
                return hit
            }
        }
        return nil
    }

    /// When no description matches, use the focused window's only editable field of that role.
    public static func onlyEditableInput(in roots: [AxNode], role: String) -> AxHit? {
        let windows = roots.flatMap { collectWindows($0) }
        guard let focused = windows.first ?? roots.first else { return nil }
        var budget = nodeBudget
        let hits = collect(focused, role: role, depth: 0, remaining: &budget).filter(\.enabled)
        return hits.count == 1 ? hits[0] : nil
    }

    public static func findInput(in roots: [AxNode], role: String, labels: [String]) -> AxHit? {
        if let labeled = find(in: roots, role: role, labels: labels) {
            return labeled
        }
        return onlyEditableInput(in: roots, role: role)
    }

    private static func collectWindows(_ node: AxNode) -> [AxNode] {
        if node.role == "AXWindow" { return [node] }
        return node.children.flatMap { collectWindows($0) }
    }

    private static func walk(
        _ node: AxNode,
        role: String,
        labels: [String],
        depth: Int,
        remaining: inout Int
    ) -> AxHit? {
        guard remaining > 0, depth <= maxDepth else { return nil }
        remaining -= 1
        if node.role == role && labelMatches(title: node.title, detail: node.detail, labels: labels) {
            return hit(node, depth: depth)
        }
        for child in node.children {
            if let found = walk(child, role: role, labels: labels, depth: depth + 1, remaining: &remaining) {
                return found
            }
        }
        return nil
    }

    private static func collect(_ node: AxNode, role: String, depth: Int, remaining: inout Int) -> [AxHit] {
        guard remaining > 0, depth <= maxDepth else { return [] }
        remaining -= 1
        var hits: [AxHit] = []
        if node.role == role && node.editable {
            hits.append(hit(node, depth: depth))
        }
        for child in node.children {
            hits.append(contentsOf: collect(child, role: role, depth: depth + 1, remaining: &remaining))
        }
        return hits
    }

    private static func hit(_ node: AxNode, depth: Int) -> AxHit {
        AxHit(
            role: node.role,
            title: node.title.isEmpty ? node.detail : node.title,
            detail: node.detail,
            value: node.value,
            depth: depth,
            enabled: node.enabled
        )
    }
}
