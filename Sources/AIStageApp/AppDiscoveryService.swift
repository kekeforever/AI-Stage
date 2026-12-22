#if os(macOS)
import Foundation
import AIStageCore

/// Scans standard macOS application folders to discover installed AI tools and coding assistants.
enum AppDiscoveryService {
    static func scanInstalledApps(excluding existingApps: [ManagedApp]) -> [ManagedApp] {
        let existingBundles = Set(existingApps.map(\.bundleIdentifier))
        let existingPaths = Set(existingApps.map { URL(fileURLWithPath: $0.path).standardizedFileURL.path })
        let roots: [URL] = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        ]

        var discovered: [ManagedApp] = []
        var seenBundles = existingBundles

        for root in roots {
            guard let urls = try? FileManager.default.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { continue }

            for url in urls where url.pathExtension.lowercased() == "app" {
                let normalizedPath = url.standardizedFileURL.path
                if existingPaths.contains(normalizedPath) { continue }
                guard let bundle = Bundle(url: url),
                      let bundleID = bundle.bundleIdentifier,
                      !bundleID.isEmpty,
                      bundleID != "com.lieast.aistage",
                      !seenBundles.contains(bundleID)
                else { continue }

                let fileName = url.lastPathComponent
                let tool = BuiltinCatalog.workspaceTool(for: bundleID)
                guard tool != nil || BuiltinCatalog.isKnownAIApp(bundleIdentifier: bundleID, fileName: fileName) else {
                    continue
                }

                let displayName = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                    ?? url.deletingPathExtension().lastPathComponent

                seenBundles.insert(bundleID)
                discovered.append(
                    ManagedApp(
                        id: UUID(),
                        displayName: tool?.displayName ?? displayName,
                        bundleIdentifier: bundleID,
                        path: url.path,
                        order: existingApps.count + discovered.count
                    )
                )
            }
        }

        return discovered.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }
}
#endif
