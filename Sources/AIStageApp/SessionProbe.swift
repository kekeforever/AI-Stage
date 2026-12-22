#if os(macOS)
import Foundation
import AIStageCore
#if canImport(SQLite3)
import SQLite3
#endif

struct SessionQuery {
    var bundleIdentifier: String
    var background: Bool
    var lastFocusedAt: Date?
    var isRunning: Bool
    var wasRunning: Bool
    var appStartedAt: Date
}

/// Read-only local session files. Never writes or takes a coordinating lock.
final class SessionProbe {
    private let lock = NSLock()
    private var cageActivity = CageActivity()
    private var cageUsageStamp: FileFingerprint?
    private var previousDeepSeek: [String: FileStamp] = [:]
    private var previousClaudeMCP: [String: FileStamp] = [:]
    private var previousGrok: [String: FileStamp] = [:]
    private var grokPersistence: [String: (FileFingerprint, GrokPersistenceKind)] = [:]

    private struct DirectoryList {
        var listedAt: Date
        var rootStamp: FileFingerprint
        var ancestorStamps: [String: FileFingerprint]
        var files: [URL]
    }

    private var directoryLists: [String: DirectoryList] = [:]
    private var codexTails: [String: (FileFingerprint, [String])] = [:]
    private var annotationViews: [String: (FileFingerprint, Int?)] = [:]
    private var codexUnread: (fingerprints: [FileFingerprint], value: Bool)?
    private var minimaxRuntime: (fingerprints: [FileFingerprint], value: MiniMaxRuntimeCounts?, cachedAt: Date)?
    private var minimaxTasks: (fingerprints: [FileFingerprint], tasks: [MiniMaxTaskSnapshot])?

    func readings(for queries: [SessionQuery], home: URL, now: Date) -> [String: SessionReading] {
        lock.lock()
        defer { lock.unlock() }

        if codexTails.count > 64 { codexTails.removeAll(keepingCapacity: true) }
        if annotationViews.count > 128 { annotationViews.removeAll(keepingCapacity: true) }
        if grokPersistence.count > 128 { grokPersistence.removeAll(keepingCapacity: true) }

        var result: [String: SessionReading] = [:]
        for query in queries {
            let reading = reading(for: query, home: home, now: now)
            result[query.bundleIdentifier] = reading
            if query.bundleIdentifier == "com.deepseek.dsh" {
                previousDeepSeek[query.bundleIdentifier] = newestDeepSeek(home: home, now: now)
            } else if query.bundleIdentifier == "com.anthropic.claudefordesktop" {
                previousClaudeMCP[query.bundleIdentifier] = newestClaudeMCP(home: home, now: now)
            }
        }
        return result
    }

    private func reading(for query: SessionQuery, home: URL, now: Date) -> SessionReading {
        switch query.bundleIdentifier {
        case "com.openai.codex", "com.openai.chat":
            return codex(home: home, now: now, lastFocusedAt: query.lastFocusedAt, appStartedAt: query.appStartedAt)
        case "io.github.lee-xeo.claude-cage":
            guard query.isRunning else {
                cageActivity = CageActivity()
                cageUsageStamp = nil
                return .quiet
            }
            let root = home.appendingPathComponent(".claude-cage")
            // Never open a session file. Only its filesystem timestamp is needed.
            let latest = newestFiles(under: root.appendingPathComponent("mobile-cli-sessions"),
                                     prefix: nil, suffix: ".json", limit: 1, now: now).first
            let url = root.appendingPathComponent("token-usage.json")
            var usage: Data?
            if let stamp = fingerprint(url), stamp != cageUsageStamp, stamp.size < 2_000_000 {
                usage = try? Data(contentsOf: url)
                if usage != nil { cageUsageStamp = stamp }
            }
            return cageActivity.observe(sessionWrite: latest?.stamp.modifiedAt, usage: usage, now: now)
        case "com.anthropic.claudefordesktop":
            return claude(home: home, now: now, query: query)
        case "com.minimax.agent.cn":
            return minimax(home: home, now: now, query: query)
        case "com.deepseek.dsh":
            return deepSeek(home: home, now: now, query: query)
        case "com.google.GeminiMacOS":
            return gemini(home: home, now: now, lastFocusedAt: query.lastFocusedAt)
        case "com.anysphere.sand":
            return grok(home: home, now: now, query: query)
        default:
            return .quiet
        }
    }

    private func claude(home: URL, now: Date, query: SessionQuery) -> SessionReading {
        let newest = newestClaudeMCP(home: home, now: now)
        return ClaudeLogParser.interpret(
            newestMCPWrite: newest,
            previousMCPWrite: previousClaudeMCP[query.bundleIdentifier],
            wasRunning: query.wasRunning,
            background: query.background,
            now: now
        )
    }

    private func newestClaudeMCP(home: URL, now: Date) -> FileStamp? {
        let logsDir = home.appendingPathComponent("Library/Logs/Claude")
        let files = newestFiles(
            under: logsDir,
            prefix: "mcp",
            suffix: ".log",
            limit: 1,
            now: now
        )
        guard let item = files.first else { return nil }
        return FileStamp(modifiedAt: item.stamp.modifiedAt, size: item.stamp.size)
    }

    private func codex(home: URL, now: Date, lastFocusedAt: Date?, appStartedAt: Date) -> SessionReading {
        let files = codexRollouts(home: home, now: now)
        let unread = codexHasUnread(home: home)
        let readings = files.map { item -> SessionReading in
            let types = cachedPayloadTypes(item.url, stamp: item.stamp)
            return CodexRolloutParser.interpret(
                payloadTypes: types,
                modifiedAt: item.stamp.modifiedAt,
                now: now,
                lastFocusedAt: lastFocusedAt,
                hasUnreadTurn: unread,
                appStartedAt: appStartedAt
            )
        }
        return SessionSignals.strongest(readings)
    }

    private func codexRollouts(home: URL, now: Date) -> [(url: URL, stamp: FileFingerprint)] {
        let database = home.appendingPathComponent(".codex/state_5.sqlite")
        if let paths = queryRolloutPaths(database) {
            let stamped = paths.prefix(3).compactMap { path -> (URL, FileFingerprint)? in
                let url = resolveRollout(path, home: home)
                guard let stamp = fingerprint(url) else { return nil }
                return (url, stamp)
            }
            if !stamped.isEmpty { return stamped }
        }
        return newestFiles(
            under: home.appendingPathComponent(".codex/sessions"),
            prefix: "rollout-",
            suffix: ".jsonl",
            limit: 3,
            now: now
        )
    }

    private func queryRolloutPaths(_ database: URL) -> [String]? {
        guard fileExists(database),
              let output = ReadOnlySQLite.query(database.path, sql: CodexRolloutParser.recentRolloutSQL)
        else { return nil }
        let paths = output.split(whereSeparator: \.isNewline).map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return paths
    }

    private func resolveRollout(_ path: String, home: URL) -> URL {
        if path.hasPrefix("/") { return URL(fileURLWithPath: path) }
        if path.hasPrefix("~/") {
            return home.appendingPathComponent(String(path.dropFirst(2)))
        }
        return URL(fileURLWithPath: path)
    }

    private func cachedPayloadTypes(_ url: URL, stamp: FileFingerprint) -> [String] {
        if let cached = codexTails[url.path], cached.0 == stamp {
            return cached.1
        }
        let text = tail(url, maxBytes: 256 * 1024) ?? ""
        let types = CodexRolloutParser.payloadTypes(in: text)
        codexTails[url.path] = (stamp, types)
        return types
    }

    private func minimax(home: URL, now: Date, query: SessionQuery) -> SessionReading {
        let tasks = cachedMiniMaxTasks(root: home.appendingPathComponent(".minimax/background-tasks"))
        let database = home.appendingPathComponent(".minimax/v2/sqlite/runtime-state.sqlite")
        let runtime = cachedMiniMaxRuntime(database, now: now)
        return MiniMaxTaskParser.interpret(
            runtime: runtime,
            tasks: tasks,
            wasRunning: query.wasRunning,
            background: query.background,
            lastFocusedAt: query.lastFocusedAt,
            now: now,
            appStartedAt: query.appStartedAt
        )
    }

    private func cachedMiniMaxTasks(root: URL) -> [MiniMaxTaskSnapshot] {
        guard fileExists(root),
              let folders = try? FileManager.default.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
              )
        else { return [] }
        var fingerprints: [FileFingerprint] = []
        var tasks: [MiniMaxTaskSnapshot] = []
        for folder in folders where folder.lastPathComponent.hasPrefix("bg_") {
            let output = folder.appendingPathComponent("output.log")
            let summary = folder.appendingPathComponent("summary.txt")
            let outputStamp = fingerprint(output)
            let summaryStamp = fingerprint(summary)
            if let outputStamp { fingerprints.append(outputStamp) }
            if let summaryStamp { fingerprints.append(summaryStamp) }
            tasks.append(MiniMaxTaskSnapshot(
                outputModifiedAt: outputStamp?.modifiedAt,
                summaryModifiedAt: summaryStamp?.modifiedAt
            ))
        }
        if FileCacheGate.shouldReuse(cached: minimaxTasks?.fingerprints, current: fingerprints),
           let cached = minimaxTasks?.tasks {
            return cached
        }
        minimaxTasks = (fingerprints, tasks)
        return tasks
    }

    private func cachedMiniMaxRuntime(_ database: URL, now: Date) -> MiniMaxRuntimeCounts? {
        let identity = databaseIdentity(database)
        if let cached = minimaxRuntime,
           FileCacheGate.shouldReuse(cached: cached.fingerprints, current: identity) {
            let expired = cached.value.map { MiniMaxTaskParser.runtimeCacheIsStale($0, cachedAt: cached.cachedAt, now: now) } ?? false
            if !expired {
                return cached.value
            }
        }
        let value = readMiniMaxRuntime(database)
        if !identity.isEmpty {
            minimaxRuntime = (identity, value, now)
        }
        return value
    }

    private func readMiniMaxRuntime(_ database: URL) -> MiniMaxRuntimeCounts? {
        guard fileExists(database), let row = ReadOnlySQLite.query(database.path, sql: MiniMaxTaskParser.countSQL) else {
            return nil
        }
        return MiniMaxTaskParser.parseCounts(row)
    }

    private func grok(home: URL, now: Date, query: SessionQuery) -> SessionReading {
        var agents: [GrokAgentSnapshot] = []
        var streaming = false
        var sendInFlight = false
        var newest: FileStamp?

        let roots = [
            home.appendingPathComponent("Library/Application Support/Grok Bot/sand-client-persistence"),
            home.appendingPathComponent("Library/Application Support/Grok/sand-client-persistence")
        ]
        for root in roots {
            for url in listedFiles(under: root, prefix: nil, suffix: ".blob", now: now) {
                guard let fingerprint = fingerprint(url), fingerprint.size <= GrokBotSessionParser.maxBlobBytes else {
                    continue
                }
                let kind: GrokPersistenceKind
                if let cached = grokPersistence[url.path], cached.0 == fingerprint {
                    kind = cached.1
                } else if let data = try? Data(contentsOf: url) {
                    kind = GrokBotSessionParser.classify(data: data)
                    grokPersistence[url.path] = (fingerprint, kind)
                } else {
                    continue
                }
                switch kind {
                case let .roster(rows):
                    agents.append(contentsOf: rows)
                    newest = laterStamp(newest, fingerprint)
                case let .transcript(isStreaming):
                    if isStreaming { streaming = true }
                    newest = laterStamp(newest, fingerprint)
                case let .sendJournal(inFlight):
                    if inFlight { sendInFlight = true }
                    newest = laterStamp(newest, fingerprint)
                case .ignored:
                    break
                }
            }
        }

        let reading = GrokBotSessionParser.interpret(
            agents: agents,
            transcriptStreaming: streaming,
            sendInFlight: sendInFlight,
            newestWrite: newest,
            previousWrite: previousGrok[query.bundleIdentifier],
            wasRunning: query.wasRunning,
            background: query.background,
            lastFocusedAt: query.lastFocusedAt,
            now: now
        )
        previousGrok[query.bundleIdentifier] = newest
        return reading
    }

    private func laterStamp(_ current: FileStamp?, _ fingerprint: FileFingerprint) -> FileStamp {
        let candidate = FileStamp(modifiedAt: fingerprint.modifiedAt, size: fingerprint.size)
        guard let current else { return candidate }
        return candidate.modifiedAt >= current.modifiedAt ? candidate : current
    }

    private func deepSeek(home: URL, now: Date, query: SessionQuery) -> SessionReading {
        let newest = newestDeepSeek(home: home, now: now)
        return DeepSeekSessionParser.interpret(
            newest: newest,
            previous: previousDeepSeek[query.bundleIdentifier],
            wasRunning: query.wasRunning,
            background: query.background,
            now: now
        )
    }

    private func gemini(home: URL, now: Date, lastFocusedAt: Date?) -> SessionReading {
        let directory = home.appendingPathComponent(".gemini/antigravity/conversations")
        let databases = newestFiles(under: directory, prefix: nil, suffix: ".db", limit: 12, now: now)
        let conversations = databases.map { item -> GeminiConversationStamp in
            let id = item.url.deletingPathExtension().lastPathComponent
            let annotation = home
                .appendingPathComponent(".gemini/antigravity/annotations")
                .appendingPathComponent("\(id).pbtxt")
            let databaseWrite = item.stamp.modifiedAt
            let walWrite = geminiWalDate(item.url)
            let latest = max(databaseWrite, walWrite ?? databaseWrite)
            return GeminiConversationStamp(
                databaseModifiedAt: latest,
                lastUserViewSeconds: cachedAnnotationView(annotation)
            )
        }
        return GeminiConversationParser.interpret(conversations: conversations, lastFocusedAt: lastFocusedAt, now: now)
    }

    private func geminiWalDate(_ database: URL) -> Date? {
        let dash = URL(fileURLWithPath: database.path + "-wal")
        let dotted = database.appendingPathExtension("wal")
        return fingerprint(dash)?.modifiedAt ?? fingerprint(dotted)?.modifiedAt
    }

    private func cachedAnnotationView(_ url: URL) -> Int? {
        guard let stamp = fingerprint(url) else { return nil }
        if let cached = annotationViews[url.path], cached.0 == stamp {
            return cached.1
        }
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let seconds = GeminiConversationParser.lastUserViewSeconds(in: text)
        annotationViews[url.path] = (stamp, seconds)
        return seconds
    }

    private func newestDeepSeek(home: URL, now: Date) -> FileStamp? {
        let files = newestFiles(
            under: home.appendingPathComponent(".dsh/sessions"),
            prefix: nil,
            suffix: "session.v4.jsonl.zstd",
            limit: 1,
            now: now
        )
        guard let item = files.first else { return nil }
        return FileStamp(modifiedAt: item.stamp.modifiedAt, size: item.stamp.size)
    }

    private func codexHasUnread(home: URL) -> Bool {
        let database = home.appendingPathComponent(".codex/state_5.sqlite")
        let identity = databaseIdentity(database)
        if FileCacheGate.shouldReuse(cached: codexUnread?.fingerprints, current: identity) {
            return codexUnread?.value ?? false
        }
        let unread = queryCodexUnread(database)
        if !identity.isEmpty {
            codexUnread = (identity, unread)
        }
        return unread
    }

    private func queryCodexUnread(_ database: URL) -> Bool {
        guard fileExists(database),
              let row = ReadOnlySQLite.query(
                database.path,
                sql: "SELECT 1 FROM thread_read_receipts WHERE first_unread_turn IS NOT NULL LIMIT 1;"
              )
        else { return false }
        return CodexRolloutParser.hasUnreadTurn(sqliteOutput: row)
    }

    private func databaseIdentity(_ database: URL) -> [FileFingerprint] {
        [
            database,
            URL(fileURLWithPath: database.path + "-wal"),
            URL(fileURLWithPath: database.path + "-shm")
        ].compactMap { fingerprint($0) }
    }

    private func newestFiles(under root: URL, prefix: String?, suffix: String, limit: Int, now: Date) -> [(url: URL, stamp: FileFingerprint)] {
        let urls = listedFiles(under: root, prefix: prefix, suffix: suffix, now: now)
        let stamped = urls.compactMap { url -> (URL, FileFingerprint)? in
            guard let stamp = fingerprint(url) else { return nil }
            return (url, stamp)
        }
        return stamped.sorted { $0.1.modifiedAt > $1.1.modifiedAt }.prefix(limit).map { (url: $0.0, stamp: $0.1) }
    }

    private func listedFiles(under root: URL, prefix: String?, suffix: String, now: Date) -> [URL] {
        guard let directoryStamp = fingerprint(root) else { return [] }
        let key = "\(root.path)|\(prefix ?? "")|\(suffix)"
        if let cached = directoryLists[key],
           NestedDirectoryCache.isFresh(
            listedAt: cached.listedAt,
            now: now,
            rootChanged: cached.rootStamp != directoryStamp,
            ancestorChanged: !ancestorsUnchanged(cached.ancestorStamps)
           ) {
            return cached.files
        }
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var found: [URL] = []
        var ancestors: [String: FileFingerprint] = [:]
        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            if let prefix, !name.hasPrefix(prefix) { continue }
            if !url.path.hasSuffix(suffix) { continue }
            found.append(url)
            var directory = url.deletingLastPathComponent()
            for _ in 0..<3 {
                recordAncestor(directory, into: &ancestors, stopAt: root)
                directory = directory.deletingLastPathComponent()
            }
        }
        directoryLists[key] = DirectoryList(listedAt: now, rootStamp: directoryStamp, ancestorStamps: ancestors, files: found)
        return found
    }

    private func recordAncestor(_ directory: URL, into ancestors: inout [String: FileFingerprint], stopAt root: URL) {
        let path = directory.standardizedFileURL.path
        let rootPath = root.standardizedFileURL.path
        guard path != rootPath, !ancestors.keys.contains(path), let stamp = fingerprint(directory) else { return }
        ancestors[path] = stamp
    }

    private func ancestorsUnchanged(_ stamps: [String: FileFingerprint]) -> Bool {
        for (path, stamp) in stamps {
            guard let current = fingerprint(URL(fileURLWithPath: path)), current == stamp else { return false }
        }
        return true
    }

    private func tail(_ url: URL, maxBytes: Int) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let end = (try? handle.seekToEnd()) ?? 0
        let start = end > UInt64(maxBytes) ? end - UInt64(maxBytes) : 0
        try? handle.seek(toOffset: start)
        let data = handle.readDataToEndOfFile()
        return String(data: data, encoding: .utf8)
    }

    private func fingerprint(_ url: URL) -> FileFingerprint? {
        FileFingerprint.read(at: url)
    }

    private func fileExists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }
}

enum ReadOnlySQLite {
    static func query(_ path: String, sql: String) -> String? {
        #if canImport(SQLite3)
        var database: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(path, &database, flags, nil) == SQLITE_OK, let database else {
            if let database { _ = sqlite3_close(database) }
            return nil
        }
        defer { _ = sqlite3_close(database) }
        _ = sqlite3_busy_timeout(database, 150)
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            return nil
        }
        defer { _ = sqlite3_finalize(statement) }
        var lines: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let columns = sqlite3_column_count(statement)
            var parts: [String] = []
            for index in 0..<columns {
                if let text = sqlite3_column_text(statement, index) {
                    parts.append(String(cString: text))
                } else {
                    parts.append("")
                }
            }
            lines.append(parts.joined(separator: "|"))
        }
        return lines.joined(separator: "\n")
        #else
        _ = path
        _ = sql
        return nil
        #endif
    }
}
#endif
