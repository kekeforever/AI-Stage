import Foundation
import Testing
import AIStageCore

@Suite("SessionAdapters")
struct SessionAdapterTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func codexApprovalOutranksALaterQuietRolloutAndRunningRequiresRecentFile() {
        let approval = """
        {"type":"event_msg","payload":{"type":"task_started"}}
        {"type":"event_msg","payload":{"type":"exec_approval_request"}}
        {"type":"not_event"}
        """
        let types = CodexRolloutParser.payloadTypes(in: approval)
        #expect(types == ["task_started", "exec_approval_request"])
        let review = CodexRolloutParser.interpret(payloadTypes: types, modifiedAt: now, now: now, lastFocusedAt: nil)
        #expect(review.activity == .awaitingReview)

        let running = CodexRolloutParser.interpret(
            payloadTypes: ["task_started", "agent_message_delta"],
            modifiedAt: now.addingTimeInterval(-30),
            now: now,
            lastFocusedAt: nil
        )
        #expect(running.activity == .running)

        let stale = CodexRolloutParser.interpret(
            payloadTypes: ["agent_message_delta"],
            modifiedAt: now.addingTimeInterval(-181),
            now: now,
            lastFocusedAt: nil
        )
        #expect(stale.activity == .quiet)

        let focused = now.addingTimeInterval(-10)
        let seen = CodexRolloutParser.interpret(
            payloadTypes: ["task_complete"],
            modifiedAt: focused.addingTimeInterval(-5),
            now: now,
            lastFocusedAt: focused
        )
        #expect(seen.activity == .quiet)
        let unseen = CodexRolloutParser.interpret(
            payloadTypes: ["task_complete"],
            modifiedAt: focused.addingTimeInterval(5),
            now: now,
            lastFocusedAt: focused
        )
        #expect(unseen.activity == .finished)
        #expect(CodexRolloutParser.hasUnreadTurn(sqliteOutput: "1\n"))
    }

    @Test func codexStartupIgnoresCompletionsFromBeforeLaunch() {
        let started = now.addingTimeInterval(-30)
        let old = CodexRolloutParser.interpret(
            payloadTypes: ["task_complete"],
            modifiedAt: now.addingTimeInterval(-3_600),
            now: now,
            lastFocusedAt: nil,
            hasUnreadTurn: true,
            appStartedAt: started
        )
        #expect(old.activity == .quiet)
        let fresh = CodexRolloutParser.interpret(
            payloadTypes: ["reasoning", "task_complete"],
            modifiedAt: now.addingTimeInterval(-5),
            now: now,
            lastFocusedAt: nil,
            appStartedAt: started
        )
        #expect(fresh.activity == .finished)

        let tool = """
        {"type":"response_item","payload":{"type":"reasoning"}}
        {"type":"response_item","payload":{"type":"custom_tool_call"}}
        {"type":"event_msg","payload":{"type":"task_complete"}}
        """
        #expect(CodexRolloutParser.payloadTypes(in: tool) == ["reasoning", "custom_tool_call", "task_complete"])
        let liveTool = CodexRolloutParser.interpret(
            payloadTypes: ["custom_tool_call", "function_call"],
            modifiedAt: now.addingTimeInterval(-8),
            now: now,
            lastFocusedAt: nil,
            appStartedAt: started
        )
        #expect(liveTool.activity == .running)
    }

    @Test func miniMaxStartupIgnoresOldCompletionsAndExpiredLocks() {
        #expect(MiniMaxTaskParser.countSQL.contains("archived = 0"))
        #expect(MiniMaxTaskParser.countSQL.contains("session_kind NOT IN ('peek', 'cron')"))
        #expect(MiniMaxTaskParser.countSQL.contains("MIN(expires_at_ms)"))
        let started = now.addingTimeInterval(-40)
        let old = MiniMaxRuntimeCounts(
            pendingQuestionnaires: 0,
            activeLocks: 0,
            startedSessions: 0,
            runningBackgroundTasks: 0,
            latestUpdatedAt: now.addingTimeInterval(-7_200)
        )
        #expect(
            MiniMaxTaskParser.interpret(
                runtime: old,
                tasks: [],
                wasRunning: false,
                background: true,
                lastFocusedAt: nil,
                now: now,
                appStartedAt: started
            ).activity == .quiet
        )
        let done = MiniMaxRuntimeCounts(
            pendingQuestionnaires: 0,
            activeLocks: 0,
            startedSessions: 0,
            runningBackgroundTasks: 0,
            latestUpdatedAt: now.addingTimeInterval(-8)
        )
        #expect(
            MiniMaxTaskParser.interpret(
                runtime: done,
                tasks: [],
                wasRunning: false,
                background: true,
                lastFocusedAt: nil,
                now: now,
                appStartedAt: started
            ).activity == .finished
        )
        let expiry = now.addingTimeInterval(-1)
        let locked = MiniMaxRuntimeCounts(
            pendingQuestionnaires: 0,
            activeLocks: 1,
            startedSessions: 0,
            runningBackgroundTasks: 0,
            latestUpdatedAt: now,
            earliestLockExpiry: expiry
        )
        let parsed = MiniMaxTaskParser.parseCounts("0|1|0|0|1700000000000|\(Int(expiry.timeIntervalSince1970 * 1000))")
        #expect(parsed?.activeLocks == 1)
        #expect(parsed?.earliestLockExpiry == expiry)
        #expect(MiniMaxTaskParser.runtimeCacheIsStale(locked, cachedAt: now.addingTimeInterval(-1), now: now))
        let stillHeld = MiniMaxRuntimeCounts(
            pendingQuestionnaires: 0,
            activeLocks: 1,
            startedSessions: 0,
            runningBackgroundTasks: 0,
            latestUpdatedAt: now,
            earliestLockExpiry: now.addingTimeInterval(30)
        )
        #expect(!MiniMaxTaskParser.runtimeCacheIsStale(stillHeld, cachedAt: now.addingTimeInterval(-1), now: now))
        #expect(MiniMaxTaskParser.runtimeCacheIsStale(stillHeld, cachedAt: now.addingTimeInterval(-6), now: now))
    }

    @Test func deepSeekAndClaudeLogParsers() {
        let newest = FileStamp(modifiedAt: now.addingTimeInterval(-3), size: 200)
        #expect(DeepSeekSessionParser.interpret(newest: newest, previous: nil, wasRunning: false, background: true, now: now).activity == .running)
        let quiet = FileStamp(modifiedAt: now.addingTimeInterval(-50), size: 200)
        #expect(DeepSeekSessionParser.interpret(newest: quiet, previous: newest, wasRunning: true, background: true, now: now).activity == .finished)

        let claudePrev = FileStamp(modifiedAt: now.addingTimeInterval(-10), size: 100)
        let claudeNext = FileStamp(modifiedAt: now.addingTimeInterval(-2), size: 260)
        #expect(ClaudeLogParser.interpret(newestMCPWrite: claudeNext, previousMCPWrite: claudePrev, wasRunning: false, background: true, now: now).activity == .running)
        let claudeStale = FileStamp(modifiedAt: now.addingTimeInterval(-40), size: 260)
        #expect(ClaudeLogParser.interpret(newestMCPWrite: claudeStale, previousMCPWrite: claudeStale, wasRunning: true, background: true, now: now).activity == .finished)
    }

    @Test func geminiUnreadAgainstAnnotation() {
        let text = "conversation {\n last_user_view_time:{seconds: 1000 nanos: 1}\n}"
        #expect(GeminiConversationParser.lastUserViewSeconds(in: text) == 1000)
        let database = Date(timeIntervalSince1970: 1010)
        let reading = GeminiConversationParser.interpret(
            conversations: [GeminiConversationStamp(databaseModifiedAt: database, lastUserViewSeconds: 1000)],
            lastFocusedAt: Date(timeIntervalSince1970: 1000),
            now: database.addingTimeInterval(50)
        )
        #expect(reading.activity == .finished)
        let live = GeminiConversationParser.interpret(
            conversations: [GeminiConversationStamp(databaseModifiedAt: now.addingTimeInterval(-2), lastUserViewSeconds: 1)],
            lastFocusedAt: nil,
            now: now
        )
        #expect(live.activity == .running)
    }

    @Test func cpuSpikeDoesNotBecomeRunning() {
        let snap = StatusEngine.makeSnapshot(
            app: BuiltinCatalog.apps[0],
            observation: makeObservation(hidden: true, cpu: 90, workers: 5),
            state: .initial,
            isSelected: false,
            now: now
        ).snapshot
        #expect(snap.workState == .idle)
    }

    @Test func grokBotParserReadsStatusFieldsAndIgnoresChatText() {
        let roster = """
        {"schemaVersion":4,"value":{"rows":[{
            "id":"agent-1",
            "lastEntry":{"kind":"text","text":"this chat body must not affect status"},
            "lastActivityAt":1800000000000,
            "lastViewedAt":1799990000000,
            "hasUnread":false,
            "unreadCount":0,
            "awaitingUserResponse":true
        }]}}
        """.data(using: .utf8)!
        guard case let .roster(rows) = GrokBotSessionParser.classify(data: roster) else {
            Issue.record("expected roster classification")
            return
        }
        #expect(rows.count == 1)
        #expect(rows[0].awaitingUserResponse)
        #expect(!rows[0].hasUnread)

        let review = GrokBotSessionParser.interpret(
            agents: rows,
            transcriptStreaming: false,
            sendInFlight: false,
            newestWrite: nil,
            previousWrite: nil,
            wasRunning: false,
            background: true,
            lastFocusedAt: nil,
            now: now
        )
        #expect(review.activity == .awaitingReview)

        let streamingData = """
        {"schemaVersion":1,"value":{"entries":[
            {"kind":"message","role":"user","isStreaming":false,"content":"ignore me"},
            {"kind":"message","role":"assistant","isStreaming":true,"content":"also ignore"}
        ]}}
        """.data(using: .utf8)!
        guard case let .transcript(streaming) = GrokBotSessionParser.classify(data: streamingData) else {
            Issue.record("expected transcript classification")
            return
        }
        #expect(streaming)
        let live = GrokBotSessionParser.interpret(
            agents: [],
            transcriptStreaming: true,
            sendInFlight: false,
            newestWrite: nil,
            previousWrite: nil,
            wasRunning: false,
            background: true,
            lastFocusedAt: nil,
            now: now
        )
        #expect(live.activity == .running)

        let sending = """
        {"schemaVersion":3,"value":{"records":[{"phase":"sending","agentId":"x"}]}}
        """.data(using: .utf8)!
        guard case let .sendJournal(inFlight) = GrokBotSessionParser.classify(data: sending) else {
            Issue.record("expected send journal classification")
            return
        }
        #expect(inFlight)
        let failed = """
        {"schemaVersion":3,"value":{"records":[{"phase":"prepared","failedAtMs":1}]}}
        """.data(using: .utf8)!
        guard case let .sendJournal(idleJournal) = GrokBotSessionParser.classify(data: failed) else {
            Issue.record("expected failed send journal classification")
            return
        }
        #expect(!idleJournal)

        let recent = FileStamp(modifiedAt: now.addingTimeInterval(-20), size: 400)
        let writing = GrokBotSessionParser.interpret(
            agents: [],
            transcriptStreaming: false,
            sendInFlight: false,
            newestWrite: recent,
            previousWrite: FileStamp(modifiedAt: now.addingTimeInterval(-40), size: 100),
            wasRunning: false,
            background: true,
            lastFocusedAt: nil,
            now: now
        )
        #expect(writing.activity == .running)

        let stale = FileStamp(modifiedAt: now.addingTimeInterval(-120), size: 400)
        let quiet = GrokBotSessionParser.interpret(
            agents: [],
            transcriptStreaming: false,
            sendInFlight: false,
            newestWrite: stale,
            previousWrite: stale,
            wasRunning: false,
            background: true,
            lastFocusedAt: now.addingTimeInterval(-200),
            now: now
        )
        #expect(quiet.activity == .quiet)

        let unread = [GrokAgentSnapshot(
            lastActivityAt: now.addingTimeInterval(-300),
            lastViewedAt: now.addingTimeInterval(-4000),
            awaitingUserResponse: false,
            hasUnread: true
        )]
        let finished = GrokBotSessionParser.interpret(
            agents: unread,
            transcriptStreaming: false,
            sendInFlight: false,
            newestWrite: stale,
            previousWrite: stale,
            wasRunning: false,
            background: true,
            lastFocusedAt: now.addingTimeInterval(-4000),
            now: now
        )
        #expect(finished.activity == .finished)

        let layout = """
        {"schemaVersion":3,"value":{"sidebar":{"isCollapsed":true}}}
        """.data(using: .utf8)!
        #expect(GrokBotSessionParser.classify(data: layout) == .ignored)

        let activity = GrokBotSessionParser.millisecondDate(1_800_000_000_000 as Int64)
        #expect(activity == Date(timeIntervalSince1970: 1_800_000_000))
    }
}

@Test func cageActivityExpiresAndIgnoresIdleUsageRefreshes() {
    var probe = CageActivity()
    let start = Date(timeIntervalSince1970: 1800000000)
    func usage(_ count: Int) -> Data {
        Data(#"{"snapshot":{"today":"2026-12-21","days":[{"date":"2026-12-21","requests":\#(count),"output_tokens":80}]}}"#.utf8)
    }
    #expect(probe.observe(sessionWrite: nil, usage: usage(4), now: start).activity == .quiet)
    #expect(probe.observe(sessionWrite: start, usage: nil, now: start.addingTimeInterval(4)).activity == .running)
    #expect(probe.observe(sessionWrite: start, usage: usage(4), now: start.addingTimeInterval(66)).activity == .quiet)
    #expect(probe.observe(sessionWrite: nil, usage: usage(6), now: start.addingTimeInterval(70)).activity == .running)
    #expect(probe.observe(sessionWrite: nil, usage: Data(), now: start.addingTimeInterval(80)).activity == .running)
    #expect(probe.observe(sessionWrite: nil, usage: usage(6), now: start.addingTimeInterval(140)).activity == .quiet)
}
