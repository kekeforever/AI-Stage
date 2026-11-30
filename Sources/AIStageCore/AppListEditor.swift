import Foundation

public enum AppListEditor {
    /// Sort by the stored order, then rewrite `order` so it matches array position.
    public static func normalized(_ apps: [ManagedApp]) -> [ManagedApp] {
        reindexed(apps.sorted { lhs, rhs in
            if lhs.order == rhs.order { return lhs.displayName < rhs.displayName }
            return lhs.order < rhs.order
        })
    }

    /// Keep the current array order and make `order` match each index.
    public static func reindexed(_ apps: [ManagedApp]) -> [ManagedApp] {
        apps.enumerated().map { index, app in
            var copy = app
            copy.order = index
            return copy
        }
    }

    public static func adding(_ app: ManagedApp, to apps: [ManagedApp]) -> Result<[ManagedApp], AppListError> {
        if apps.contains(where: { $0.bundleIdentifier == app.bundleIdentifier }) {
            return .failure(.duplicateBundleIdentifier(app.bundleIdentifier))
        }
        var next = normalized(apps)
        var inserted = app
        inserted.order = next.count
        next.append(inserted)
        return .success(reindexed(next))
    }

    public static func removing(id: UUID, from apps: [ManagedApp]) -> [ManagedApp] {
        reindexed(normalized(apps).filter { $0.id != id })
    }

    public static func moving(id: UUID, by offset: Int, in apps: [ManagedApp]) -> [ManagedApp] {
        var ordered = normalized(apps)
        guard let index = ordered.firstIndex(where: { $0.id == id }) else { return ordered }
        let target = index + offset
        guard ordered.indices.contains(target) else { return ordered }
        let item = ordered.remove(at: index)
        ordered.insert(item, at: target)
        return reindexed(ordered)
    }

    /// Sidebar slots 0...8 map to ⌥1...⌥9. ⌥0 is reserved for the overview.
    public static func shortcutNumber(for order: Int) -> Int? {
        guard (0..<9).contains(order) else { return nil }
        return order + 1
    }

    public static func shortcutLabel(for order: Int) -> String? {
        guard let number = shortcutNumber(for: order) else { return nil }
        return "⌥\(number)"
    }

    public static func app(forShortcut number: Int, in apps: [ManagedApp]) -> ManagedApp? {
        guard (1...9).contains(number) else { return nil }
        return normalized(apps).first { $0.order == number - 1 }
    }
}
