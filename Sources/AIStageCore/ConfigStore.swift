import Foundation

public enum ConfigStore {
    public static func directoryURL(home: URL) -> URL {
        home
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("AIStage", isDirectory: true)
    }

    public static func fileURL(home: URL) -> URL {
        directoryURL(home: home).appendingPathComponent("config.json")
    }

    public static func encode(_ config: StageConfig) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var normalized = config
        normalized.schemaVersion = StageConfig.currentSchema
        normalized.apps = AppListEditor.normalized(config.apps)
        return try encoder.encode(normalized)
    }

    public static func decode(_ data: Data) throws -> DecodeOutcome {
        let object = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        guard let json = object as? [String: Any] else {
            throw ConfigError.invalidFormat
        }
        if json["apps"] == nil && (json["applications"] != nil || json["frame"] != nil) {
            return DecodeOutcome(config: try migrateLegacy(json), migrated: true)
        }
        guard json["apps"] != nil || json["schemaVersion"] != nil else {
            throw ConfigError.invalidFormat
        }
        let decoder = JSONDecoder()
        var config = try decoder.decode(StageConfig.self, from: data)
        let version = intValue(json["schemaVersion"]) ?? 1
        config.schemaVersion = StageConfig.currentSchema
        config.apps = AppListEditor.normalized(config.apps)
        return DecodeOutcome(config: config, migrated: version < StageConfig.currentSchema)
    }

    public static func load(from url: URL, fileManager: FileManager = .default) -> LoadedConfig {
        guard fileManager.fileExists(atPath: url.path) else {
            return LoadedConfig(config: .factory(), status: .missing)
        }
        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
            let backup = backupCorruptFile(at: url, fileManager: fileManager)
            return LoadedConfig(config: .factory(), status: .recoveredFromCorrupt, backupURL: backup)
        }
        do {
            let outcome = try decode(data)
            return LoadedConfig(
                config: outcome.config,
                status: outcome.migrated ? .migrated : .loaded
            )
        } catch {
            let backup = backupCorruptFile(at: url, fileManager: fileManager)
            return LoadedConfig(config: .factory(), status: .recoveredFromCorrupt, backupURL: backup)
        }
    }

    @discardableResult
    public static func save(_ config: StageConfig, to url: URL, fileManager: FileManager = .default) throws -> URL {
        let directory = url.deletingLastPathComponent()
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try encode(config)
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            throw ConfigError.ioFailure
        }
    }

    static func migrateLegacy(_ json: [String: Any]) throws -> StageConfig {
        var config = StageConfig.factory()
        if let applications = arrayOfDictionaries(json["applications"]) {
            var mapped: [ManagedApp] = []
            for (index, item) in applications.enumerated() {
                let name = (item["name"] as? String) ?? (item["displayName"] as? String) ?? "未命名应用"
                let bundle = (item["bundleID"] as? String) ?? (item["bundleIdentifier"] as? String)
                let path = (item["appPath"] as? String) ?? (item["path"] as? String)
                guard let bundle, let path, !bundle.isEmpty, !path.isEmpty else { continue }
                mapped.append(
                    ManagedApp(
                        id: UUID(),
                        displayName: name,
                        bundleIdentifier: bundle,
                        path: path,
                        order: index
                    )
                )
            }
            if !mapped.isEmpty {
                config.apps = AppListEditor.normalized(mapped)
            }
        }
        if let frame = dictionary(json["frame"]) {
            config.workspace = Rect(
                x: number(frame["x"]) ?? config.workspace.x,
                y: number(frame["y"]) ?? config.workspace.y,
                width: number(frame["w"]) ?? number(frame["width"]) ?? config.workspace.width,
                height: number(frame["h"]) ?? number(frame["height"]) ?? config.workspace.height
            )
        }
        if let hide = boolValue(json["hideOthers"]) {
            config.autoHideOthers = hide
        }
        if let expanded = boolValue(json["expanded"]) {
            config.sidebarExpanded = expanded
        }
        if let park = boolValue(json["parkInsteadOfHide"]) {
            config.parkInsteadOfHide = park
        }
        if let rawLayout = json["layout"] as? String, let layout = DockLayout(rawValue: rawLayout) {
            config.layout = layout
        }
        config.schemaVersion = StageConfig.currentSchema
        return config
    }

    private static func dictionary(_ value: Any?) -> [String: Any]? {
        if let dict = value as? [String: Any] {
            return dict
        }
        guard let dict = value as? NSDictionary else { return nil }
        var result: [String: Any] = [:]
        for (key, item) in dict {
            guard let key = key as? String else { continue }
            result[key] = item
        }
        return result
    }

    private static func arrayOfDictionaries(_ value: Any?) -> [[String: Any]]? {
        let rawItems: [Any]
        if let array = value as? [Any] {
            rawItems = array
        } else if let array = value as? NSArray {
            rawItems = array.map { $0 }
        } else {
            return nil
        }
        let dictionaries = rawItems.compactMap { dictionary($0) }
        return dictionaries.isEmpty && !rawItems.isEmpty ? nil : dictionaries
    }

    private static func intValue(_ value: Any?) -> Int? {
        switch value {
        case let number as Int:
            return number
        case let number as Int64:
            return Int(number)
        case let number as Double where number.isFinite:
            return Int(number)
        case let number as NSNumber:
            return number.intValue
        default:
            return nil
        }
    }

    private static func boolValue(_ value: Any?) -> Bool? {
        switch value {
        case let flag as Bool:
            return flag
        case let number as NSNumber:
            return number.boolValue
        default:
            return nil
        }
    }

    private static func number(_ value: Any?) -> Double? {
        switch value {
        case let number as Double:
            return number
        case let number as Int:
            return Double(number)
        case let number as NSNumber:
            return number.doubleValue
        default:
            return nil
        }
    }

    private static func backupCorruptFile(at url: URL, fileManager: FileManager) -> URL? {
        let backup = url.deletingLastPathComponent().appendingPathComponent("config.corrupt.json")
        if fileManager.fileExists(atPath: backup.path) {
            try? fileManager.removeItem(at: backup)
        }
        do {
            try fileManager.copyItem(at: url, to: backup)
            return backup
        } catch {
            return nil
        }
    }
}
