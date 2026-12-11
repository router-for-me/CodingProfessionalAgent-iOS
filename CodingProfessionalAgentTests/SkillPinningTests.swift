import CryptoKit
import Foundation
import Network
import os
import SwiftUI
import UIKit
import XCTest
@testable import CodingProfessionalAgent

@MainActor
final class SkillPinningTests: XCTestCase {
    func testRemoteDefaultsParsesAndNormalizesPinnedSkills() {
        let appState: JSONValue = [
            "settings": [
                "skills": [
                    "defaultMode": "auto",
                    "trigger": "$",
                    "skills": [
                        "disabled-pin": "disabled",
                    ],
                    "pinnedSkills": [
                        "  gh-issue  ",
                        "fix-issue",
                        "GH-ISSUE",
                        "",
                        "   ",
                        .number(42),
                        .null,
                    ],
                ],
            ],
        ]

        let defaults = RemoteDefaults(appState: appState)
        XCTAssertEqual(defaults.pinnedSkills, Set(["gh-issue", "fix-issue"]))
        XCTAssertTrue(defaults.isSkillPinned("gh-issue"))
        XCTAssertTrue(defaults.isSkillPinned("GH-Issue"))
        XCTAssertTrue(defaults.isSkillPinned("  FIX-ISSUE  "))
        XCTAssertFalse(defaults.isSkillPinned("other-skill"))
        XCTAssertFalse(defaults.isSkillPinned("   "))
        XCTAssertFalse(defaults.isSkillEnabled("disabled-pin"))

        // Older desktops without `pinnedSkills` decode cleanly with an empty set.
        let legacyState: JSONValue = [
            "settings": [
                "skills": [
                    "defaultMode": "auto",
                    "trigger": "/",
                ],
            ],
        ]
        let legacyDefaults = RemoteDefaults(appState: legacyState)
        XCTAssertTrue(legacyDefaults.pinnedSkills.isEmpty)
        XCTAssertEqual(legacyDefaults.skillTrigger, .slash)
    }

    func testComposerMenuPreservesPinnedFirstOrderAcrossAllTriggersAndQueries() {
        let skills = [
            RemoteSkill(name: "issue-hot", description: "Hot unpinned", filePath: "/skills/issue-hot/SKILL.md", isPinned: false),
            RemoteSkill(name: "issue-high-pin", description: "High pinned", filePath: "/skills/issue-high-pin/SKILL.md", isPinned: true),
            RemoteSkill(name: "issue-low-pin", description: "Low pinned", filePath: "/skills/issue-low-pin/SKILL.md", isPinned: true),
            RemoteSkill(name: "other-pin", description: "Other pinned", filePath: "/skills/other-pin/SKILL.md", isPinned: true),
        ]
        let commands = [
            SlashCommand.model(current: "gpt-6", action: {}),
            SlashCommand.compact(action: {}),
        ]

        // "$" trigger with filter keeps pinned items ahead of unpinned items.
        let dollarItems = ComposerMenu.items(
            for: ComposerDraft(text: "$issue"),
            commands: commands,
            skills: skills,
            trigger: .dollar
        )
        XCTAssertEqual(dollarItems.map(\.id), ["skill:issue-high-pin", "skill:issue-low-pin", "skill:issue-hot"])
        XCTAssertEqual(dollarItems.map(\.isPinned), [true, true, false])

        // "#" trigger follows the same pinned-first ordering.
        let hashItems = ComposerMenu.items(
            for: ComposerDraft(text: "use #"),
            commands: commands,
            skills: skills,
            trigger: .hash
        )
        XCTAssertEqual(hashItems.map(\.id), ["skill:issue-high-pin", "skill:issue-low-pin", "skill:other-pin", "skill:issue-hot"])
        XCTAssertEqual(hashItems.map(\.isPinned), [true, true, true, false])

        // "/" trigger at draft start shows commands first, then pinned skills, then unpinned skills.
        let slashStartItems = ComposerMenu.items(
            for: ComposerDraft(text: "/"),
            commands: commands,
            skills: skills,
            trigger: .slash
        )
        XCTAssertEqual(
            slashStartItems.map(\.id),
            ["command:model", "command:compact", "skill:issue-high-pin", "skill:issue-low-pin", "skill:other-pin", "skill:issue-hot"]
        )
        XCTAssertEqual(slashStartItems.map(\.isPinned), [false, false, true, true, true, false])

        // "/" trigger mid-sentence lists only skills with pinned skills first.
        let slashMidItems = ComposerMenu.items(
            for: ComposerDraft(text: "run /issue"),
            commands: commands,
            skills: skills,
            trigger: .slash
        )
        XCTAssertEqual(slashMidItems.map(\.id), ["skill:issue-high-pin", "skill:issue-low-pin", "skill:issue-hot"])
        XCTAssertEqual(slashMidItems.map(\.isPinned), [true, true, false])

        // Active skill menu detection across triggers.
        XCTAssertTrue(ComposerMenu.isSkillMenuActive(for: ComposerDraft(text: "$"), trigger: .dollar))
        XCTAssertTrue(ComposerMenu.isSkillMenuActive(for: ComposerDraft(text: "hi #gh"), trigger: .hash))
        XCTAssertFalse(ComposerMenu.isSkillMenuActive(for: ComposerDraft(text: "/model"), trigger: .dollar))
        XCTAssertTrue(ComposerMenu.isSkillMenuActive(for: ComposerDraft(text: "/"), trigger: .slash))
        XCTAssertTrue(ComposerMenu.isSkillMenuActive(for: ComposerDraft(text: "run /"), trigger: .slash))
        XCTAssertFalse(ComposerMenu.isSkillMenuActive(for: ComposerDraft(text: "plain text"), trigger: .dollar))
    }

    func testDesktopClientSortsPinnedSkillsFirstByUsageDescendingAndRefreshesDesktopChanges() async throws {
        let server = try MockSkillDesktopServer(
            pinnedSkills: ["zeta", "delta", "GAMMA", "disabled-pin"],
            skillModes: ["disabled-pin": "disabled"],
            usageCounts: [
                "alpha": 500,
                "beta": 300,
                "gamma": 20,
                "zeta": 5,
                "delta": 5,
                "disabled-pin": 999,
            ],
            skills: [
                ("zeta", "Zeta skill"),
                ("alpha", "Alpha skill"),
                ("beta", "Beta skill"),
                ("gamma", "Gamma skill"),
                ("delta", "Delta skill"),
                ("disabled-pin", "Disabled pinned skill"),
            ]
        )
        defer { server.stop() }

        let connection = DesktopConnection(
            id: UUID(),
            name: "Skill Mac",
            host: "127.0.0.1",
            port: Int(server.port),
            icon: .laptop,
            isEnabled: true
        )
        let client = DesktopClient(connection: connection)
        defer { client.stop() }
        client.start()

        let syncDeadline = Date().addingTimeInterval(5)
        while (!client.hasSynced || client.skillUsageCounts.isEmpty) && Date() < syncDeadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(client.hasSynced)
        XCTAssertEqual(client.skillUsageCounts["alpha"], 500)

        await client.loadSkills(projectPath: nil)

        // Pinned skills always come first sorted by usage descending, then name ascending;
        // disabled skills are excluded even when listed in pinnedSkills.
        let initialSkills = client.skills(forProjectPath: nil)
        XCTAssertEqual(initialSkills.map(\.name), ["gamma", "delta", "zeta", "alpha", "beta"])
        XCTAssertEqual(initialSkills.map(\.isPinned), [true, true, true, false, false])

        // Simulate updating pinned skills on the desktop settings page.
        server.updatePinnedSkills(["beta", "delta"])
        client.refreshDefaults(minimumInterval: 0)

        let refreshDeadline = Date().addingTimeInterval(3)
        while client.defaults.pinnedSkills != Set(["beta", "delta"]) && Date() < refreshDeadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(client.defaults.pinnedSkills, Set(["beta", "delta"]))

        let updatedSkills = client.skills(forProjectPath: nil)
        XCTAssertEqual(updatedSkills.map(\.name), ["beta", "delta", "alpha", "gamma", "zeta"])
        XCTAssertEqual(updatedSkills.map(\.isPinned), [true, true, false, false, false])
    }

    func testComposerSuggestionMenuRendersPinnedIndicatorAndHotSwitchesLanguage() throws {
        let manager = LocalizationManager.shared
        let previousLanguage = manager.language
        defer {
            manager.language = previousLanguage
        }
        manager.language = .english

        let items = [
            ComposerMenuItem(target: .skill(RemoteSkill(
                name: "gh-issue",
                description: "Inspect GitHub issues",
                filePath: "/skills/gh-issue/SKILL.md",
                isPinned: true
            ))),
            ComposerMenuItem(target: .skill(RemoteSkill(
                name: "fix-issue",
                description: "Fix an issue",
                filePath: "/skills/fix-issue/SKILL.md",
                isPinned: false
            ))),
        ]

        struct MenuHost: View {
            @State private var localization = LocalizationManager.shared
            let items: [ComposerMenuItem]

            var body: some View {
                ComposerSuggestionMenu(items: items, onSelect: { _ in })
                    .padding()
                    .environment(\.locale, localization.effectiveLocale)
            }
        }

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 400)
        window.rootViewController = UIHostingController(rootView: MenuHost(items: items))
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        struct AccessibilityNode: CustomStringConvertible {
            let identifier: String
            let label: String
            let value: String
            var description: String { "(id=\(identifier), label=\(label), value=\(value))" }
        }

        func collectAccessibilityNodes() -> [AccessibilityNode] {
            var nodes: [AccessibilityNode] = []
            var visited = Set<ObjectIdentifier>()
            func visit(_ object: AnyObject) {
                let id = ObjectIdentifier(object)
                guard visited.insert(id).inserted else { return }
                if let nsObject = object as? NSObject {
                    let identifier = (nsObject as? UIAccessibilityIdentification)?.accessibilityIdentifier ?? ""
                    let label = nsObject.accessibilityLabel ?? (nsObject as? UILabel)?.text ?? ""
                    let value = nsObject.accessibilityValue ?? ""
                    if !identifier.isEmpty || !label.isEmpty || !value.isEmpty {
                        nodes.append(AccessibilityNode(identifier: identifier, label: label, value: value))
                    }
                    if let elements = nsObject.accessibilityElements {
                        for element in elements {
                            visit(element as AnyObject)
                        }
                    }
                    let count = nsObject.accessibilityElementCount()
                    if count != NSNotFound && count > 0 {
                        for index in 0..<count {
                            if let child = nsObject.accessibilityElement(at: index) as AnyObject? {
                                visit(child)
                            }
                        }
                    }
                }
                if let view = object as? UIView {
                    guard !view.isHidden, view.alpha > 0.01 else { return }
                    for subview in view.subviews {
                        visit(subview)
                    }
                }
            }
            visit(window)
            return nodes
        }

        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        window.layoutIfNeeded()
        let englishNodes = collectAccessibilityNodes()
        XCTAssertTrue(
            englishNodes.contains(where: { $0.label.contains("Gh Issue") && $0.label.contains("Skill") && $0.value == "Pinned" }),
            "Expected pinned indicator value in English, got: \(englishNodes)"
        )
        XCTAssertTrue(
            englishNodes.contains(where: { $0.label.contains("Fix Issue") && $0.value.isEmpty }),
            "Unpinned skill must not carry pinned indicator value, got: \(englishNodes)"
        )

        manager.language = .simplifiedChinese
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        window.layoutIfNeeded()
        let chineseNodes = collectAccessibilityNodes()
        XCTAssertTrue(
            chineseNodes.contains(where: { $0.label.contains("Gh Issue") && $0.label.contains("技能") && $0.value == "已置顶" }),
            "Expected pinned indicator value in Simplified Chinese, got: \(chineseNodes)"
        )
        XCTAssertTrue(
            chineseNodes.contains(where: { $0.label.contains("Fix Issue") && $0.label.contains("技能") && $0.value.isEmpty }),
            "Unpinned skill must stay unpinned after language switch, got: \(chineseNodes)"
        )
    }
}

private final class MockSkillDesktopServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "test.mock-skill-desktop")
    private let listener: NWListener
    private let lock = OSAllocatedUnfairLock(initialState: State())
    private(set) var port: UInt16 = 0

    private struct State {
        var pinnedSkills: [String] = []
        var skillModes: [String: String] = [:]
        var usageCounts: [String: Int] = [:]
        var skills: [(name: String, description: String)] = []
    }

    init(
        pinnedSkills: [String],
        skillModes: [String: String],
        usageCounts: [String: Int],
        skills: [(String, String)]
    ) throws {
        lock.withLock { state in
            state.pinnedSkills = pinnedSkills
            state.skillModes = skillModes
            state.usageCounts = usageCounts
            state.skills = skills
        }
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
            self.readHTTP(conn: conn, buffer: Data())
        }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 3)
    }

    func updatePinnedSkills(_ pinnedSkills: [String]) {
        lock.withLock { state in
            state.pinnedSkills = pinnedSkills
        }
    }

    func stop() {
        listener.cancel()
    }

    private func readHTTP(conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            if let range = buf.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buf[..<range.lowerBound], as: UTF8.self)
                let lines = head.components(separatedBy: "\r\n")
                let requestLine = lines.first ?? ""
                let path = requestLine.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                if path.hasPrefix("/api/ws") {
                    var key = ""
                    for line in lines.dropFirst() {
                        if let colon = line.firstIndex(of: ":") {
                            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                            if name == "sec-websocket-key" {
                                key = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                            }
                        }
                    }
                    let accept = Data(Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8)))
                        .base64EncodedString()
                    let upgrade = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"
                    let leftover = Data(buf[range.upperBound...])
                    conn.send(content: Data(upgrade.utf8), completion: .contentProcessed { [weak self] _ in
                        guard let self else { return }
                        if let hello = try? JSONValue.object([
                            "type": "hello",
                            "clientId": "mock-skill-desktop",
                        ]).jsonString() {
                            self.sendWSText(conn: conn, text: hello)
                        }
                        self.readWSLoop(conn: conn, buffer: leftover)
                    })
                    return
                }
                if path.hasPrefix("/api/auth/status") {
                    let body = #"{"required":false,"authenticated":true}"#
                    let resp = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                    conn.send(content: Data(resp.utf8), completion: .contentProcessed { _ in
                        conn.cancel()
                    })
                    return
                }
                let resp = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                conn.send(content: Data(resp.utf8), completion: .contentProcessed { _ in
                    conn.cancel()
                })
                return
            }
            if isComplete || error != nil {
                conn.cancel()
                return
            }
            self.readHTTP(conn: conn, buffer: buf)
        }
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
            if opcode == 0x01,
               let rpc = JSONValue.parse(payload),
               rpc["type"]?.stringValue == "rpc",
               let id = rpc["id"]?.stringValue,
               let method = rpc["method"]?.stringValue
            {
                let args = rpc["args"]?.arrayValue ?? []
                let result = handleRPC(method: method, args: args)
                let reply: JSONValue = ["type": "rpc_result", "id": .string(id), "result": result]
                if let text = try? reply.jsonString() {
                    sendWSText(conn: conn, text: text)
                }
            }
        }
        let leftover = current
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                var next = leftover
                next.append(data)
                self.readWSLoop(conn: conn, buffer: next)
                return
            }
            if isComplete || error != nil {
                conn.cancel()
            }
        }
    }

    private func handleRPC(method: String, args: [JSONValue]) -> JSONValue {
        let snapshot = lock.withLock { $0 }
        switch method {
        case "session:getActiveRuns", "session:listSessions":
            return .array([])
        case "kvstore:get":
            let key = args.first?.stringValue ?? ""
            if key == "projects" || key == "cachedModels" {
                return .array([])
            }
            if key == "app-state" {
                var modes: [String: JSONValue] = [:]
                for (name, mode) in snapshot.skillModes {
                    modes[name] = .string(mode)
                }
                return [
                    "settings": [
                        "skills": [
                            "defaultMode": "auto",
                            "trigger": "$",
                            "skills": .object(modes),
                            "pinnedSkills": .array(snapshot.pinnedSkills.map(JSONValue.string)),
                        ],
                    ],
                ]
            }
            return .null
        case "session:queryMetrics":
            let topSkills = snapshot.usageCounts.map { name, count -> JSONValue in
                ["name": .string(name), "count": .number(Double(count))]
            }
            return ["summary": ["topSkills": .array(topSkills)]]
        case "native:runtimeInfo":
            return [
                "homeDir": "/mock-home",
                "appConfigDirName": ".coding-professional-agent",
            ]
        case "native:readDir":
            let dir = args.first?.stringValue ?? ""
            if dir == "/mock-home/.coding-professional-agent/skills" {
                return .array(snapshot.skills.map { skill in
                    [
                        "name": .string(skill.name),
                        "isDir": .bool(true),
                        "isSymbolicLink": .bool(false),
                    ]
                })
            }
            return .array([])
        case "native:readFileIfExists":
            let path = args.first?.stringValue ?? ""
            for skill in snapshot.skills {
                if path == "/mock-home/.coding-professional-agent/skills/\(skill.name)/SKILL.md" {
                    let markdown = "---\nname: \(skill.name)\ndescription: \(skill.description)\n---\nBody"
                    return ["dataBase64": .string(Data(markdown.utf8).base64EncodedString())]
                }
            }
            return .null
        default:
            return .null
        }
    }

    private func sendWSText(conn: NWConnection, text: String) {
        sendWSFrame(conn: conn, opcode: 0x01, payload: Data(text.utf8))
    }

    private func sendWSFrame(conn: NWConnection, opcode: UInt8, payload: Data) {
        var frame = Data([0x80 | opcode])
        if payload.count < 126 {
            frame.append(UInt8(payload.count))
        } else if payload.count <= 65535 {
            frame.append(126)
            frame.append(UInt8((payload.count >> 8) & 0xFF))
            frame.append(UInt8(payload.count & 0xFF))
        } else {
            frame.append(127)
            for shift in stride(from: 56, through: 0, by: -8) {
                frame.append(UInt8((UInt64(payload.count) >> shift) & 0xFF))
            }
        }
        frame.append(payload)
        conn.send(content: frame, completion: .contentProcessed { _ in })
    }

    private static func decodeClientWSFrame(_ data: Data) -> (opcode: UInt8, payload: Data, consumed: Int)? {
        let bytes = [UInt8](data)
        guard bytes.count >= 2 else { return nil }
        let opcode = bytes[0] & 0x0F
        let masked = (bytes[1] & 0x80) != 0
        var length = Int(bytes[1] & 0x7F)
        var offset = 2
        if length == 126 {
            guard bytes.count >= offset + 2 else { return nil }
            length = (Int(bytes[offset]) << 8) | Int(bytes[offset + 1])
            offset += 2
        } else if length == 127 {
            guard bytes.count >= offset + 8 else { return nil }
            var big: UInt64 = 0
            for idx in 0..<8 {
                big = (big << 8) | UInt64(bytes[offset + idx])
            }
            guard big <= UInt64(Int.max) else { return nil }
            length = Int(big)
            offset += 8
        }
        var mask = [UInt8](repeating: 0, count: 4)
        if masked {
            guard bytes.count >= offset + 4 else { return nil }
            mask = Array(bytes[offset..<(offset + 4)])
            offset += 4
        }
        guard bytes.count >= offset + length else { return nil }
        var payload = Data(bytes[offset..<(offset + length)])
        if masked {
            for idx in 0..<payload.count {
                payload[idx] ^= mask[idx % 4]
            }
        }
        return (opcode, payload, offset + length)
    }
}
