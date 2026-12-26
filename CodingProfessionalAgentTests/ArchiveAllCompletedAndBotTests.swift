import CryptoKit
import Foundation
import Network
import os
import XCTest
@testable import CodingProfessionalAgent

@MainActor
final class ArchiveAllCompletedAndBotTests: XCTestCase {

    // MARK: - Archive All Completed Sessions

    func testArchiveAllCompletedInProjectIncludesPinnedSkipsRunningAndBots() async throws {
        let server = try MockBotDesktopServer()
        defer { server.stop() }

        server.projects = [
            ["id": "p1", "name": "Alpha", "path": "/tmp/alpha", "pinned": false, "updatedAt": 100],
            ["id": "p2", "name": "Beta", "path": "/tmp/beta", "pinned": false, "updatedAt": 90],
        ]
        server.sessions = [
            ["id": "s-pinned", "projectId": "p1", "title": "Pinned Done", "pinned": true, "unread": false, "createdAt": 10, "updatedAt": 40],
            ["id": "s-normal", "projectId": "p1", "title": "Normal Done", "pinned": false, "unread": true, "createdAt": 20, "updatedAt": 50],
            ["id": "s-running", "projectId": "p1", "title": "Running", "pinned": false, "unread": false, "createdAt": 30, "updatedAt": 60],
            ["id": "s-archived", "projectId": "p1", "title": "Already Archived", "pinned": false, "archivedAt": 1000, "createdAt": 5, "updatedAt": 10],
            ["id": "s-other", "projectId": "p2", "title": "Other Project", "pinned": false, "createdAt": 15, "updatedAt": 45],
            ["id": "bot-sess-1", "projectId": "p1", "botId": "bot-1", "title": "Watcher", "pinned": false, "createdAt": 25, "updatedAt": 55],
        ]
        server.activeRuns = [
            ["sessionId": "s-running", "runId": "run-1", "status": "running", "updatedAt": 60],
        ]

        let client = DesktopClient(connection: DesktopConnection(
            name: "Local",
            host: "127.0.0.1",
            port: Int(server.port),
            icon: .laptop
        ))
        defer { client.stop() }

        client.start()
        try await waitUntil("synced") { client.hasSynced }

        let activeInP1 = Set(client.activeGroupSessions(projectId: "p1").map(\.id))
        XCTAssertEqual(activeInP1, ["s-pinned", "s-normal", "s-running"])

        let result = await client.archiveAllCompletedSessions(projectId: "p1")
        XCTAssertEqual(result.attemptedCount, 2)
        XCTAssertEqual(Set(result.succeededIds), ["s-pinned", "s-normal"])

        // Running, other project, and Bot session remain untouched.
        XCTAssertNil(client.session(id: "s-running")?.archivedAt)
        XCTAssertNil(client.session(id: "s-other")?.archivedAt)
        XCTAssertNil(client.session(id: "bot-sess-1")?.archivedAt)
        XCTAssertNotNil(client.session(id: "s-pinned")?.archivedAt)
        XCTAssertNotNil(client.session(id: "s-normal")?.archivedAt)

        // Preserves updatedAt like desktop archiveSession.
        let pinnedPatch = server.setMetaCalls.first { $0["id"]?.stringValue == "s-pinned" }
        XCTAssertEqual(pinnedPatch?["updatedAt"]?.doubleValue, 40)
        XCTAssertNotNil(pinnedPatch?["archivedAt"]?.doubleValue)
    }

    func testArchiveAllCompletedInUncategorizedGroupMatchesOnlyNilProjectId() async throws {
        let server = try MockBotDesktopServer()
        defer { server.stop() }

        server.projects = [
            ["id": "p1", "name": "Alpha", "path": "/tmp/alpha", "pinned": false, "updatedAt": 100],
        ]
        server.sessions = [
            ["id": "u-pinned", "title": "Pinned Uncat", "pinned": true, "createdAt": 10, "updatedAt": 20],
            ["id": "u-normal", "title": "Normal Uncat", "pinned": false, "createdAt": 11, "updatedAt": 21],
            ["id": "u-orphan", "projectId": "deleted-proj", "title": "Orphan Project Chat", "pinned": false, "createdAt": 12, "updatedAt": 22],
            ["id": "u-running", "title": "Running Uncat", "pinned": false, "createdAt": 14, "updatedAt": 24],
            ["id": "p1-chat", "projectId": "p1", "title": "In Project", "pinned": false, "createdAt": 16, "updatedAt": 26],
            ["id": "bot-sess", "botId": "bot-1", "title": "Bot", "pinned": false, "createdAt": 18, "updatedAt": 28],
        ]
        server.activeRuns = [
            ["sessionId": "u-running", "runId": "run-u", "status": "running", "updatedAt": 24],
        ]

        let client = DesktopClient(connection: DesktopConnection(
            name: "Local",
            host: "127.0.0.1",
            port: Int(server.port),
            icon: .laptop
        ))
        defer { client.stop() }

        client.start()
        try await waitUntil("synced") { client.hasSynced }

        let result = await client.archiveAllCompletedSessions(projectId: nil)
        XCTAssertEqual(result.attemptedCount, 2)
        XCTAssertEqual(Set(result.succeededIds), ["u-pinned", "u-normal"])
        // Sessions with a projectId (even an unknown/unloaded one), running sessions, and Bots stay untouched.
        XCTAssertNil(client.session(id: "u-orphan")?.archivedAt)
        XCTAssertNil(client.session(id: "u-running")?.archivedAt)
        XCTAssertNil(client.session(id: "p1-chat")?.archivedAt)
        XCTAssertNil(client.session(id: "bot-sess")?.archivedAt)
    }

    func testArchiveAllCompletedToleratesPartialFailureAndReturnsEmptyWhenOnlyRunning() async throws {
        let server = try MockBotDesktopServer()
        defer { server.stop() }

        server.projects = [
            ["id": "p1", "name": "Alpha", "path": "/tmp/alpha", "pinned": false, "updatedAt": 100],
        ]
        server.sessions = [
            ["id": "s-ok", "projectId": "p1", "title": "OK", "createdAt": 10, "updatedAt": 20],
            ["id": "s-fail", "projectId": "p1", "title": "Fail", "createdAt": 11, "updatedAt": 21],
            ["id": "s-run", "projectId": "p1", "title": "Run", "createdAt": 12, "updatedAt": 22],
        ]
        server.activeRuns = [
            ["sessionId": "s-run", "runId": "r1", "status": "running", "updatedAt": 22],
        ]
        server.failingSetMetaSessionIds = ["s-fail"]

        let client = DesktopClient(connection: DesktopConnection(
            name: "Local",
            host: "127.0.0.1",
            port: Int(server.port),
            icon: .laptop
        ))
        defer { client.stop() }

        client.start()
        try await waitUntil("synced") { client.hasSynced }

        let firstResult = await client.archiveAllCompletedSessions(projectId: "p1")
        XCTAssertEqual(firstResult.attemptedCount, 2)
        XCTAssertEqual(firstResult.succeededIds, ["s-ok"])

        // Only s-fail (fails) and s-run (running) remain; if s-fail is removed, only running remains.
        server.failingSetMetaSessionIds = []
        _ = await client.archiveAllCompletedSessions(projectId: "p1")

        let emptyResult = await client.archiveAllCompletedSessions(projectId: "p1")
        XCTAssertEqual(emptyResult.attemptedCount, 0)
        XCTAssertTrue(emptyResult.succeededIds.isEmpty)
    }

    // MARK: - Bot Models, RPC & Settings Sync

    func testBotCRUDPauseResumeAndSettingsToggleSync() async throws {
        let server = try MockBotDesktopServer()
        defer { server.stop() }

        server.models = [
            ["id": "gpt-6.3-astra", "label": "GPT 6.3 Astra", "supportsFast": true, "reasoningLevels": [["id": "medium"], ["id": "high"]]],
        ]
        server.bots = [
            [
                "id": "bot-old",
                "name": "Older Bot",
                "modelId": "gpt-6.3-astra",
                "reasoningEffort": "medium",
                "systemPrompt": "Check logs",
                "sessionId": "bot-sess-old",
                "status": "active",
                "timerSetInCurrentRun": false,
                "consecutiveFallbackFailures": 0,
                "workingDirectory": "/tmp/bots/bot-old",
                "createdAt": 100,
                "updatedAt": 100,
            ],
        ]
        server.sessions = [
            ["id": "bot-sess-old", "botId": "bot-old", "title": "Older Bot", "createdAt": 100, "updatedAt": 100],
        ]

        let client = DesktopClient(connection: DesktopConnection(
            name: "Local",
            host: "127.0.0.1",
            port: Int(server.port),
            icon: .laptop
        ))
        defer { client.stop() }

        client.start()
        try await waitUntil("synced with bots") { client.hasSynced && client.supportsBots }

        XCTAssertTrue(client.isBotSectionVisible)
        XCTAssertEqual(client.bots.map(\.id), ["bot-old"])
        // Bot session must be excluded from normal list and lastUsedSession.
        XCTAssertFalse(client.session(id: "bot-sess-old")?.isVisibleInList ?? true)
        XCTAssertTrue(client.session(id: "bot-sess-old")?.isSearchable ?? false)
        XCTAssertNil(client.lastUsedSession(projectId: nil))

        // Create a newer Bot -> sorted first by createdAt descending.
        let created = try await client.createBot(CreateBotRequest(
            name: "Health Watcher",
            modelId: "gpt-6.3-astra",
            reasoningEffort: "high",
            systemPrompt: "Monitor API health"
        ))
        XCTAssertEqual(created.name, "Health Watcher")
        XCTAssertEqual(client.bots.map(\.id), [created.id, "bot-old"])

        // Update Bot (including clearing reasoning effort to nil).
        let updated = try await client.updateBot(
            id: created.id,
            UpdateBotRequest(name: "Health Watcher v2", modelId: "gpt-6.3-astra", reasoningEffort: .some(nil), systemPrompt: "Updated prompt")
        )
        XCTAssertEqual(updated.name, "Health Watcher v2")
        XCTAssertNil(updated.reasoningEffort)
        XCTAssertEqual(client.bot(id: created.id)?.name, "Health Watcher v2")

        // Pause and Resume.
        let paused = try await client.pauseBot(id: created.id)
        XCTAssertEqual(paused.status, .paused)
        XCTAssertEqual(paused.pauseReason, .user)
        let resumed = try await client.resumeBot(id: created.id)
        XCTAssertEqual(resumed.status, .active)
        XCTAssertNil(resumed.pauseReason)

        // Desktop disables Bot globally via bot:settings-updated event.
        server.broadcast(kind: "bot:settings-updated", data: ["bot": ["enabled": false]])
        try await waitUntil("bot feature disabled") { !client.isBotSectionVisible }
        XCTAssertFalse(client.defaults.botEnabled)

        server.broadcast(kind: "bot:settings-updated", data: ["bot": ["enabled": true]])
        try await waitUntil("bot feature re-enabled") { client.isBotSectionVisible }

        // Delete Bot.
        try await client.deleteBot(id: created.id)
        XCTAssertNil(client.bot(id: created.id))
        XCTAssertEqual(client.bots.map(\.id), ["bot-old"])
    }

    func testLegacyDesktopWithoutBotRpcHidesBotSectionCleanly() async throws {
        let server = try MockBotDesktopServer()
        defer { server.stop() }

        server.supportsBotRpc = false
        server.projects = [
            ["id": "p1", "name": "Legacy Project", "path": "/tmp/p1", "pinned": false, "updatedAt": 100],
        ]

        let client = DesktopClient(connection: DesktopConnection(
            name: "Legacy",
            host: "127.0.0.1",
            port: Int(server.port),
            icon: .laptop
        ))
        defer { client.stop() }

        client.start()
        try await waitUntil("synced") { client.hasSynced }

        XCTAssertFalse(client.supportsBots)
        XCTAssertFalse(client.isBotSectionVisible)
        XCTAssertTrue(client.bots.isEmpty)
        XCTAssertEqual(client.projects.count, 1)
    }

    func testResyncClearsStaleBotsWhenDesktopDropsBotRpcSupport() async throws {
        let server = try MockBotDesktopServer()
        defer { server.stop() }

        server.bots = [
            [
                "id": "bot-1",
                "name": "Monitor",
                "modelId": "gpt-6.3-astra",
                "systemPrompt": "Watch",
                "sessionId": "bot-sess-1",
                "status": "active",
                "timerSetInCurrentRun": false,
                "consecutiveFallbackFailures": 0,
                "workingDirectory": "/tmp/bots/bot-1",
                "createdAt": 100,
                "updatedAt": 100,
            ],
        ]
        server.sessions = [
            ["id": "bot-sess-1", "botId": "bot-1", "title": "Monitor", "createdAt": 100, "updatedAt": 100],
        ]

        let client = DesktopClient(connection: DesktopConnection(
            name: "Local",
            host: "127.0.0.1",
            port: Int(server.port),
            icon: .laptop
        ))
        defer { client.stop() }

        client.start()
        try await waitUntil("synced with bots") { client.hasSynced && client.supportsBots && client.bots.count == 1 }

        // Simulate desktop downgrading or unloading Bot plugin before next resync.
        server.supportsBotRpc = false
        await client.resync()
        XCTAssertFalse(client.supportsBots)
        XCTAssertFalse(client.isBotSectionVisible)
        XCTAssertTrue(client.bots.isEmpty)
    }

    // MARK: - Bot Unread / Read Semantics

    func testBotSilentBackgroundRunDoesNotMarkUnreadWhileVisibleReplyAndNotifyDo() async throws {
        let server = try MockBotDesktopServer()
        defer { server.stop() }

        server.bots = [
            [
                "id": "bot-1",
                "name": "Monitor",
                "modelId": "gpt-6.3-astra",
                "systemPrompt": "Watch",
                "sessionId": "bot-sess-1",
                "status": "active",
                "timerSetInCurrentRun": false,
                "consecutiveFallbackFailures": 0,
                "workingDirectory": "/tmp/bots/bot-1",
                "createdAt": 100,
                "updatedAt": 100,
            ],
        ]
        server.sessions = [
            ["id": "bot-sess-1", "botId": "bot-1", "title": "Monitor", "unread": false, "createdAt": 100, "updatedAt": 100],
        ]

        let client = DesktopClient(connection: DesktopConnection(
            name: "Local",
            host: "127.0.0.1",
            port: Int(server.port),
            icon: .laptop
        ))
        defer { client.stop() }

        client.start()
        try await waitUntil("synced") { client.hasSynced && client.supportsBots }

        // 1. Silent internal background wakeup run finishes without notifying the user -> stays read.
        server.broadcast(kind: "session:run-status", data: [
            "sessionId": "bot-sess-1", "runId": "bg-1", "status": "running", "updatedAt": 110,
        ])
        try await waitUntil("bg run running") { client.isRunning("bot-sess-1") }
        server.broadcast(kind: "session:stream-event", data: [
            "sessionId": "bot-sess-1",
            "runId": "bg-1",
            "event": [
                "type": "assistant-end",
                "entry": [
                    "id": "a-internal",
                    "kind": "assistant",
                    "visibility": "internal",
                    "status": "done",
                    "stopReason": "stop",
                    "createdAt": 115,
                    "content": [["type": "text", "text": "All healthy, setting timer."]],
                ],
            ],
        ])
        server.broadcast(kind: "session:run-status", data: [
            "sessionId": "bot-sess-1", "runId": "bg-1", "status": "idle", "updatedAt": 120,
        ])
        try await waitUntil("bg run idle") { !client.isRunning("bot-sess-1") }
        XCTAssertEqual(client.session(id: "bot-sess-1")?.unread, .read)

        // 2. Background run calls bot_notify_user successfully -> marks unread.
        server.broadcast(kind: "session:stream-event", data: [
            "sessionId": "bot-sess-1",
            "runId": "bg-2",
            "event": [
                "type": "tool-end",
                "toolCallId": "call-notify-1",
                "toolName": "bot_notify_user",
                "isError": false,
                "result": ["displayMetadata": ["message": "Disk usage exceeded 90%"]],
            ],
        ])
        try await waitUntil("marked unread from bot_notify_user") {
            client.session(id: "bot-sess-1")?.unread == .unread
        }

        // 3. Viewing the Bot session clears unread and persists unread=false to desktop.
        client.beginViewing(sessionId: "bot-sess-1")
        XCTAssertEqual(client.session(id: "bot-sess-1")?.unread, .read)
        try await waitUntil("persisted unread=false") {
            server.setMetaCalls.contains { $0["id"]?.stringValue == "bot-sess-1" && $0["unread"]?.boolValue == false }
        }
        client.endViewing(sessionId: "bot-sess-1")

        // 4. Subsequent remote unread=true broadcast after leaving must not be suppressed.
        server.broadcast(kind: "session:meta-updated", data: [
            "id": "bot-sess-1", "botId": "bot-1", "title": "Monitor", "unread": true, "createdAt": 100, "updatedAt": 200,
        ])
        try await waitUntil("subsequent remote unread accepted") {
            client.session(id: "bot-sess-1")?.unread == .unread
        }

        // 5. Preflight enhancement failure marks unviewed Bot session with error unread state.
        server.broadcast(kind: "session:stream-event", data: [
            "sessionId": "bot-sess-1",
            "runId": "bg-err",
            "event": [
                "type": "error",
                "preflightCode": "system_prompt_enhancement_failed",
                "message": "Enhancement failed",
            ],
        ])
        try await waitUntil("preflight error unread") {
            client.session(id: "bot-sess-1")?.unread == .error
        }
    }

    // MARK: - Bot Projection & Grouping

    func testBotProjectionHidesInternalTurnsSeparatesNotifyBubblesAndExtractsSegments() throws {
        let json: JSONValue = [
            // 1. Internal wakeup -> silent tool + bot_notify_user
            ["id": "u-wake-1", "kind": "user", "visibility": "internal", "createdAt": 10, "content": [["type": "text", "text": "[CPA Bot Initial Wakeup] ..."]]],
            [
                "id": "a-wake-1",
                "kind": "assistant",
                "visibility": "internal",
                "status": "done",
                "createdAt": 11,
                "content": [
                    ["type": "thinking", "thinking": "checking service"],
                    ["type": "text", "text": "internal monologue should be hidden"],
                    ["type": "toolCall", "id": "tc-timer", "name": "bot_set_timer", "arguments": ["delay_seconds": 60]],
                    ["type": "toolCall", "id": "tc-notify-1", "name": "bot_notify_user", "arguments": ["message": "First alert"]],
                ],
            ],
            ["id": "tr-notify-1", "kind": "toolResult", "toolCallId": "tc-notify-1", "toolName": "bot_notify_user", "createdAt": 12, "displayMetadata": ["message": "First alert"]],
            // 2. Second internal wakeup -> another bot_notify_user (must NOT merge with first!)
            ["id": "u-wake-2", "kind": "user", "visibility": "internal", "createdAt": 20, "content": [["type": "text", "text": "[CPA Bot Self-Trigger Wakeup] ..."]]],
            [
                "id": "a-wake-2",
                "kind": "assistant",
                "visibility": "internal",
                "status": "done",
                "createdAt": 21,
                "content": [
                    ["type": "toolCall", "id": "tc-notify-2", "name": "bot_notify_user", "arguments": ["message": "Second alert"]],
                ],
            ],
            ["id": "tr-notify-2", "kind": "toolResult", "toolCallId": "tc-notify-2", "toolName": "bot_notify_user", "createdAt": 22, "displayMetadata": ["message": "Second alert"]],
            // 3. Silent internal wakeup with no visible notification -> omitted completely
            ["id": "u-wake-3", "kind": "user", "visibility": "internal", "createdAt": 30, "content": [["type": "text", "text": "[CPA Bot Self-Trigger Wakeup] ..."]]],
            [
                "id": "a-wake-3",
                "kind": "assistant",
                "visibility": "internal",
                "status": "done",
                "createdAt": 31,
                "content": [
                    ["type": "text", "text": "Nothing to report"],
                    ["type": "toolCall", "id": "tc-timer-3", "name": "bot_set_timer", "arguments": ["delay_seconds": 120]],
                ],
            ],
            // 4. Visible user prompt + visible assistant reply with stripped middle tool call
            ["id": "u-visible", "kind": "user", "visibility": "visible", "createdAt": 40, "content": [["type": "text", "text": "What happened?"]]],
            [
                "id": "a-visible",
                "kind": "assistant",
                "visibility": "visible",
                "status": "done",
                "createdAt": 41,
                "content": [
                    ["type": "text", "text": "Part one."],
                    ["type": "toolCall", "id": "tc-mem", "name": "memories_search", "arguments": ["queries": ["disk"]]],
                    ["type": "text", "text": "Part two."],
                ],
            ],
        ]

        let entries = json.decodeList(ConversationEntry.self)
        let turns = BotProjection.groupTurns(entries, isRunActive: false)

        // Expected: notify bubble 1, notify bubble 2, user message, assistant reply bubble.
        XCTAssertEqual(turns.count, 4)

        guard case .assistant(let firstBubble) = turns[0],
              case .assistant(let secondBubble) = turns[1],
              case .user(let userTurn) = turns[2],
              case .assistant(let replyBubble) = turns[3]
        else {
            XCTFail("Unexpected turn structure: \(turns)")
            return
        }

        let firstSegments = BotProjection.extractBodySegments(messages: firstBubble.messages, of: firstBubble)
        XCTAssertEqual(firstSegments, [.notify(index: 0, id: "tc-notify-1", message: "First alert")])

        let secondSegments = BotProjection.extractBodySegments(messages: secondBubble.messages, of: secondBubble)
        XCTAssertEqual(secondSegments, [.notify(index: 0, id: "tc-notify-2", message: "Second alert")])

        XCTAssertEqual(userTurn.text, "What happened?")

        let replySegments = BotProjection.extractBodySegments(messages: replyBubble.messages, of: replyBubble)
        XCTAssertEqual(replySegments, [.text(index: 0, "Part one.\n\nPart two.")])
    }

    func testBotSilentInternalTurnDetection() {
        let silentEntries: JSONValue = [
            ["id": "u1", "kind": "user", "visibility": "internal", "createdAt": 10, "content": [["type": "text", "text": "wakeup"]]],
            ["id": "a1", "kind": "assistant", "visibility": "internal", "status": "streaming", "createdAt": 11, "content": [["type": "thinking", "thinking": "checking"]]],
        ]
        XCTAssertTrue(BotProjection.isSilentInternalTurn(
            entries: silentEntries.decodeList(ConversationEntry.self),
            isRunActive: true
        ))

        let visibleUserEntries: JSONValue = [
            ["id": "u1", "kind": "user", "visibility": "visible", "createdAt": 10, "content": [["type": "text", "text": "hello bot"]]],
        ]
        XCTAssertFalse(BotProjection.isSilentInternalTurn(
            entries: visibleUserEntries.decodeList(ConversationEntry.self),
            isRunActive: true
        ))

        let notifiedEntries: JSONValue = [
            ["id": "u1", "kind": "user", "visibility": "internal", "createdAt": 10, "content": [["type": "text", "text": "wakeup"]]],
            [
                "id": "a1",
                "kind": "assistant",
                "visibility": "internal",
                "status": "streaming",
                "createdAt": 11,
                "content": [["type": "toolCall", "id": "tc1", "name": "bot_notify_user", "arguments": ["message": "Alert!"]]],
            ],
        ]
        XCTAssertFalse(BotProjection.isSilentInternalTurn(
            entries: notifiedEntries.decodeList(ConversationEntry.self),
            isRunActive: true
        ))
    }

    func testBotHistoryReassemblesOlderPagesAndRefreshesAgentsWithoutHistory() async throws {
        let server = try MockBotDesktopServer { id, options in
            if id == "old-desktop" {
                let text = String(repeating: "x", count: 100_000)
                return ["entries": [["id": "legacy", "kind": "user", "content": [["type": "text", "text": .string(text)]]]]]
            }
            if options?["view"]?.stringValue == "subagents-v1" {
                return ["subAgents": [["id": "worker", "status": "completed", "updatedAt": 20]]]
            }
            guard options?["view"]?.stringValue == "bot-chat-v1" else { return .null }
            if options?["beforeIndex"]?.doubleValue == 2 {
                return ["entries": [
                    ["id": "wake", "kind": "user", "visibility": "internal"],
                    ["id": "notify", "kind": "assistant", "visibility": "internal", "content": [
                        ["type": "toolCall", "name": "bot_notify_user", "id": "t", "arguments": ["message": "wrong"]],
                    ]],
                ]]
            }
            return [
                "entries": [
                    ["id": "failure", "kind": "toolResult", "toolCallId": "t", "isError": true],
                    ["id": "answer", "kind": "assistant", "visibility": "visible", "content": [["type": "text", "text": "ready"]]],
                ],
                "subAgents": [["id": "worker", "status": "running", "updatedAt": 10]],
                "nextBeforeIndex": 2,
            ]
        }
        defer { server.stop() }
        let client = DesktopClient(connection: DesktopConnection(name: "Local", host: "127.0.0.1", port: Int(server.port), icon: .laptop))
        defer { client.stop() }
        client.start()
        try await waitUntil("connected") { client.isConnected }

        // A notification can arrive before session:listSessions identifies the Bot.
        let entries = try await client.loadEntries(sessionId: "bot")
        XCTAssertEqual(entries.map(\.id), ["wake", "notify", "failure", "answer"])
        let turns = BotProjection.groupTurns(entries, isRunActive: false)
        XCTAssertEqual(turns.count, 1)
        XCTAssertEqual(client.subAgent(parentSessionId: "bot", id: "worker")?.status, "running")
        try await client.refreshSubAgents(parentSessionId: "bot")
        XCTAssertEqual(client.subAgent(parentSessionId: "bot", id: "worker")?.status, "completed")
        let old = try await client.loadEntries(sessionId: "old-desktop")
        XCTAssertEqual(old.map(\.id), ["legacy"])
        XCTAssertEqual(old.first?.text.count, 100_000)
    }

    func testBotHistoryRestartsAfterEditAndIdentifiesColdNotification() async throws {
        let requests = OSAllocatedUnfairLock(initialState: 0)
        let server = try MockBotDesktopServer { _, options in
            let first = requests.withLock { count in
                count += 1
                return count == 1
            }
            if first {
                return ["botId": "b", "historyVersion": "old", "entries": [["id": "removed", "kind": "assistant"]], "nextBeforeIndex": 1]
            }
            if options?["beforeIndex"] != nil {
                return ["botId": "b", "historyVersion": "new", "entries": [["id": "edited", "kind": "user"]]]
            }
            return ["botId": "b", "historyVersion": "new", "entries": [["id": "edited", "kind": "user"], ["id": "fresh", "kind": "assistant"]]]
        }
        defer { server.stop() }
        let client = DesktopClient(connection: DesktopConnection(name: "Local", host: "127.0.0.1", port: Int(server.port), icon: .laptop))
        defer { client.stop() }
        client.start()
        try await waitUntil("synced") { client.hasSynced }
        let thread = ThreadModel(client: client, sessionId: "unlisted")
        thread.activate()
        defer { thread.deactivate() }
        try await waitUntil("history loaded") { !thread.isLoading }
        XCTAssertTrue(thread.isBotSession)
        XCTAssertEqual(thread.entries.map(\.id), ["edited", "fresh"])
    }

    func testReactivationWhileAHistoryLoadIsCancelled() async throws {
        let started = OSAllocatedUnfairLock(initialState: false)
        let resume = DispatchSemaphore(value: 0)
        let server = try MockBotDesktopServer { _, _ in
            let first = started.withLock { flag in
                defer { flag = true }
                return !flag
            }
            if first { _ = resume.wait(timeout: .now() + 3) }
            return ["entries": [["id": first ? "cancelled" : "current", "kind": "user"]]]
        }
        defer { server.stop() }
        let client = DesktopClient(connection: DesktopConnection(name: "Local", host: "127.0.0.1", port: Int(server.port), icon: .laptop))
        defer { client.stop() }
        client.start()
        try await waitUntil("synced") { client.hasSynced }
        let thread = ThreadModel(client: client, sessionId: "s")
        thread.activate()
        defer { thread.deactivate() }
        try await waitUntil("first request in flight") { started.withLock { $0 } }
        thread.deactivate()
        thread.activate()
        resume.signal()
        try await waitUntil("reactivated load completed", timeout: 1.5) { !thread.isLoading }
        XCTAssertEqual(thread.entries.first?.id, "current")
    }

    func testBotHistoryRejectsNonAdvancingCursorAndMissingPage() async throws {
        let server = try MockBotDesktopServer { id, options in
            if id == "missing", options?["beforeIndex"] != nil { return .null }
            return ["entries": [["id": "tail", "kind": "user"]], "nextBeforeIndex": 1]
        }
        defer { server.stop() }
        let client = DesktopClient(connection: DesktopConnection(name: "Local", host: "127.0.0.1", port: Int(server.port), icon: .laptop))
        defer { client.stop() }
        client.start()
        try await waitUntil("connected") { client.isConnected }
        for id in ["repeated", "missing"] {
            do {
                _ = try await client.loadEntries(sessionId: id)
                XCTFail("Must not replace a conversation with a partial snapshot")
            } catch {
                XCTAssertTrue(client.isConnected)
            }
        }
    }

    func testOnlyPersistentModelResolvesMissingEffortAndRevokedBotDoesNotDelegate() async throws {
        let server = try MockBotDesktopServer()
        defer { server.stop() }
        server.models = [["id": "m", "reasoningLevels": [["id": "persistent"]]]]
        server.appState = ["settings": ["reasoningLevel": "medium"]]
        server.sessions = [["id": "chat", "modelId": "m"]]
        let client = DesktopClient(connection: DesktopConnection(name: "Local", host: "127.0.0.1", port: Int(server.port), icon: .laptop))
        defer { client.stop() }
        client.start()
        try await waitUntil("synced") { client.hasSynced }
        let chat = ThreadModel(client: client, sessionId: "chat")
        try await chat.send("go", skillReferences: [])
        XCTAssertEqual(server.delegateRunCalls.last?["reasoningEffort"]?.stringValue, "persistent")
        let bot = try await client.createBot(CreateBotRequest(name: "Worker", modelId: "m", reasoningEffort: "persistent", systemPrompt: "Help"))
        server.models = [["id": "m", "reasoningLevels": [["id": "low"]]]]
        await client.resync()
        let thread = ThreadModel(client: client, sessionId: bot.sessionId)
        do {
            try await thread.send("go", skillReferences: [])
            XCTFail("The desktop Bot policy would override a local fallback")
        } catch {
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
        XCTAssertTrue(thread.entries.isEmpty)
        XCTAssertEqual(server.delegateRunCalls.count, 1)
    }

    func testPersistentFollowsModelSettingsAndBotConfiguration() async throws {
        let server = try MockBotDesktopServer()
        defer { server.stop() }
        server.models = [["id": "m", "reasoningLevels": [
            ["id": "persistent", "labelKey": "composer.reasoning.persistent", "requestValue": "persistent"],
            ["id": "low"],
        ]]]
        server.sessions = [["id": "bot", "botId": "b", "modelId": "m", "reasoningEffort": "persistent"]]
        let settings: JSONValue = ["m": ["enabledReasoningLevels": ["low"]]]
        server.appState = ["settings": ["reasoningLevel": "persistent", "modelSettings": ["enableAll": true, "models": settings]]]
        let client = DesktopClient(connection: DesktopConnection(name: "Local", host: "127.0.0.1", port: Int(server.port), icon: .laptop))
        defer { client.stop() }
        client.start()
        try await waitUntil("synced") { client.hasSynced }
        let model = try XCTUnwrap(client.model(id: "m"))
        XCTAssertEqual(client.preferredReasoning(for: model, projectId: nil), "persistent")
        server.appState = ["settings": ["reasoningLevel": "persistent", "modelSettings": ["enableAll": false, "models": settings]]]
        await client.resync()
        XCTAssertEqual(client.preferredReasoning(for: model, projectId: nil), "low")
        let bot = ThreadModel(client: client, sessionId: "bot")
        try await bot.send("hello", skillReferences: [])
        XCTAssertEqual(server.delegateRunCalls.last?["reasoningEffort"]?.stringValue, "persistent")
    }

    func testPersistentCatalogSelectionAndDelegatedRun() async throws {
        let server = try MockBotDesktopServer()
        defer { server.stop() }
        server.models = [
            ["id": "m", "reasoningLevels": [["id": "high"], ["id": "low"], ["id": "high"], ["id": "ultra"], ["id": "persistent"]]],
            ["id": "only", "reasoningLevels": [["id": "persistent"]]],
            ["id": "alias", "reasoningLevels": [["id": "low"], ["id": "special", "requestValue": "persistent"]]],
        ]
        let client = DesktopClient(connection: DesktopConnection(name: "Local", host: "127.0.0.1", port: Int(server.port), icon: .laptop))
        defer { client.stop() }
        client.start()
        try await waitUntil("synced") { client.hasSynced }
        let model = try XCTUnwrap(client.model(id: "m"))
        XCTAssertEqual(client.reasoningChoices(for: model).map(\.id), ["low", "high", "persistent"])
        XCTAssertEqual(client.preferredReasoning(for: model, projectId: nil), "high")
        XCTAssertEqual(client.preferredReasoning(for: client.model(id: "only"), projectId: nil), "persistent")
        XCTAssertEqual(client.preferredReasoning(for: client.model(id: "alias"), projectId: nil), "low")

        server.sessions = [["id": "chat", "modelId": "m", "reasoningEffort": "persistent", "updatedAt": 100]]
        await client.resync()
        XCTAssertEqual(client.preferredReasoning(for: model, projectId: nil), "persistent")
        let chat = ThreadModel(client: client, sessionId: "chat")
        try await chat.send("go", skillReferences: [])
        XCTAssertEqual(server.delegateRunCalls.last?["reasoningEffort"]?.stringValue, "persistent")
        server.models = [["id": "m", "reasoningLevels": [["id": "low"]]]]
        await client.resync()
        try await chat.send("continue", skillReferences: [])
        XCTAssertEqual(server.delegateRunCalls.last?["reasoningEffort"]?.stringValue, "low")
    }

    func testBotThreadModelSendsQueueFollowUpModeAndDisablesResume() async throws {
        let server = try MockBotDesktopServer()
        defer { server.stop() }

        server.bots = [
            [
                "id": "bot-1",
                "name": "Helper",
                "modelId": "gpt-6.3-astra",
                "reasoningEffort": "high",
                "systemPrompt": "Be helpful",
                "sessionId": "bot-sess-1",
                "status": "active",
                "timerSetInCurrentRun": false,
                "consecutiveFallbackFailures": 0,
                "workingDirectory": "/tmp/bots/bot-1",
                "createdAt": 100,
                "updatedAt": 100,
            ],
        ]
        server.sessions = [
            ["id": "bot-sess-1", "botId": "bot-1", "title": "Helper", "modelId": "gpt-6.3-astra", "reasoningEffort": "high", "createdAt": 100, "updatedAt": 100],
        ]

        let client = DesktopClient(connection: DesktopConnection(
            name: "Local",
            host: "127.0.0.1",
            port: Int(server.port),
            icon: .laptop
        ))
        defer { client.stop() }

        client.start()
        try await waitUntil("synced") { client.hasSynced && client.supportsBots }

        let model = ThreadModel(client: client, sessionId: "bot-sess-1")
        XCTAssertTrue(model.isBotSession)
        XCTAssertFalse(model.canResume)

        try await model.send("Status check?", skillReferences: [])
        let delegatePayload = try XCTUnwrap(server.delegateRunCalls.last)
        XCTAssertEqual(delegatePayload["sessionId"]?.stringValue, "bot-sess-1")
        XCTAssertEqual(delegatePayload["followUpMode"]?.stringValue, "queue")
        XCTAssertEqual(delegatePayload["modelId"]?.stringValue, "gpt-6.3-astra")
        XCTAssertEqual(delegatePayload["reasoningEffort"]?.stringValue, "high")
        XCTAssertTrue(delegatePayload["projectId"]?.isNull == true)

        // Remote deletion latches Bot identity, clears entries, and rejects subsequent sends.
        model.activate()
        defer { model.deactivate() }
        try await client.deleteBot(id: "bot-1")
        try await waitUntil("thread marked deleted") { model.isDeleted }
        XCTAssertTrue(model.isBotSession)
        XCTAssertTrue(model.entries.isEmpty)
        do {
            try await model.send("After deletion", skillReferences: [])
            XCTFail("Expected send on deleted Bot session to throw")
        } catch {
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
    }

    func testBotSessionNeverShowsContextUsageWhileRegularSessionRespectsPreference() async throws {
        let server = try MockBotDesktopServer { sessionId, _ in
            let entries: JSONValue = [
                ["id": "u-1", "kind": "user", "createdAt": 100, "content": [["type": "text", "text": "Hello"]]],
                [
                    "id": "a-1",
                    "kind": "assistant",
                    "status": "done",
                    "createdAt": 101,
                    "content": [["type": "text", "text": "Done"]],
                    "usage": ["totalTokens": 25000],
                ],
            ]
            if sessionId == "bot-sess-1" {
                return ["botId": "bot-1", "entries": entries]
            }
            if sessionId == "cold-bot-sess" {
                return ["botId": "bot-cold", "entries": entries]
            }
            return ["entries": entries]
        }
        defer { server.stop() }

        server.models = [
            ["id": "gpt-6.3-astra", "label": "GPT 6.3 Astra", "contextWindow": 100000],
        ]
        server.appState = [
            "settings": [
                "modelId": "gpt-6.3-astra",
                "bot": ["enabled": true],
            ],
        ]
        server.bots = [
            [
                "id": "bot-1",
                "name": "Helper",
                "modelId": "gpt-6.3-astra",
                "systemPrompt": "Be helpful",
                "sessionId": "bot-sess-1",
                "status": "active",
                "timerSetInCurrentRun": false,
                "consecutiveFallbackFailures": 0,
                "workingDirectory": "/tmp/bots/bot-1",
                "createdAt": 100,
                "updatedAt": 100,
            ],
        ]
        server.sessions = [
            ["id": "regular-sess", "title": "Regular", "modelId": "gpt-6.3-astra", "createdAt": 100, "updatedAt": 100],
            ["id": "bot-sess-1", "botId": "bot-1", "title": "Helper", "modelId": "gpt-6.3-astra", "createdAt": 100, "updatedAt": 100],
        ]

        let client = DesktopClient(connection: DesktopConnection(
            name: "Local",
            host: "127.0.0.1",
            port: Int(server.port),
            icon: .laptop
        ))
        defer { client.stop() }

        client.start()
        try await waitUntil("synced") { client.hasSynced && client.supportsBots }

        let regularModel = ThreadModel(client: client, sessionId: "regular-sess")
        regularModel.activate()
        defer { regularModel.deactivate() }
        try await waitUntil("regular entries loaded") { !regularModel.isLoading && !regularModel.entries.isEmpty }
        XCTAssertFalse(regularModel.isBotSession)
        XCTAssertEqual(regularModel.contextUsage ?? -1, 0.25, accuracy: 0.0001)
        XCTAssertEqual(
            ThreadView.resolvedContextUsageText(model: regularModel, showContextUsage: true),
            L10n.Thread.contextUsage(25)
        )
        XCTAssertNil(ThreadView.resolvedContextUsageText(model: regularModel, showContextUsage: false))

        let botModel = ThreadModel(client: client, sessionId: "bot-sess-1")
        botModel.activate()
        defer { botModel.deactivate() }
        try await waitUntil("bot entries loaded") { !botModel.isLoading && !botModel.entries.isEmpty }
        XCTAssertTrue(botModel.isBotSession)
        XCTAssertNil(botModel.contextUsage)
        XCTAssertNil(ThreadView.resolvedContextUsageText(model: botModel, showContextUsage: true))
        XCTAssertNil(ThreadView.resolvedContextUsageText(model: botModel, showContextUsage: false))

        // Live assistant updates carrying token usage still must not surface context usage for Bot sessions.
        server.broadcast(kind: "session:stream-event", data: [
            "sessionId": "bot-sess-1",
            "event": [
                "type": "assistant-end",
                "entry": [
                    "id": "a-live",
                    "kind": "assistant",
                    "status": "done",
                    "createdAt": 102,
                    "content": [["type": "text", "text": "Updated"]],
                    "usage": ["totalTokens": 50000],
                ],
            ],
        ])
        try await waitUntil("live bot entry received") { botModel.entries.contains { $0.id == "a-live" } }
        XCTAssertNil(botModel.contextUsage)
        XCTAssertNil(ThreadView.resolvedContextUsageText(model: botModel, showContextUsage: true))

        // Cold-opened Bot identified via snapshot botId also suppresses context usage.
        let coldBotModel = ThreadModel(client: client, sessionId: "cold-bot-sess")
        coldBotModel.activate()
        defer { coldBotModel.deactivate() }
        try await waitUntil("cold bot entries loaded") { !coldBotModel.isLoading && !coldBotModel.entries.isEmpty }
        XCTAssertTrue(coldBotModel.isBotSession)
        XCTAssertNil(coldBotModel.contextUsage)
        XCTAssertNil(ThreadView.resolvedContextUsageText(model: coldBotModel, showContextUsage: true))
    }

    func testChatSearchRespectsIncludeBotsFlag() {
        let json: JSONValue = [
            ["id": "s-regular", "title": "Regular Chat", "updatedAt": 100],
            ["id": "s-bot", "botId": "bot-1", "title": "Watcher Bot", "updatedAt": 200],
            ["id": "s-archived", "title": "Archived Bot", "botId": "bot-2", "archivedAt": 300, "updatedAt": 300],
        ]
        let sessions = json.decodeList(RemoteSession.self)

        XCTAssertEqual(ChatSearch.recent(sessions, includeBots: true).map(\.sessionId), ["s-bot", "s-regular"])
        XCTAssertEqual(ChatSearch.recent(sessions, includeBots: false).map(\.sessionId), ["s-regular"])

        XCTAssertEqual(ChatSearch.titleMatches(sessions, query: "Bot", includeBots: true).map(\.sessionId), ["s-bot"])
        XCTAssertTrue(ChatSearch.titleMatches(sessions, query: "Bot", includeBots: false).isEmpty)
    }

    // MARK: - Helpers

    private func waitUntil(_ description: String, timeout: TimeInterval = 4.0, condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() >= deadline {
                XCTFail("Timed out waiting for: \(description)")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

final class MockBotDesktopServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "test.mock-bot-desktop")
    private let listener: NWListener
    private let lock = OSAllocatedUnfairLock()
    private(set) var port: UInt16 = 0

    private var _projects: [JSONValue] = []
    private var _sessions: [JSONValue] = []
    private var _bots: [JSONValue] = []
    private var _activeRuns: [JSONValue] = []
    private var _models: [JSONValue] = []
    private var _appState: JSONValue = ["settings": ["bot": ["enabled": true]]]
    private var _supportsBotRpc = true
    private var _failingSetMetaSessionIds: Set<String> = []
    private var _setMetaCalls: [JSONValue] = []
    private var _delegateRunCalls: [JSONValue] = []
    private var wsConnections: [NWConnection] = []
    private var botCounter = 0

    var projects: [JSONValue] {
        get { lock.withLock { _projects } }
        set { lock.withLock { _projects = newValue } }
    }

    var sessions: [JSONValue] {
        get { lock.withLock { _sessions } }
        set { lock.withLock { _sessions = newValue } }
    }

    var bots: [JSONValue] {
        get { lock.withLock { _bots } }
        set { lock.withLock { _bots = newValue } }
    }

    var activeRuns: [JSONValue] {
        get { lock.withLock { _activeRuns } }
        set { lock.withLock { _activeRuns = newValue } }
    }

    var models: [JSONValue] {
        get { lock.withLock { _models } }
        set { lock.withLock { _models = newValue } }
    }

    var appState: JSONValue {
        get { lock.withLock { _appState } }
        set { lock.withLock { _appState = newValue } }
    }

    var supportsBotRpc: Bool {
        get { lock.withLock { _supportsBotRpc } }
        set { lock.withLock { _supportsBotRpc = newValue } }
    }

    var failingSetMetaSessionIds: Set<String> {
        get { lock.withLock { _failingSetMetaSessionIds } }
        set { lock.withLock { _failingSetMetaSessionIds = newValue } }
    }

    var setMetaCalls: [JSONValue] {
        lock.withLock { _setMetaCalls }
    }

    var delegateRunCalls: [JSONValue] {
        lock.withLock { _delegateRunCalls }
    }

    private let beforeMetaBroadcast: @Sendable () -> Void
    private let snapshot: @Sendable (String, JSONValue?) -> JSONValue

    init(
        snapshot: @escaping @Sendable (String, JSONValue?) -> JSONValue = { _, _ in .null },
        beforeMetaBroadcast: @escaping @Sendable () -> Void = {}
    ) throws {
        self.beforeMetaBroadcast = beforeMetaBroadcast
        self.snapshot = snapshot
        listener = try NWListener(using: .tcp, on: .any)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { [weak self] state in
            if case .ready = state {
                self?.port = self?.listener.port?.rawValue ?? 0
                ready.signal()
            }
        }
        listener.newConnectionHandler = { [weak self] conn in
            guard let self else { return }
            conn.start(queue: self.queue)
            self.readHTTPHeader(conn: conn, accumulated: Data())
        }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 3)
    }

    func stop() {
        let conns = lock.withLock { () -> [NWConnection] in
            let current = wsConnections
            wsConnections.removeAll()
            return current
        }
        for conn in conns {
            conn.cancel()
        }
        listener.cancel()
    }

    func broadcast(kind: String, data: JSONValue) {
        let event: JSONValue = [
            "type": "event",
            "event": [
                "kind": .string(kind),
                "data": data,
            ],
        ]
        guard let text = try? event.jsonString() else { return }
        let conns = lock.withLock { wsConnections }
        for conn in conns {
            sendWSText(conn: conn, text: text)
        }
    }

    private func readHTTPHeader(conn: NWConnection, accumulated: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = accumulated
            if let data { buffer.append(data) }
            if let range = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let headerText = String(decoding: buffer[..<range.lowerBound], as: UTF8.self)
                let remainder = Data(buffer[range.upperBound...])
                self.routeHTTP(conn: conn, headerText: headerText, remainder: remainder)
                return
            }
            if isComplete || error != nil {
                conn.cancel()
                return
            }
            self.readHTTPHeader(conn: conn, accumulated: buffer)
        }
    }

    private func routeHTTP(conn: NWConnection, headerText: String, remainder: Data) {
        let lines = headerText.components(separatedBy: "\r\n")
        let firstLine = lines.first ?? ""
        if firstLine.hasPrefix("GET /api/auth/status") {
            let body = Data(#"{"required":false,"authenticated":true}"#.utf8)
            let response = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
            conn.send(content: Data(response.utf8) + body, completion: .contentProcessed { _ in conn.cancel() })
            return
        }
        if firstLine.hasPrefix("GET /api/ws") {
            var secKey = ""
            for line in lines where line.lowercased().hasPrefix("sec-websocket-key:") {
                secKey = line.dropFirst("sec-websocket-key:".count).trimmingCharacters(in: .whitespaces)
            }
            let magic = secKey + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
            let accept = Data(Insecure.SHA1.hash(data: Data(magic.utf8))).base64EncodedString()
            let handshake = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"
            conn.send(content: Data(handshake.utf8), completion: .contentProcessed { [weak self] err in
                guard let self, err == nil else { return }
                self.lock.withLock { self.wsConnections.append(conn) }
                self.sendWSText(conn: conn, text: #"{"type":"hello","clientId":"mock-bot-c1"}"#)
                self.readWSLoop(conn: conn, buffer: remainder)
            })
            return
        }
        conn.cancel()
    }

    private func readWSLoop(conn: NWConnection, buffer: Data) {
        var current = buffer
        while let (opcode, payload, consumed) = Self.decodeClientWSFrame(current) {
            current.removeFirst(consumed)
            if opcode == 0x08 {
                conn.cancel()
                return
            }
            if opcode == 0x09 {
                sendWSFrame(conn: conn, opcode: 0x0A, payload: payload)
                continue
            }
            if opcode == 0x01, let rpc = JSONValue.parse(payload),
               rpc["type"]?.stringValue == "rpc",
               let id = rpc["id"]?.stringValue,
               let method = rpc["method"]?.stringValue
            {
                handleRpc(conn: conn, id: id, method: method, args: rpc["args"]?.arrayValue ?? [])
            }
        }
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data { current.append(data) }
            if isComplete || error != nil {
                conn.cancel()
                return
            }
            self.readWSLoop(conn: conn, buffer: current)
        }
    }

    private func handleRpc(conn: NWConnection, id: String, method: String, args: [JSONValue]) {
        func reply(_ result: JSONValue) {
            let msg: JSONValue = ["type": "rpc_result", "id": .string(id), "result": result]
            if let text = try? msg.jsonString() {
                sendWSText(conn: conn, text: text)
            }
        }
        func replyError(_ message: String) {
            let msg: JSONValue = ["type": "rpc_error", "id": .string(id), "error": ["message": .string(message)]]
            if let text = try? msg.jsonString() {
                sendWSText(conn: conn, text: text)
            }
        }

        if method.hasPrefix("bot:") && !supportsBotRpc {
            replyError("Unknown RPC method: \(method)")
            return
        }

        switch method {
        case "session:get":
            reply(snapshot(args.first?.stringValue ?? "", args.dropFirst().first))
        case "session:getActiveRuns":
            reply(.array(activeRuns))
        case "session:listSessions":
            reply(.array(sessions))
        case "kvstore:get":
            let key = args.first?.stringValue ?? ""
            switch key {
            case "projects": reply(.array(projects))
            case "cachedModels": reply(.array(models))
            case "app-state": reply(lock.withLock { _appState })
            default: reply(.null)
            }
        case "session:setMeta":
            guard let patch = args.first, let sid = patch["id"]?.stringValue else {
                replyError("missing id")
                return
            }
            if failingSetMetaSessionIds.contains(sid) {
                replyError("simulated archive failure")
                return
            }
            let merged = lock.withLock { () -> JSONValue in
                _setMetaCalls.append(patch)
                if let idx = _sessions.firstIndex(where: { $0["id"]?.stringValue == sid }),
                   var obj = _sessions[idx].objectValue,
                   let patchObj = patch.objectValue
                {
                    for (k, v) in patchObj { obj[k] = v }
                    let updated = JSONValue.object(obj)
                    _sessions[idx] = updated
                    return updated
                }
                return patch
            }
            beforeMetaBroadcast()
            broadcast(kind: "session:meta-updated", data: merged)
            reply(.null)
        case "session:delegateRun":
            if let req = args.first {
                lock.withLock { _delegateRunCalls.append(req) }
            }
            reply(.string("ok"))
        case "bot:list":
            reply(.array(bots))
        case "bot:create":
            guard let input = args.first else { replyError("missing input"); return }
            let (created, sessionMeta, allBots) = lock.withLock { () -> (JSONValue, JSONValue, [JSONValue]) in
                botCounter += 1
                let now = Double(1000 + botCounter)
                let botId = "bot-new-\(botCounter)"
                let sessionId = "bot-sess-new-\(botCounter)"
                let bot: JSONValue = [
                    "id": .string(botId),
                    "name": .string(input["name"]?.stringValue ?? ""),
                    "modelId": .string(input["modelId"]?.stringValue ?? ""),
                    "reasoningEffort": input["reasoningEffort"] ?? .null,
                    "systemPrompt": .string(input["systemPrompt"]?.stringValue ?? ""),
                    "sessionId": .string(sessionId),
                    "status": "active",
                    "pauseReason": .null,
                    "timerSetInCurrentRun": false,
                    "consecutiveFallbackFailures": 0,
                    "workingDirectory": .string("/tmp/bots/\(botId)"),
                    "createdAt": .number(now),
                    "updatedAt": .number(now),
                ]
                let meta: JSONValue = [
                    "id": .string(sessionId),
                    "botId": .string(botId),
                    "title": .string(input["name"]?.stringValue ?? ""),
                    "modelId": .string(input["modelId"]?.stringValue ?? ""),
                    "createdAt": .number(now),
                    "updatedAt": .number(now),
                ]
                _bots.append(bot)
                _sessions.append(meta)
                return (bot, meta, _bots)
            }
            broadcast(kind: "session:meta-updated", data: sessionMeta)
            broadcast(kind: "bot:updated", data: .array(allBots))
            reply(created)
        case "bot:update":
            guard args.count >= 2, let botId = args[0].stringValue, let patch = args[1].objectValue else {
                replyError("invalid update")
                return
            }
            let result: (JSONValue, [JSONValue])? = lock.withLock {
                guard let idx = _bots.firstIndex(where: { $0["id"]?.stringValue == botId }),
                      var obj = _bots[idx].objectValue
                else { return nil }
                for (k, v) in patch { obj[k] = v }
                let updated = JSONValue.object(obj)
                _bots[idx] = updated
                return (updated, _bots)
            }
            guard let (updated, allBots) = result else { replyError("not found"); return }
            broadcast(kind: "bot:updated", data: .array(allBots))
            reply(updated)
        case "bot:pause", "bot:resume":
            guard let botId = args.first?.stringValue else { replyError("missing id"); return }
            let isPause = method == "bot:pause"
            let result: (JSONValue, [JSONValue])? = lock.withLock {
                guard let idx = _bots.firstIndex(where: { $0["id"]?.stringValue == botId }),
                      var obj = _bots[idx].objectValue
                else { return nil }
                obj["status"] = .string(isPause ? "paused" : "active")
                obj["pauseReason"] = isPause ? .string("user") : .null
                let updated = JSONValue.object(obj)
                _bots[idx] = updated
                return (updated, _bots)
            }
            guard let (updated, allBots) = result else { replyError("not found"); return }
            broadcast(kind: "bot:updated", data: .array(allBots))
            reply(updated)
        case "bot:delete":
            guard let botId = args.first?.stringValue else { replyError("missing id"); return }
            let (removedSessionId, allBots) = lock.withLock { () -> (String?, [JSONValue]) in
                let sid = _bots.first(where: { $0["id"]?.stringValue == botId })?["sessionId"]?.stringValue
                _bots.removeAll { $0["id"]?.stringValue == botId }
                if let sid {
                    _sessions.removeAll { $0["id"]?.stringValue == sid }
                }
                return (sid, _bots)
            }
            if let sid = removedSessionId {
                broadcast(kind: "session:deleted", data: ["sessionId": .string(sid)])
            }
            broadcast(kind: "bot:updated", data: .array(allBots))
            reply(.null)
        default:
            reply(.null)
        }
    }

    private func sendWSText(conn: NWConnection, text: String) {
        sendWSFrame(conn: conn, opcode: 0x01, payload: Data(text.utf8))
    }

    private func sendWSFrame(conn: NWConnection, opcode: UInt8, payload: Data) {
        var frame = Data()
        frame.append(0x80 | (opcode & 0x0F))
        if payload.count < 126 {
            frame.append(UInt8(payload.count))
        } else if payload.count <= Int(UInt16.max) {
            frame.append(126)
            var len = UInt16(payload.count).bigEndian
            withUnsafeBytes(of: &len) { frame.append(contentsOf: $0) }
        } else {
            frame.append(127)
            var len = UInt64(payload.count).bigEndian
            withUnsafeBytes(of: &len) { frame.append(contentsOf: $0) }
        }
        frame.append(payload)
        conn.send(content: frame, completion: .contentProcessed { _ in })
    }

    private static func decodeClientWSFrame(_ data: Data) -> (opcode: UInt8, payload: Data, consumed: Int)? {
        guard data.count >= 2 else { return nil }
        let b0 = data[data.startIndex]
        let b1 = data[data.startIndex + 1]
        let opcode = b0 & 0x0F
        let masked = (b1 & 0x80) != 0
        var length = UInt64(b1 & 0x7F)
        var offset = 2
        if length == 126 {
            guard data.count >= offset + 2 else { return nil }
            length = (UInt64(data[data.startIndex + offset]) << 8) | UInt64(data[data.startIndex + offset + 1])
            offset += 2
        } else if length == 127 {
            guard data.count >= offset + 8 else { return nil }
            length = 0
            for i in 0..<8 {
                length = (length << 8) | UInt64(data[data.startIndex + offset + i])
            }
            offset += 8
        }
        var maskKey = [UInt8]()
        if masked {
            guard data.count >= offset + 4 else { return nil }
            maskKey = Array(data[(data.startIndex + offset)..<(data.startIndex + offset + 4)])
            offset += 4
        }
        guard data.count >= offset + Int(length) else { return nil }
        var payload = Data(data[(data.startIndex + offset)..<(data.startIndex + offset + Int(length))])
        if masked {
            for i in 0..<payload.count {
                payload[payload.startIndex + i] ^= maskKey[i % 4]
            }
        }
        return (opcode, payload, offset + Int(length))
    }
}
