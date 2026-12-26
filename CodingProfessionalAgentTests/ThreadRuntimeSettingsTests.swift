import SwiftUI
import UIKit
import XCTest
@testable import CodingProfessionalAgent

@MainActor
final class ThreadRuntimeSettingsTests: XCTestCase {
    func testIdleSpeedEditAfterRunEndsDoesNotRestoreStaleModelOrReasoning() throws {
        let initial = ThreadRuntimeSelection(modelId: "orchid", reasoning: "high")
        var edited = initial
        edited.speed = .fast
        let remote: JSONValue = ["id": "lily", "supportsFast": true, "reasoningLevels": [["id": "low"]]]
        let changes = try XCTUnwrap(edited.changes(
            from: initial, target: remote.decode(RemoteModel.self), currentSpeed: .standard
        ))
        XCTAssertNil(changes.modelId)
        XCTAssertNil(changes.reasoningEffort)
        XCTAssertEqual(changes.speed, "fast")

        let standardOnly: JSONValue = ["id": "tulip", "supportsFast": false]
        XCTAssertNil(edited.changes(from: initial, target: try standardOnly.decode(RemoteModel.self), currentSpeed: .standard))
    }

    func testSwitchToStandardOnlyModelNormalizesLateRemoteSpeed() throws {
        let initial = ThreadRuntimeSelection(modelId: "orchid", reasoning: "high")
        let edited = ThreadRuntimeSelection(modelId: "tulip")
        let entry: JSONValue = ["id": "tulip", "supportsFast": false]
        let changes = try XCTUnwrap(edited.changes(
            from: initial, target: entry.decode(RemoteModel.self), currentSpeed: .fast
        ))
        XCTAssertEqual(changes.modelId, "tulip")
        XCTAssertEqual(changes.reasoningEffort, "off")
        XCTAssertEqual(changes.speed, "standard")
    }

    func testRunningSheetAllowsSpeedButKeepsModelLockedWithoutReasoningLevels() async throws {
        try await withRunningThread(hasReasoning: false) { window, _, server in
            let speed = try await waitForButton(in: window, named: L10n.Advanced.speed)
            let model = try XCTUnwrap(button(in: window, named: L10n.Advanced.model))
            XCTAssertTrue(model.accessibilityTraits.contains(.notEnabled))
            XCTAssertFalse(speed.accessibilityTraits.contains(.notEnabled))
            XCTAssertTrue(speed.accessibilityActivate())
            let fast = try await waitForButton(in: window, named: SpeedMode.fast.title)
            XCTAssertFalse(fast.accessibilityTraits.contains(.notEnabled))
            XCTAssertTrue(server.setMetaCalls.isEmpty)
        }
    }

    func testOpenSheetKeepsTheLiveSpeedWhenRunEnds() async throws {
        try await withRunningThread { window, client, server in
            let reasoning = try await waitForButton(in: window, named: ReasoningChoice.title(for: "high"))
            XCTAssertTrue(reasoning.accessibilityActivate())
            let speed = try await waitForButton(in: window, named: L10n.Advanced.speed)
            XCTAssertTrue(speed.accessibilityLabel?.contains(SpeedMode.standard.title) == true)
            let remote: JSONValue = ["id": "chat", "modelId": "orchid", "reasoningEffort": "high", "speed": "fast"]
            server.sessions = [remote]
            server.broadcast(kind: "session:meta-updated", data: remote)
            try await waitUntil {
                button(in: window, named: L10n.Advanced.speed)?.accessibilityLabel?.contains(SpeedMode.fast.title) == true
            }
            server.activeRuns = []
            server.broadcast(kind: "session:run-status", data: [
                "sessionId": "chat", "runId": "run", "status": "idle", "updatedAt": 120,
            ])
            try await waitUntil {
                !client.isRunning("chat") &&
                    button(in: window, named: L10n.Advanced.model)?.accessibilityTraits.contains(.notEnabled) == false
            }
            let unlockedSpeed = try XCTUnwrap(button(in: window, named: L10n.Advanced.speed))
            XCTAssertTrue(unlockedSpeed.accessibilityLabel?.contains(SpeedMode.fast.title) == true)

            // A late confirmation or rollback must not leave a stale speed in the now idle sheet.
            server.broadcast(kind: "session:meta-updated", data: [
                "id": "chat", "modelId": "orchid", "reasoningEffort": "high", "speed": "standard",
            ])
            try await waitUntil {
                button(in: window, named: L10n.Advanced.speed)?.accessibilityLabel?.contains(SpeedMode.standard.title) == true
            }
            XCTAssertTrue(server.setMetaCalls.isEmpty)
        }
    }

    func testRunningModelWithoutFastHidesSpeedAndKeepsReasoningAvailable() async throws {
        try await withRunningThread(supportsFast: false) { window, _, _ in
            let reasoning = try await waitForButton(in: window, named: ReasoningChoice.title(for: "high"))
            XCTAssertNil(button(in: window, named: L10n.Composer.fastTitle))
            XCTAssertTrue(reasoning.accessibilityActivate())
            let picker = try await waitForButton(in: window, named: L10n.Advanced.reasoning)
            XCTAssertFalse(picker.accessibilityTraits.contains(.notEnabled))
            XCTAssertNil(button(in: window, named: L10n.Advanced.speed))
        }
    }

    func testRunningComposerTogglesOnlySessionSpeedAndReflectsDesktopUpdates() async throws {
        try await withRunningThread { window, client, server in
            let fast = try await waitForButton(in: window, named: L10n.Composer.fastTitle)
            XCTAssertEqual(fast.accessibilityValue, SpeedMode.standard.title)
            XCTAssertTrue(fast.accessibilityActivate())
            try await waitUntil { client.session(id: "chat")?.speed == "fast" }
            XCTAssertEqual(server.setMetaCalls, [["id": "chat", "speed": "fast"]])

            for speed in ["standard", "max"] {
                let remote: JSONValue = ["id": "chat", "modelId": "orchid", "reasoningEffort": "low", "speed": .string(speed)]
                server.sessions = [remote]
                server.broadcast(kind: "session:meta-updated", data: remote)
                let expected = speed == "standard" ? SpeedMode.standard : .fast
                try await waitUntil {
                    client.session(id: "chat")?.speed == speed &&
                        button(in: window, named: L10n.Composer.fastTitle)?.accessibilityValue == expected.title
                }
            }
            let standard = try XCTUnwrap(button(in: window, named: L10n.Composer.fastTitle))
            XCTAssertTrue(standard.accessibilityActivate())
            try await waitUntil { client.session(id: "chat")?.speed == "standard" }
            XCTAssertEqual(server.setMetaCalls.last, ["id": "chat", "speed": "standard"])
            XCTAssertEqual(client.session(id: "chat")?.reasoningEffort, "low")
            XCTAssertEqual(client.defaults.speed, "fast")
            XCTAssertTrue(client.isRunning("chat"))
        }
    }

    func testFollowUpWaitsForRunningSpeedShortcutConfirmation() async throws {
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        try await withRunningThread(openControls: false, beforeMetaBroadcast: {
            _ = gate.wait(timeout: .now() + 5)
        }) { window, client, server in
            @MainActor func editor(in view: UIView) -> ChipTextView? {
                if let input = view as? ChipTextView { return input }
                for child in view.subviews {
                    if let input = editor(in: child) { return input }
                }
                return nil
            }
            let input = try XCTUnwrap(editor(in: window))
            XCTAssertTrue(input.becomeFirstResponder())
            input.insertText("/fast")
            let shortcut = try await waitForButton(in: window, named: L10n.Composer.fastTitle)
            XCTAssertTrue(shortcut.accessibilityActivate())
            try await waitUntil { server.setMetaCalls.count == 1 && input.text.isEmpty }
            input.insertText("Continue")
            let send = try await waitForButton(in: window, named: L10n.Composer.send)
            XCTAssertTrue(send.accessibilityActivate())
            try await waitUntil { input.text.isEmpty }
            XCTAssertEqual(client.session(id: "chat")?.speed, "standard")
            gate.signal()
            try await waitUntil { server.delegateRunCalls.count == 1 }
            XCTAssertEqual(server.delegateRunCalls.first?["speed"]?.stringValue, "fast")
        }
    }

    func testFailedSpeedChangeRestoresTheConfirmedSpeed() async throws {
        try await withRunningThread { window, client, server in
            server.failingSetMetaSessionIds = ["chat"]
            let fast = try await waitForButton(in: window, named: L10n.Composer.fastTitle)
            XCTAssertTrue(fast.accessibilityActivate())
            try await waitUntil { window.rootViewController?.presentedViewController is UIAlertController }
            let restored = try XCTUnwrap(button(in: window, named: L10n.Composer.fastTitle))
            XCTAssertEqual(restored.accessibilityValue, SpeedMode.standard.title)
            XCTAssertEqual(client.session(id: "chat")?.speed, "standard")
        }
    }

    func testRapidSpeedChangesAreAppliedInTapOrder() async throws {
        try await withRunningThread { window, client, server in
            let fast = try await waitForButton(in: window, named: L10n.Composer.fastTitle)
            XCTAssertTrue(fast.accessibilityActivate())
            XCTAssertTrue(fast.accessibilityActivate())
            try await waitUntil { server.setMetaCalls.count == 2 && client.session(id: "chat")?.speed == "standard" }
            XCTAssertEqual(server.setMetaCalls, [["id": "chat", "speed": "fast"], ["id": "chat", "speed": "standard"]])
        }
    }

    private func withRunningThread(
        supportsFast: Bool = true,
        hasReasoning: Bool = true,
        openControls: Bool = true,
        beforeMetaBroadcast: @escaping @Sendable () -> Void = {},
        check: (UIWindow, DesktopClient, MockBotDesktopServer) async throws -> Void
    ) async throws {
        let server = try MockBotDesktopServer(beforeMetaBroadcast: beforeMetaBroadcast)
        defer { server.stop() }
        server.models = [[
            "id": "orchid", "label": "Orchid", "supportsFast": .bool(supportsFast),
            "reasoningLevels": hasReasoning ? [["id": "low"], ["id": "high"]] : [],
        ]]
        server.sessions = [[
            "id": "chat", "modelId": "orchid", "reasoningEffort": hasReasoning ? "high" : "off", "speed": "standard",
        ]]
        server.activeRuns = [["sessionId": "chat", "runId": "run", "status": "running", "updatedAt": 100]]
        server.appState = ["settings": ["speed": "fast"]]
        let suite = "ThreadRuntimeSettingsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ConnectionStore(defaults: defaults, persistsCredentials: false)
        let connection = DesktopConnection(name: "Local", host: "127.0.0.1", port: Int(server.port), icon: .laptop)
        store.add(connection, password: "")
        defer { store.remove(connection.id) }
        let client = try XCTUnwrap(store.client(for: connection.id))
        try await waitUntil { client.hasSynced && client.isRunning("chat") }
        let window = try present(NavigationStack {
            ThreadView(connectionId: connection.id, sessionId: "chat")
                .environment(store)
                .environment(Router())
        })
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        let trigger = try await waitForButton(in: window, named: "Orchid")
        if openControls { XCTAssertTrue(trigger.accessibilityActivate()) }
        try await check(window, client, server)
    }

    private func waitForButton(in window: UIWindow, named name: String, line: UInt = #line) async throws -> NSObject {
        try await waitUntil({ button(in: window, named: name) != nil }, line: line)
        return try XCTUnwrap(button(in: window, named: name), "Expected a button named \(name)", line: line)
    }

    private func present(_ view: some View) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        return window
    }

    private func button(in root: NSObject, named name: String) -> NSObject? {
        var seen = Set<ObjectIdentifier>()
        func visit(_ element: NSObject) -> NSObject? {
            guard seen.insert(ObjectIdentifier(element)).inserted else { return nil }
            if element.accessibilityTraits.contains(.button), element.accessibilityLabel?.contains(name) == true {
                return element
            }
            let count = element.accessibilityElementCount()
            if count != NSNotFound, count > 0 {
                for index in 0..<count {
                    if let child = element.accessibilityElement(at: index) as? NSObject, let match = visit(child) { return match }
                }
            }
            for child in (element as? UIView)?.subviews ?? [] {
                if let match = visit(child) { return match }
            }
            return nil
        }
        return visit(root)
    }

    private func waitUntil(_ ready: () -> Bool, line: UInt = #line) async throws {
        let deadline = Date().addingTimeInterval(4)
        while !ready() {
            guard Date() < deadline else {
                XCTFail("Timed out waiting for the running thread", line: line)
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
