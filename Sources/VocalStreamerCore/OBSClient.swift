import CryptoKit
import Foundation

public struct OBSState: Equatable, Sendable {
    public let streaming: Bool
    public let scene: String
    public let muted: Bool
    public let deviceID: String

    public init(streaming: Bool, scene: String, muted: Bool, deviceID: String) {
        self.streaming = streaming
        self.scene = scene
        self.muted = muted
        self.deviceID = deviceID
    }
}

@MainActor
protocol OBSConnection {
    func resume()
    func cancel()
    func receive() async throws -> URLSessionWebSocketTask.Message
    func send(_ message: URLSessionWebSocketTask.Message, completionHandler: @escaping @Sendable (Error?) -> Void)
    func sendPing(pongReceiveHandler: @escaping @Sendable (Error?) -> Void)
}

extension URLSessionWebSocketTask: OBSConnection {}

private typealias Object = [String: Any]
private let mic = "Mic/Aux"

private enum OBSFailure: String, LocalizedError {
    case unavailable = "OBS WebSocket disconnected. Check the server port and password."
    case authentication = "OBS WebSocket authentication is required."
    case invalidResponse = "Incompatible OBS WebSocket response."
    case unavailableMic = "Choose an explicit Core Audio device for Mic/Aux in OBS."
    case requestFailed = "OBS rejected a request. Check the active stream, scene and Mic/Aux."
    case timeout = "OBS WebSocket timed out."
    case stateChanged = "OBS state changed. A fresh snapshot is required."
    case inactive = "OBS is not ready for this action."

    var errorDescription: String? { rawValue }
}

/// A single connection. Create a fresh client when reconnecting so an old
/// response can never complete a request in a new session.
@MainActor
public final class OBSClient {
    // Even a misconfigured local server must not redirect a caption session.
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()

    private let socket: any OBSConnection
    private let password: String
    private let timeout: Duration
    private let heartbeatInterval: Duration
    private var failure: OBSFailure?
    private var onChange: (@MainActor (OBSState?) -> Void)?
    private var state: OBSState?
    private var pending: [String: CheckedContinuation<Void, Error>] = [:]
    private var awaitingPong = false

    public convenience init(port: Int, password: String) {
        let url = URL(string: "ws://127.0.0.1:\(port)")!
        self.init(socket: Self.session.webSocketTask(with: url), password: password)
    }

    init(
        socket: any OBSConnection, password: String, timeout: Duration = .seconds(5),
        heartbeatInterval: Duration = .seconds(2)
    ) {
        self.socket = socket
        self.password = password
        self.timeout = timeout
        self.heartbeatInterval = heartbeatInterval
    }

    public func run(onChange: @escaping @MainActor (OBSState?) -> Void) async throws {
        guard self.onChange == nil, failure == nil else { throw OBSFailure.inactive }
        self.onChange = onChange
        onChange(nil)
        do {
            try await withTaskCancellationHandler {
                try Task.checkCancellation()
                socket.resume()
                try await receiveUpdates()
            } onCancel: {
                Task { @MainActor in self.close() }
            }
        } catch {
            disconnect(error as? OBSFailure ?? .unavailable)
            try Task.checkCancellation()
            throw failure ?? OBSFailure.unavailable
        }
    }

    public func close() {
        disconnect(.unavailable)
    }

    private func disconnect(_ reason: OBSFailure) {
        guard failure == nil else { return }
        failure = reason
        socket.cancel()
        invalidateState(reason)
        onChange = nil
    }

    private func invalidateState(_ reason: OBSFailure) {
        state = nil
        for continuation in pending.values { continuation.resume(throwing: reason) }
        pending.removeAll()
        onChange?(nil)
    }

    public func sendCaption(_ text: String) async throws {
        guard state?.muted == false else { throw OBSFailure.inactive }
        try await command("SendStreamCaption", ["captionText": text])
    }

    public func setScene(_ name: String) async throws {
        try await command("SetCurrentProgramScene", ["sceneName": name])
    }

    public func setMuted(_ muted: Bool) async throws {
        try await command("SetInputMute", ["inputName": mic, "inputMuted": muted])
    }

    private func command(_ type: String, _ data: Object) async throws {
        try Task.checkCancellation()
        guard state?.streaming == true else { throw OBSFailure.inactive }
        let id = "\(type)/\(UUID().uuidString)"
        let timer = deadline()
        defer { timer.cancel() }
        try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            request(type, id: id, data: data)
        }
    }

    private func deadline() -> Task<Void, Never> {
        Task {
            do { try await Task.sleep(for: timeout) } catch { return }
            disconnect(.timeout)
        }
    }

    private func heartbeat() async {
        while failure == nil {
            do { try await Task.sleep(for: heartbeatInterval) } catch { return }
            guard !awaitingPong else { return disconnect(.timeout) }
            awaitingPong = true
            socket.sendPing { [weak self] error in
                Task { @MainActor in
                    if error != nil { self?.disconnect(.unavailable) }
                    self?.awaitingPong = false
                }
            }
        }
    }

    private func request(_ type: String, id: String, data: Object) {
        send(op: 6, ["requestType": type, "requestId": id, "requestData": data])
    }

    private func send(op: Int, _ data: Object) {
        guard let bytes = try? JSONSerialization.data(withJSONObject: ["op": op, "d": data]) else {
            return disconnect(.invalidResponse)
        }
        socket.send(.string(String(decoding: bytes, as: UTF8.self))) { [weak self] error in
            if error != nil { Task { @MainActor in self?.disconnect(.unavailable) } }
        }
    }

    private func receive() async throws -> (Int, Object) {
        guard case .string(let text) = try await socket.receive(), failure == nil,
            let message = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? Object,
            let op = message["op"] as? Int, let data = message["d"] as? Object
        else { throw OBSFailure.invalidResponse }
        return (op, data)
    }

    private func identify() async throws {
        let (op, hello) = try await receive()
        guard op == 0, let auth = hello["authentication"] as? Object,
            let salt = auth["salt"] as? String, let challenge = auth["challenge"] as? String,
            !password.isEmpty
        else { throw OBSFailure.authentication }

        func digest(_ input: String) -> String {
            Data(SHA256.hash(data: Data(input.utf8))).base64EncodedString()
        }
        // General, Config, Scenes, Inputs and Outputs. No high-volume meter events.
        let subscriptions = 1 | 2 | 4 | 8 | 64
        send(
            op: 1,
            [
                "rpcVersion": 1, "eventSubscriptions": subscriptions,
                "authentication": digest(digest(password + salt) + challenge),
            ])
        let (identified, reply) = try await receive()
        guard identified == 2, reply["negotiatedRpcVersion"] as? Int == 1 else {
            throw OBSFailure.authentication
        }
    }

    private func receiveUpdates() async throws {
        let timer = deadline()
        defer { timer.cancel() }
        try await identify()
        let pings = Task { await heartbeat() }
        defer { pings.cancel() }

        var snapshot = Snapshot()
        var initial: Set = ["GetInputSettings", "GetInputMute", "GetCurrentProgramScene", "GetStreamStatus"]
        for type in initial {
            request(type, id: type, data: type.hasPrefix("GetInput") ? ["inputName": mic] : [:])
        }

        var changingCollection = false
        while true {
            let (op, data) = try await receive()
            // OBS forbids requests during collection changes. Stay connected
            // until the transition completes, then reconnect for a new snapshot.
            if changingCollection {
                if data["eventType"] as? String == "CurrentSceneCollectionChanged" {
                    throw OBSFailure.stateChanged
                }
                continue
            }
            switch op {
            case 5:
                guard let event = data["eventType"] as? String else { throw OBSFailure.invalidResponse }
                if event == "CurrentSceneCollectionChanging" {
                    changingCollection = true
                    invalidateState(.stateChanged)
                    continue
                }
                try snapshot.update(event, data["eventData"] as? Object ?? [:])
            case 7:
                guard let id = data["requestId"] as? String, let type = data["requestType"] as? String,
                    let status = data["requestStatus"] as? Object,
                    let success = status["result"] as? Bool
                else { throw OBSFailure.invalidResponse }

                if id == type, initial.remove(id) != nil {
                    guard success else { throw OBSFailure.requestFailed }
                    try snapshot.fill(type, data["responseData"] as? Object ?? [:])
                } else if id.hasPrefix(type + "/"), let reply = pending.removeValue(forKey: id) {
                    if success { reply.resume() } else { reply.resume(throwing: OBSFailure.requestFailed) }
                } else {
                    throw OBSFailure.invalidResponse
                }
            default: throw OBSFailure.invalidResponse
            }
            if initial.isEmpty {
                guard let next = snapshot.value else { throw OBSFailure.invalidResponse }
                if next != state {
                    timer.cancel()
                    state = next
                    onChange?(next)
                }
            }
        }
    }
}

/// Events can arrive between initial requests and their replies. Populate
/// only fields that have not already been supplied by newer events.
private struct Snapshot {
    var streaming: Bool?
    var scene: String?
    var muted: Bool?
    var deviceID: String?

    var value: OBSState? {
        guard let streaming, let scene, !scene.isEmpty, let muted, let deviceID else { return nil }
        return OBSState(streaming: streaming, scene: scene, muted: muted, deviceID: deviceID)
    }

    private func device(in data: Object) throws -> String {
        guard let settings = data["inputSettings"] as? Object,
            let id = settings["device_id"] as? String, !id.isEmpty, id != "default"
        else { throw OBSFailure.unavailableMic }
        return id
    }

    mutating func fill(_ type: String, _ data: Object) throws {
        switch type {
        case "GetInputSettings":
            guard data["inputKind"] as? String == "coreaudio_input_capture" else {
                throw OBSFailure.unavailableMic
            }
            if deviceID == nil { deviceID = try device(in: data) }
        case "GetInputMute":
            if muted == nil { muted = data["inputMuted"] as? Bool }
        case "GetCurrentProgramScene":
            if scene == nil { scene = data["sceneName"] as? String ?? data["currentProgramSceneName"] as? String }
        case "GetStreamStatus":
            if streaming == nil {
                streaming = data["outputActive"] as? Bool == true && data["outputReconnecting"] as? Bool == false
            }
        default: throw OBSFailure.invalidResponse
        }
    }

    mutating func update(_ event: String, _ data: Object) throws {
        switch event {
        case "ExitStarted", "CurrentSceneCollectionChanged": throw OBSFailure.stateChanged
        case "CurrentProgramSceneChanged":
            scene = data["sceneName"] as? String
        case "SceneNameChanged":
            if scene == nil || data["oldSceneName"] as? String == scene { throw OBSFailure.stateChanged }
        case "StreamStateChanged":
            let status = data["outputState"] as? String
            streaming =
                data["outputActive"] as? Bool == true
                && (status == "OBS_WEBSOCKET_OUTPUT_STARTED" || status == "OBS_WEBSOCKET_OUTPUT_RECONNECTED")
        case "InputNameChanged", "InputCreated", "InputRemoved":
            if data["oldInputName"] as? String == mic || data["inputName"] as? String == mic {
                throw OBSFailure.stateChanged
            }
        case "InputMuteStateChanged", "InputSettingsChanged":
            guard let name = data["inputName"] as? String else { throw OBSFailure.invalidResponse }
            guard name == mic else { return }
            if event == "InputSettingsChanged" {
                deviceID = try device(in: data)
            } else {
                guard let value = data["inputMuted"] as? Bool else { throw OBSFailure.invalidResponse }
                muted = value
            }
        default: break
        }
    }
}
