import AVFoundation
import VocalStreamerSpeech

let arguments = Array(CommandLine.arguments.dropFirst())
let speech = LocalSpeech()

do {
    if arguments == ["--prepare"] {
        try await speech.prepare()
        print("US English speech model ready.")
    } else {
        let showText = arguments.first == "--show-text"
        guard arguments.count == (showText ? 2 : 1), let path = arguments.last, !path.hasPrefix("--") else {
            print("Usage: SpeechCheck --prepare | [--show-text] AUDIO_FILE")
            exit(2)
        }
        let file = URL(fileURLWithPath: path)
        let audio = try AVAudioFile(forReading: file)
        let duration = Double(audio.length) / audio.processingFormat.sampleRate
        var words = 0
        let start = ContinuousClock.now
        try await speech.transcribe(file: file) { text in
            words += text.split(whereSeparator: \.isWhitespace).count
            if showText { print(text) }
        }
        let elapsed = (ContinuousClock.now - start).components
        let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        print(
            String(
                format: "%.2f s of audio processed in %.2f s (%.1fx real time). %d words.",
                duration, seconds, duration / seconds, words))
    }
} catch {
    FileHandle.standardError.write(Data("SpeechCheck failed: \(error.localizedDescription)\n".utf8))
    exit(1)
}
