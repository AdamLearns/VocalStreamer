import Foundation
import VocalStreamerSpeech

@MainActor
protocol StreamOutput {
    func sendCaption(_ text: String) async throws
    func setScene(_ name: String) async throws
    func setMuted(_ muted: Bool) async throws
}

extension OBSClient: StreamOutput {}

public enum ListeningMode: Equatable, Sendable {
    case off, returnOnly, live

    public init(_ state: OBSState?) {
        guard let state, state.streaming else {
            self = .off
            return
        }
        if !state.muted { self = .live } else { self = state.allowsReturn ? .returnOnly : .off }
    }
}

extension OBSState {
    // These are the only scenes that originally contained a shadow mic.
    var allowsReturn: Bool {
        ["Intro", "Stream game", "Spreadshoots"].contains(scene)
    }
}

/// Owns all work for one OBS connection. Changing the permissions of a
/// listening session discards its audio, pending captions and partial commands.
@MainActor
public final class StreamSession {
    private let output: any StreamOutput
    private let speech: any SpeechSource
    private let sendBot: (@Sendable (String) async throws -> Void)?
    private let warn: (String) -> Void
    private var state: OBSState?
    private var matcher = CommandMatcher()
    private var previewedPrivacy = false
    private var listener: Task<Void, Never>?
    private var captionTask: Task<Void, Never>?
    private var captions: AsyncStream<String>.Continuation?
    private var sceneTask: Task<Void, Never>?
    private var botTask: Task<Void, Never>?
    private var generation = 0

    public convenience init(
        obs: OBSClient, speech: any SpeechSource, bot: Bot?, warn: @escaping (String) -> Void
    ) {
        self.init(
            output: obs, speech: speech,
            sendBot: bot.map { bot in
                { @Sendable query in try await bot.send(query) }
            }, warn: warn)
    }

    init(
        output: any StreamOutput, speech: any SpeechSource,
        sendBot: (@Sendable (String) async throws -> Void)? = nil, warn: @escaping (String) -> Void
    ) {
        self.output = output
        self.speech = speech
        self.sendBot = sendBot
        self.warn = warn
    }

    public func update(_ next: OBSState?) {
        let previous = state
        guard previous != next else { return }
        state = next
        let mode = ListeningMode(next)

        // Only an expected transition to Regular streaming may carry a
        // pending unmute across a scene change.
        if next?.streaming != true || previous?.deviceID != next?.deviceID || previous?.muted != next?.muted
            || next?.scene != "Regular streaming"
        {
            sceneTask?.cancel()
            sceneTask = nil
        }

        let changedReturnScene =
            previous?.scene != next?.scene && (previous?.allowsReturn == true || next?.allowsReturn == true)
        guard mode != ListeningMode(previous) || previous?.deviceID != next?.deviceID || changedReturnScene else {
            return
        }

        generation += 1
        matcher = CommandMatcher()
        previewedPrivacy = false
        captions?.finish()
        captions = nil
        captionTask?.cancel()
        botTask?.cancel()
        botTask = nil
        let prior = listener
        prior?.cancel()
        guard let next, mode != .off else { return }
        if mode == .live { startCaptions() }

        // Never run two captures of a microphone at once. A delayed callback
        // from the old analyzer must not publish speech in a newer session.
        let id = generation
        listener = Task { [weak self, speech] in
            await prior?.value
            while !Task.isCancelled {
                self?.previewedPrivacy = false
                self?.matcher = CommandMatcher()
                do {
                    try await speech.listen(deviceID: next.deviceID) { [weak self] text in
                        guard let self, self.generation == id else { return }
                        self.handle(text)
                    }
                    if !Task.isCancelled { self?.warn("Microphone stopped. Retrying…") }
                } catch {
                    if !Task.isCancelled { self?.warn(error.localizedDescription) }
                }
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
    }

    private func handle(_ result: Transcript) {
        guard let state, state.streaming else { return }
        if !state.muted {
            let lines = CaptionFormatter.lines(result.caption)
            for start in stride(from: 0, to: lines.count, by: 2) {
                captions?.yield(lines[start...].prefix(2).joined(separator: "\n"))
            }
        }
        let now = ProcessInfo.processInfo.systemUptime
        // A long utterance can take seconds to finalize. It is safe to hide
        // the screen early, but never unmute or call Abbott on a guess.
        if !result.isFinal {
            guard !state.muted, !previewedPrivacy else { return }
            var preview = matcher
            if preview.consume(result.text, at: now).contains(.privacy) {
                previewedPrivacy = true
                changeScene(to: "Privacy", unmute: false)
            }
            return
        }
        defer { previewedPrivacy = false }
        let commands = matcher.consume(result.text, at: now)
        let hideScreen = !state.muted && (previewedPrivacy || commands.contains(.privacy))
        for command in commands {
            switch command {
            case .privacy where !state.muted && !previewedPrivacy:
                changeScene(to: "Privacy", unmute: false)
            case .resume where state.allowsReturn && !hideScreen:
                changeScene(to: "Regular streaming", unmute: state.muted)
            case .bot(let query) where !state.muted:
                runBot(query)
            default: break
            }
        }
    }

    private func startCaptions() {
        // SendStreamCaption has no display duration. Pace short two-row
        // captions, dropping stale work instead of growing a queue on a stall.
        let stream = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(4))
        captions = stream.continuation
        captionTask = Task { [weak self, output] in
            for await text in stream.stream {
                guard !Task.isCancelled else { return }
                do {
                    try await output.sendCaption(text)
                    try await Task.sleep(for: .milliseconds(min(2200, max(950, text.count * 40))))
                } catch {
                    if Task.isCancelled { return }
                    self?.warn("OBS couldn’t send a caption.")
                }
            }
        }
    }

    private func changeScene(to target: String, unmute: Bool) {
        guard let origin = state, origin.scene != target else { return }
        sceneTask?.cancel()
        sceneTask = Task { [weak self, output] in
            do {
                try Task.checkCancellation()
                guard self?.state == origin else { return }
                try await output.setScene(target)
                guard unmute else { return }
                // The response and CurrentProgramSceneChanged may arrive in
                // either order. Wait briefly for both before opening the mic.
                for _ in 0..<40 {
                    try Task.checkCancellation()
                    if let state = self?.state, state.streaming, state.scene == target, state.muted {
                        try await output.setMuted(false)
                        return
                    }
                    try await Task.sleep(for: .milliseconds(50))
                }
                self?.warn("OBS didn’t confirm the scene switch. Mic left muted.")
            } catch {
                if !Task.isCancelled {
                    self?.warn("OBS couldn’t complete the scene change. Check the scene and mic.")
                }
            }
        }
    }

    private func runBot(_ query: String) {
        guard let sendBot, botTask == nil else { return }
        botTask = Task { [weak self] in
            defer { if !Task.isCancelled { self?.botTask = nil } }
            do {
                try Task.checkCancellation()
                try await sendBot(query)
            } catch {
                if !Task.isCancelled { self?.warn("Abbott command failed. Check the bot settings and network.") }
            }
        }
    }
}
