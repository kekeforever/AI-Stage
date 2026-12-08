#if os(macOS)
import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import AIStageCore

struct AxMatch {
    var role: String
    var title: String
    var detail: String
    var value: String
    var enabled: Bool
    var depth: Int
    var element: AXUIElement
}

enum AxTree {
    static func application(pid: pid_t) -> AXUIElement {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(application, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(application, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        return application
    }

    static func find(in root: AXUIElement, role: String, label: String) -> AxMatch? {
        find(in: root, role: role, labels: label.isEmpty ? [] : [label])
    }

    static func find(in root: AXUIElement, role: String, labels: [String]) -> AxMatch? {
        var remaining = AxSearch.nodeBudget
        func walk(_ element: AXUIElement, depth: Int) -> AxMatch? {
            if remaining <= 0 || depth > AxSearch.maxDepth { return nil }
            remaining -= 1
            let nodeRole = string(element, "AXRole") ?? ""
            let title = string(element, "AXTitle") ?? ""
            let detail = string(element, "AXDescription") ?? ""
            let value = string(element, "AXValue") ?? ""
            if nodeRole == role && AxSearch.labelMatches(title: title, detail: detail, labels: labels) {
                return AxMatch(
                    role: nodeRole,
                    title: title.isEmpty ? detail : title,
                    detail: detail,
                    value: value,
                    enabled: bool(element, "AXEnabled"),
                    depth: depth,
                    element: element
                )
            }
            for child in children(element) {
                if let found = walk(child, depth: depth + 1) { return found }
            }
            return nil
        }
        return walk(root, depth: 0)
    }

    /// Look inside each window, then fall back to the only editable field of that role.
    static func findInput(in application: AXUIElement, role: String, labels: [String]) -> AxMatch? {
        let scopes = windows(in: application)
        let roots = scopes.isEmpty ? [application] : scopes
        for window in roots {
            if let found = find(in: window, role: role, labels: labels) {
                return found
            }
        }
        let focused = focusedWindow(in: application) ?? scopes.first ?? application
        let matches = collect(in: focused, role: role).filter(\.enabled)
        return matches.count == 1 ? matches[0] : nil
    }

    static func findButton(in root: AXUIElement, labels: [String]) -> AxMatch? {
        let windows = windows(in: root)
        let scopes = windows.isEmpty ? [root] : windows
        for window in scopes {
            if let found = find(in: window, role: "AXButton", labels: labels) {
                return found
            }
        }
        return find(in: root, role: "AXButton", labels: labels)
    }

    static func focusedWindow(in application: AXUIElement) -> AXUIElement? {
        guard let raw = copy(application, "AXFocusedWindow") else { return nil }
        guard CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }

    /// Last few static texts, skipping the input label. Used only after an orchestrator send.
    static func tailText(in root: AXUIElement, excluding label: String) -> String {
        var lines: [String] = []
        var remaining = AxSearch.nodeBudget
        func walk(_ element: AXUIElement, depth: Int) {
            if remaining <= 0 || depth > AxSearch.maxDepth || lines.count > 48 { return }
            remaining -= 1
            let role = string(element, "AXRole") ?? ""
            if role == "AXStaticText" {
                let value = (string(element, "AXValue") ?? string(element, "AXDescription") ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if value.count > 1 && !value.localizedCaseInsensitiveContains(label) {
                    lines.append(value)
                }
            }
            for child in children(element) {
                walk(child, depth: depth + 1)
            }
        }
        walk(root, depth: 0)
        return String(lines.suffix(8).joined(separator: "\n").prefix(4000))
    }

    static func focus(_ element: AXUIElement) {
        AXUIElementSetAttributeValue(element, "AXFocused" as CFString, kCFBooleanTrue)
    }

    static func press(_ element: AXUIElement) {
        AXUIElementPerformAction(element, "AXPress" as CFString)
    }

    static func setValue(_ element: AXUIElement, _ text: String) -> Bool {
        AXUIElementSetAttributeValue(element, "AXValue" as CFString, text as CFString) == .success
    }

    static func windows(in application: AXUIElement) -> [AXUIElement] {
        copy(application, "AXWindows") as? [AXUIElement] ?? []
    }

    static func windowTitle(in application: AXUIElement) -> String {
        for window in windows(in: application) {
            if let title = string(window, "AXTitle"), !title.isEmpty { return title }
        }
        return ""
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        guard let raw = copy(element, attribute) else { return nil }
        return raw as? String
    }

    static func bool(_ element: AXUIElement, _ attribute: String) -> Bool {
        guard let raw = copy(element, attribute) else { return false }
        if let value = raw as? Bool { return value }
        if let number = raw as? NSNumber { return number.boolValue }
        return false
    }

    private static func collect(in root: AXUIElement, role: String) -> [AxMatch] {
        var remaining = AxSearch.nodeBudget
        var found: [AxMatch] = []
        func walk(_ element: AXUIElement, depth: Int) {
            if remaining <= 0 || depth > AxSearch.maxDepth { return }
            remaining -= 1
            let nodeRole = string(element, "AXRole") ?? ""
            if nodeRole == role {
                let title = string(element, "AXTitle") ?? ""
                let detail = string(element, "AXDescription") ?? ""
                found.append(AxMatch(
                    role: nodeRole,
                    title: title.isEmpty ? detail : title,
                    detail: detail,
                    value: string(element, "AXValue") ?? "",
                    enabled: bool(element, "AXEnabled"),
                    depth: depth,
                    element: element
                ))
            }
            for child in children(element) {
                walk(child, depth: depth + 1)
            }
        }
        walk(root, depth: 0)
        return found
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        copy(element, "AXChildren") as? [AXUIElement] ?? []
    }

    private static func copy(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard error == .success else { return nil }
        return value
    }
}

enum Keystroke {
    static let vKey: CGKeyCode = 0x09
    static let returnKey: CGKeyCode = 0x24

    static func post(_ key: CGKeyCode, flags: CGEventFlags = []) {
        let source = CGEventSource(stateID: .hidSystemState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true)
        down?.flags = flags
        let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false)
        up?.flags = flags
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }
}

/// Clipboard helpers. The caller waits off the main thread between `replaceWith` and `inserted`,
/// then always calls `restore` so the previous clipboard comes back.
enum ClipboardPaste {
    static func replaceWith(_ text: String) -> [NSPasteboardItem] {
        let pasteboard = NSPasteboard.general
        let backup = capture(pasteboard)
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        return backup
    }

    static func inserted(_ text: String, in element: AXUIElement) -> Bool {
        let value = AxTree.string(element, "AXValue") ?? ""
        let probe = String(text.prefix(32))
        return !probe.isEmpty && value.contains(probe)
    }

    static func restore(_ items: [NSPasteboardItem]) {
        restore(items, to: NSPasteboard.general)
    }

    private static func capture(_ pasteboard: NSPasteboard) -> [NSPasteboardItem] {
        guard let items = pasteboard.pasteboardItems else { return [] }
        return items.map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) {
                    copy.setData(data, forType: type)
                }
            }
            return copy
        }
    }

    private static func restore(_ items: [NSPasteboardItem], to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        if !items.isEmpty {
            pasteboard.writeObjects(items)
        }
    }
}
#endif
