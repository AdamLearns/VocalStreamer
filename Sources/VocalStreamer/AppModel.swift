import AVFoundation
import Observation
import VocalStreamerCore
import VocalStreamerSpeech

@Observable
@MainActor
final class AppModel {
    var draft = Configuration()
    var editing = false
    private(set) var configured = false
    private(set) var paused = false
    private(set) var preparing = false
    private(set) var state: OBSState?
    private(set) var connectionMessage = "Opening Keychain…"
    var warning: String?

    private let speech = LocalSpeech()
    private var saved: Configuration?
    private var connection: Task<Void, Never>?
    private var client: OBSClient?

    var mode: ListeningMode { ListeningMode(state) }

    var title: String {
        if preparing { return "Preparing on-device speech" }
        if paused { return "Paused" }
        guard configured else { return "Set up VocalStreamer" }
        guard let state else { return "Waiting for OBS" }
        guard state.streaming else { return "Ready for your stream" }
        switch mode {
        case .live: return "Live captions"
        case .returnOnly: return "Listening for “I’m back”"
        case .off: return "Microphone muted"
        }
    }

    var detail: String {
        if preparing { return "Checking the English model and microphone permission…" }
        if paused { return "Disconnected from OBS. Microphone off." }
        guard let state else { return connectionMessage }
        guard state.streaming else { return "Connected to OBS. Microphone off until you go live." }
        switch mode {
        case .live: return "\(state.scene) · Mic/Aux · English (US)"
        case .returnOnly: return "\(state.scene) · Muted in OBS. No captions or bot commands."
        case .off: return "\(state.scene) · Microphone off."
        }
    }

    var icon: String {
        if warning != nil { return "exclamationmark.triangle" }
        if paused { return "pause.circle" }
        switch mode {
        case .live: return "waveform"
        case .returnOnly: return "ear"
        case .off: return "captions.bubble"
        }
    }

    init() {
        Task {
            do {
                if let config = try Configuration.load() {
                    draft = config
                    try connect(config)
                    return
                }
            } catch { warning = error.localizedDescription }
            connectionMessage = "Use the WebSocket server settings from OBS → Tools."
            editing = true
        }
    }

    func save() {
        let config = draft
        preparing = true
        warning = nil
        Task {
            defer { preparing = false }
            do {
                _ = try config.validated()
                try await speech.prepare()
                guard await AVCaptureDevice.requestAccess(for: .audio) else {
                    warning = "Allow microphone access in System Settings → Privacy & Security."
                    return
                }
                try config.save()
                try connect(config)
                editing = false
            } catch { warning = error.localizedDescription }
        }
    }

    func cancelEdit() {
        if let saved { draft = saved }
        editing = false
        warning = nil
    }

    func togglePause() {
        if paused, let saved {
            do { try connect(saved) } catch { warning = error.localizedDescription }
        } else {
            stop()
            paused = true
        }
    }

    private func stop() {
        connection?.cancel()
        client?.close()
        client = nil
        state = nil
        warning = nil
    }

    private func connect(_ config: Configuration) throws {
        let (port, bot) = try config.validated()
        stop()
        saved = config
        configured = true
        paused = false
        connectionMessage = "Connecting to OBS on this Mac…"
        connection = Task {
            var delay = 1
            while !Task.isCancelled {
                let obs = OBSClient(port: port, password: config.obsPassword)
                client = obs
                let session = StreamSession(obs: obs, speech: speech, bot: bot) { [weak self, weak obs] message in
                    guard let self, let obs, self.client === obs else { return }
                    self.warning = message
                }
                do {
                    try await obs.run { [weak self, weak obs] snapshot in
                        guard let self, let obs, self.client === obs else { return }
                        self.state = snapshot
                        if snapshot != nil {
                            delay = 1
                            self.warning = nil
                        }
                        session.update(snapshot)
                    }
                } catch {
                    if !Task.isCancelled { connectionMessage = error.localizedDescription }
                }
                session.update(nil)
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                delay = min(delay * 2, 15)
            }
        }
    }
}
