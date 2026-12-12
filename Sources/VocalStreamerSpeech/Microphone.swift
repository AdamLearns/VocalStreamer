import AVFoundation
import Speech

final class Microphone: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    private typealias Input = AsyncThrowingStream<AnalyzerInput, any Error>
    private let format: AVAudioFormat
    private let continuation: Input.Continuation

    private init(format: AVAudioFormat, continuation: Input.Continuation) {
        self.format = format
        self.continuation = continuation
    }

    // Starting and stopping AVCaptureSession block. Keep both off the main actor.
    @concurrent
    static func analyze(deviceID: String, module: SpeechTranscriber, analyzer: SpeechAnalyzer) async throws {
        guard let device = AVCaptureDevice(uniqueID: deviceID), device.uniqueID == deviceID,
            device.hasMediaType(.audio), device.isConnected
        else {
            // Never substitute a different microphone, even the system default.
            throw SpeechFailure.disconnected
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else {
            throw SpeechFailure.audioFormat
        }
        try await analyzer.prepareToAnalyze(in: format)
        try Task.checkCancellation()

        let session = AVCaptureSession()
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else { throw SpeechFailure.disconnected }
        session.addInput(input)

        let output = AVCaptureAudioDataOutput()
        // macOS performs sample-rate conversion and channel mixing here, so
        // the input device itself need not be mono or match the model's rate.
        output.audioSettings = format.settings
        guard session.canAddOutput(output) else { throw SpeechFailure.audioFormat }
        session.addOutput(output)
        guard output.connection(with: .audio) != nil else { throw SpeechFailure.audioFormat }

        let (stream, continuation) = Input.makeStream(bufferingPolicy: .bufferingOldest(32))
        let microphone = Microphone(format: format, continuation: continuation)
        let queue = DispatchQueue(
            label: "VocalStreamer.microphone", qos: .utility, autoreleaseFrequency: .workItem
        )
        output.setSampleBufferDelegate(microphone, queue: queue)

        let center = NotificationCenter.default
        let events = [
            AVCaptureSession.runtimeErrorNotification,
            AVCaptureSession.wasInterruptedNotification,
            AVCaptureSession.didStopRunningNotification,
        ]
        var observers = events.map { event in
            center.addObserver(forName: event, object: session, queue: nil) { _ in
                continuation.finish(throwing: SpeechFailure.interrupted)
            }
        }
        observers.append(
            center.addObserver(
                forName: AVCaptureDevice.wasDisconnectedNotification, object: device, queue: nil
            ) { _ in
                continuation.finish(throwing: SpeechFailure.disconnected)
            })
        defer {
            for observer in observers { center.removeObserver(observer) }
            continuation.finish()
            output.setSampleBufferDelegate(nil, queue: nil)
            session.stopRunning()
            withExtendedLifetime(microphone) {}
        }

        try Task.checkCancellation()
        guard device.isConnected, !device.isSuspended else { throw SpeechFailure.disconnected }
        session.startRunning()
        guard session.isRunning else { throw SpeechFailure.interrupted }
        try await withTaskCancellationHandler {
            _ = try await analyzer.analyzeSequence(stream)
        } onCancel: {
            continuation.finish()
        }
    }

    func captureOutput(
        _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection
    ) {
        // Give Speech its own buffer so capture never waits for inference or
        // retains device buffers. Limit each allocation to one second of audio.
        let frames = sampleBuffer.numSamples
        guard frames > 0 else { return }
        let expected = format.streamDescription.pointee
        let encoding = kAudioFormatFlagIsFloat | kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsBigEndian
        guard Double(frames) <= format.sampleRate, let frameCount = Int32(exactly: frames),
            let description = sampleBuffer.formatDescription,
            let pcm = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
            pcm.mFormatID == kAudioFormatLinearPCM, pcm.mBitsPerChannel == expected.mBitsPerChannel,
            pcm.mFormatFlags & encoding == expected.mFormatFlags & encoding,
            pcm.mSampleRate == format.sampleRate, pcm.mChannelsPerFrame == format.channelCount,
            pcm.mBytesPerFrame == expected.mBytesPerFrame,
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))
        else {
            continuation.finish(throwing: SpeechFailure.audioFormat)
            return
        }
        buffer.frameLength = buffer.frameCapacity
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer, at: 0, frameCount: frameCount, into: buffer.mutableAudioBufferList
        )
        guard status == noErr else {
            continuation.finish(throwing: SpeechFailure.audioFormat)
            return
        }
        if case .dropped = continuation.yield(AnalyzerInput(buffer: buffer)) {
            // Do not join unrelated fragments across a gap into a command.
            continuation.finish(throwing: SpeechFailure.overloaded)
        }
    }
}
