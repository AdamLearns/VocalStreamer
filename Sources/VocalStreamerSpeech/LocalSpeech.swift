import AVFoundation
import Speech

@MainActor
public protocol SpeechSource {
    func listen(deviceID: String, onText: @escaping @MainActor (Transcript) -> Void) async throws
}

@MainActor
public final class LocalSpeech: SpeechSource {
    public init() {}

    /// The only path that requests a model download. Live capture and file
    /// analysis require an installed Apple model and have no network fallback.
    public func prepare() async throws {
        _ = try await Self.transcriber(allowDownload: true)
    }

    private nonisolated static func transcriber(allowDownload: Bool = false) async throws -> SpeechTranscriber {
        guard SpeechTranscriber.isAvailable,
            let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en_US"))
        else { throw SpeechFailure.unsupported }

        let module = SpeechTranscriber(
            locale: locale, transcriptionOptions: [], reportingOptions: [.fastResults, .volatileResults],
            attributeOptions: []
        )
        if allowDownload, let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            try await request.downloadAndInstall()
        }
        guard await SpeechTranscriber.installedLocales.contains(locale) else {
            throw SpeechFailure.missingModel
        }
        return module
    }

    private func analyzer(for module: SpeechTranscriber) -> SpeechAnalyzer {
        SpeechAnalyzer(modules: [module], options: .init(priority: .utility, modelRetention: .whileInUse))
    }

    /// One live session per call. Cancellation discards pending speech instead
    /// of flushing it into the next scene or microphone state.
    public func listen(deviceID: String, onText: @escaping @MainActor (Transcript) -> Void) async throws {
        let module = try await Self.transcriber()
        try Task.checkCancellation()
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw SpeechFailure.denied }
        try Task.checkCancellation()

        let analyzer = analyzer(for: module)
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask(priority: .utility) {
                try await Microphone.analyze(deviceID: deviceID, module: module, analyzer: analyzer)
            }
            group.addTask {
                try await self.deliverResults(from: module, analyzer: analyzer, onText: onText)
            }
            defer { group.cancelAll() }
            try await group.next()
            try Task.checkCancellation()
            throw SpeechFailure.interrupted
        }
    }

    public func transcribe(file: URL, onText: @escaping @MainActor (String) -> Void) async throws {
        let module = try await Self.transcriber()
        let analyzer = analyzer(for: module)
        try await analyzer.start(inputAudioFile: AVAudioFile(forReading: file), finishAfterFile: true)
        try await deliverResults(from: module, analyzer: analyzer) { result in
            if result.isFinal { onText(result.text) }
        }
    }

    private func deliverResults(
        from module: SpeechTranscriber, analyzer: SpeechAnalyzer, onText: @MainActor (Transcript) -> Void
    ) async throws {
        try await withTaskCancellationHandler {
            var progress = CaptionProgress()
            for try await result in module.results {
                try Task.checkCancellation()
                let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                onText(progress.update(text, through: result.range.end.seconds, final: result.isFinal))
            }
            try Task.checkCancellation()
        } onCancel: {
            Task { await analyzer.cancelAndFinishNow() }
        }
    }
}

enum SpeechFailure: LocalizedError {
    case unsupported, missingModel, denied, disconnected, interrupted, audioFormat, overloaded

    var errorDescription: String? {
        switch self {
        case .unsupported: "This Mac does not support Apple’s on-device US English transcription."
        case .missingModel: "Prepare the US English speech model before starting transcription."
        case .denied: "Allow microphone access for VocalStreamer in System Settings → Privacy & Security."
        case .disconnected: "The microphone selected in OBS is unavailable. Check its connection."
        case .interrupted: "Microphone capture or speech recognition stopped unexpectedly."
        case .audioFormat: "Could not convert the microphone audio for speech recognition."
        case .overloaded: "Speech recognition fell behind. Discarding queued audio."
        }
    }
}
