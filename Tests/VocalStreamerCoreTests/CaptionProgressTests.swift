import Testing

@testable import VocalStreamerSpeech

struct CaptionProgressTests {
    @Test func onlyNewWordsAfterStablePrefix() {
        var progress = CaptionProgress()
        #expect(progress.update("Thi", through: 1, final: false).caption.isEmpty)
        #expect(progress.update("This is a test file", through: 1, final: false).caption.isEmpty)
        #expect(progress.update("This is a test flight", through: 1, final: false).caption.isEmpty)
        #expect(
            progress.update("This is a test flight today", through: 2, final: false).caption == "This is a test flight")
        #expect(
            progress.update("This is a test flight today.", through: 3, final: false).caption == "today.")
        #expect(progress.update("This is a test flight today.", through: 3.5, final: true).caption.isEmpty)
        #expect(progress.update("This is new.", through: 4, final: true).caption == "This is new.")
    }

    @Test func shortenedCorrectionDoesNotReplayCaption() {
        var progress = CaptionProgress()
        _ = progress.update("Welcome to the stream!", through: 3, final: false)
        #expect(progress.update("Welcome!", through: 4, final: true).caption.isEmpty)
        #expect(progress.update("", through: 4.5, final: true).caption.isEmpty)
    }
}
