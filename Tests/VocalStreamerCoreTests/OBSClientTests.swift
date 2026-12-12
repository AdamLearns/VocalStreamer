import Foundation
import Testing

@testable import VocalStreamerCore

@MainActor
struct OBSClientTests {
    @Test func identifiesAndKeepsNewerEventsDuringInitialSnapshot() async {
        let socket = MockOBS()
        socket.hello()
        socket.event("InputMuteStateChanged", ["inputName": "Mic/Aux", "inputMuted": true])
        socket.event("CurrentProgramSceneChanged", ["sceneName": "Intro"])
        socket.event("InputSettingsChanged", ["inputName": "Mic/Aux", "inputSettings": ["device_id": "new"]])
        socket.event("StreamStateChanged", ["outputState": "OBS_WEBSOCKET_OUTPUT_STOPPING", "outputActive": true])
        socket.snapshot()
        socket.event("ExitStarted")
        let result = await socket.runToDisconnect()

        #expect(
            result.states == [nil, OBSState(streaming: false, scene: "Intro", muted: true, deviceID: "new"), nil])
        // Independent test vector for the OBS 5 authentication algorithm.
        #expect(socket.identify["authentication"] as? String == "ofM1htKmtBbnfWmwPYA/3iFsuL6Gcv1CfW5+fmOe2dA=")
        #expect(socket.identify["eventSubscriptions"] as? Int == 79)
        #expect(
            socket.requests.keys.sorted() == [
                "GetCurrentProgramScene", "GetInputMute", "GetInputSettings", "GetStreamStatus",
            ])
        #expect(socket.requests["GetInputSettings"]?["inputName"] as? String == "Mic/Aux")
    }

    @Test func streamsOnlyWhileLiveAndTracksTheSelectedInput() async {
        let socket = MockOBS()
        socket.hello()
        socket.snapshot(reconnecting: true)
        socket.event("InputMuteStateChanged", ["inputName": "Music", "inputMuted": true])
        for status in ["STARTING", "STARTED", "RECONNECTING", "RECONNECTED", "STOPPING", "STOPPED"] {
            socket.event(
                "StreamStateChanged", ["outputState": "OBS_WEBSOCKET_OUTPUT_" + status, "outputActive": true])
        }
        socket.event("InputMuteStateChanged", ["inputName": "Mic/Aux", "inputMuted": true])
        socket.event("CurrentProgramSceneChanged", ["sceneName": "Privacy"])
        socket.event("InputSettingsChanged", ["inputName": "Mic/Aux", "inputSettings": ["device_id": "other"]])
        socket.event("InputRemoved", ["inputName": "Mic/Aux"])
        let result = await socket.runToDisconnect()
        #expect(
            result.states.compactMap { $0?.streaming } == [false, true, false, true, false, false, false, false])
        #expect(
            result.states.compactMap { $0 }.last
                == OBSState(streaming: false, scene: "Privacy", muted: true, deviceID: "other"))
        #expect(result.states.last == .some(nil))
    }

    @Test func commandsWaitForAcknowledgementAndRespectMute() async throws {
        let socket = MockOBS()
        socket.hello()
        socket.snapshot()
        let client = OBSClient(socket: socket, password: "fixture")
        await #expect(throws: (any Error).self) { try await client.setScene("Offline") }
        let (stream, states) = AsyncStream<OBSState>.makeStream()
        let run = Task {
            defer { states.finish() }
            try await client.run { if let state = $0 { states.yield(state) } }
        }
        defer { client.close() }
        var updates = stream.makeAsyncIterator()
        #expect(await updates.next()?.streaming == true)
        try await client.sendCaption("Hi!")
        try await client.setScene("Privacy")
        try await client.setMuted(true)
        #expect(socket.requests["SendStreamCaption"]?["captionText"] as? String == "Hi!")
        #expect(socket.requests["SetCurrentProgramScene"]?["sceneName"] as? String == "Privacy")
        #expect(socket.requests["SetInputMute"]?["inputMuted"] as? Bool == true)
        #expect(socket.requests["SetInputMute"]?["inputName"] as? String == "Mic/Aux")
        socket.event("InputMuteStateChanged", ["inputName": "Mic/Aux", "inputMuted": true])
        #expect(await updates.next()?.muted == true)
        await #expect(throws: (any Error).self) { try await client.sendCaption("private") }
        #expect(socket.requests["SendStreamCaption"]?["captionText"] as? String == "Hi!")
        socket.reject = true
        do {
            try await client.setScene("Absent")
            Issue.record("Expected a rejected command")
        } catch {
            #expect(!error.localizedDescription.contains("server-private-detail"))
        }
        socket.reject = false
        try await client.setMuted(false)
        run.cancel()
        await #expect(throws: CancellationError.self) { try await run.value }
    }

    @Test func requiresAuthenticationAndSpecificDevice() async {
        let unauthenticated = MockOBS()
        unauthenticated.push(0, ["rpcVersion": 1])
        let denied = await unauthenticated.runToDisconnect()
        #expect(denied.states.compactMap { $0 }.isEmpty)
        #expect(unauthenticated.identify.isEmpty)

        let ambiguous = MockOBS()
        ambiguous.hello()
        ambiguous.snapshot(device: "default")
        let result = await ambiguous.runToDisconnect()
        #expect(result.states.compactMap { $0 }.isEmpty)
        #expect(result.error.contains("Mic/Aux"))
    }

    @Test func handshakeAndLivenessTimeouts() async {
        let silent = await MockOBS().runToDisconnect()
        #expect(silent.error.contains("timed out"))
        let socket = MockOBS()
        socket.hello()
        socket.snapshot()
        socket.dropPongs = true
        let stale = await socket.runToDisconnect()
        #expect(stale.error.contains("timed out"))
        #expect(stale.states.compactMap { $0 }.count == 1)
        #expect(stale.states.last == .some(nil))
    }

    @Test func changingCollectionInvalidatesStateUntilReconnect() async {
        let socket = MockOBS()
        socket.hello()
        socket.snapshot()
        socket.event("CurrentSceneCollectionChanging")
        socket.event("CurrentProgramSceneChanged", ["sceneName": "Other scene"])
        socket.event("CurrentSceneCollectionChanged")
        let result = await socket.runToDisconnect()
        #expect(result.states.compactMap { $0?.scene } == ["Regular streaming"])
        #expect(result.states.last == .some(nil))
    }

    @Test func lostCommandReplyClosesSessionAndUnblocksCaller() async {
        let socket = MockOBS()
        socket.hello()
        socket.snapshot()
        socket.dropReplies = true
        let client = OBSClient(socket: socket, password: "fixture", timeout: .milliseconds(200))
        let (stream, states) = AsyncStream<OBSState>.makeStream()
        let run = Task {
            defer { states.finish() }
            try await client.run { if let state = $0 { states.yield(state) } }
        }
        var updates = stream.makeAsyncIterator()
        #expect(await updates.next()?.streaming == true)
        await #expect(throws: (any Error).self) { try await client.setScene("Privacy") }
        #expect(await updates.next() == nil)
        await #expect(throws: (any Error).self) { try await run.value }
        #expect(socket.requests["SetCurrentProgramScene"] != nil)
    }
}

@MainActor
private final class MockOBS: OBSConnection {
    typealias Object = [String: Any]
    typealias Frame = URLSessionWebSocketTask.Message
    var identify: Object = [:]
    var requests: [String: Object] = [:]
    var reject = false
    var dropPongs = false
    var dropReplies = false
    private var queued: [Frame] = []
    private var reader: CheckedContinuation<Frame, Error>?

    func runToDisconnect() async -> (states: [OBSState?], error: String) {
        let client = OBSClient(
            socket: self, password: "fixture", timeout: .milliseconds(250),
            heartbeatInterval: .milliseconds(30))
        var states: [OBSState?] = []
        do {
            try await client.run { states.append($0) }
            Issue.record("Connection ended without an error")
            return (states, "")
        } catch {
            return (states, error.localizedDescription)
        }
    }

    func resume() {}
    func cancel() {
        reader?.resume(throwing: CancellationError())
        reader = nil
    }
    func receive() async throws -> Frame {
        if !queued.isEmpty { return queued.removeFirst() }
        return try await withCheckedThrowingContinuation { reader = $0 }
    }
    func sendPing(pongReceiveHandler: @escaping @Sendable (Error?) -> Void) {
        if !dropPongs { pongReceiveHandler(nil) }
    }

    func send(_ message: Frame, completionHandler: @escaping @Sendable (Error?) -> Void) {
        guard case .string(let text) = message,
            let envelope = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? Object,
            let data = envelope["d"] as? Object
        else {
            Issue.record("Invalid outbound OBS frame")
            return
        }
        if envelope["op"] as? Int == 1 {
            identify = data
        } else if let type = data["requestType"] as? String, let id = data["requestId"] as? String {
            requests[type] = data["requestData"] as? Object
            if !type.hasPrefix("Get") && !dropReplies {
                push(
                    7,
                    [
                        "requestType": type, "requestId": id,
                        "requestStatus": ["result": !reject, "comment": "server-private-detail"],
                    ])
            }
        }
        completionHandler(nil)
    }

    func push(_ op: Int, _ data: Object) {
        let bytes = try! JSONSerialization.data(withJSONObject: ["op": op, "d": data])
        let frame = Frame.string(String(decoding: bytes, as: UTF8.self))
        if let reader {
            self.reader = nil
            reader.resume(returning: frame)
        } else {
            queued.append(frame)
        }
    }

    func hello() {
        push(0, ["rpcVersion": 1, "authentication": ["salt": "salt", "challenge": "challenge"]])
        push(2, ["negotiatedRpcVersion": 1])
    }

    func event(_ name: String, _ data: Object = [:]) {
        push(5, ["eventType": name, "eventData": data])
    }

    func snapshot(device: String = "usb", reconnecting: Bool = false) {
        func reply(_ type: String, _ result: Object) {
            push(
                7,
                [
                    "requestType": type, "requestId": type, "requestStatus": ["result": true],
                    "responseData": result,
                ])
        }
        reply("GetCurrentProgramScene", ["sceneName": "Regular streaming"])
        reply(
            "GetInputSettings", ["inputKind": "coreaudio_input_capture", "inputSettings": ["device_id": device]])
        reply("GetInputMute", ["inputMuted": false])
        reply("GetStreamStatus", ["outputActive": true, "outputReconnecting": reconnecting])
    }
}
