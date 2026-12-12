import Testing
import VocalStreamerCore

struct SpeechTextTests {
    @Test(arguments: [
        "Engage privacy!",
        "Okay, ENGAGE privacy mode.",
        "Engaged privacy mode",
        "Activate privacy",
        "Chat, please look away\nfor a second.",
        "Chat, please look away for a 2nd.",
    ])
    func privacyAliases(phrase: String) {
        var matcher = CommandMatcher()
        #expect(matcher.consume(phrase, at: 0) == [.privacy])
    }

    @Test(arguments: ["I'm back", "Okay, I’m BACK!", "Im back."])
    func returnPhrase(phrase: String) {
        var matcher = CommandMatcher()
        #expect(matcher.consume(phrase, at: 0) == [.resume])
    }

    @Test func wholeWordsOnly() {
        var matcher = CommandMatcher()
        for text in [
            "I'm backing up", "Jim back then", "reengage privacy", "deactivate privacy",
            "check out the foo commands", "check out the command", "then another command", "Jump Royale",
        ] {
            #expect(matcher.consume(text, at: 0).isEmpty)
        }
    }

    @Test func splitResults() {
        var matcher = CommandMatcher()
        #expect(matcher.consume("I’m", at: 0).isEmpty)
        #expect(matcher.consume("back. Check out", at: 1) == [.resume])
        #expect(matcher.consume("the !Test_2 cool", at: 2).isEmpty)
        #expect(matcher.consume("command. Engage", at: 3) == [.bot("test_2 cool")])
        #expect(matcher.consume("privacy mode", at: 4) == [.privacy])
    }

    @Test func oldSpeechExpiresEvenWithFrequentResults() {
        var matcher = CommandMatcher()
        #expect(matcher.consume("Check out the", at: 0).isEmpty)
        #expect(matcher.consume("secret", at: 3).isEmpty)
        #expect(matcher.consume("command. I’m", at: 6).isEmpty)
        #expect(matcher.consume("back", at: 11).isEmpty)
    }

    @Test func cooldownIsPerCommand() {
        var matcher = CommandMatcher()
        let phrase = "Check out the FOO command"
        #expect(matcher.consume("\(phrase). \(phrase).", at: 0) == [.bot("foo")])
        #expect(matcher.consume("Check out the bar command", at: 1) == [.bot("bar")])
        #expect(matcher.consume(phrase, at: 2).isEmpty)
        #expect(matcher.consume(phrase, at: 5) == [.bot("foo")])
    }

    @Test func botQueryBounds() {
        var matcher = CommandMatcher()
        let limit = Array(repeating: "x", count: 38).joined(separator: " ")
        #expect(matcher.consume("check out the \(limit) command", at: 0) == [.bot(limit)])
        #expect(matcher.consume("check out the \(limit)y command", at: 5).isEmpty)
        #expect(matcher.consume("check out the \(String(repeating: "z", count: 76)) command", at: 10).isEmpty)
    }

    @Test func botBurstDoesNotBlockSceneCommands() {
        var matcher = CommandMatcher()
        let burst = (1...20).map { "check out the \($0) command" }.joined(separator: " ")
        #expect(matcher.consume(burst, at: 0).count == 8)
        #expect(matcher.consume("Activate privacy", at: 1) == [.privacy])
    }

    @Test func captionPunctuationAndWhitespace() {
        #expect(CaptionFormatter.lines("  “I’m here!”\nCafé… 🎙️ —  yes. ") == ["\"I'm here!\" Cafe... - yes."])
        #expect(CaptionFormatter.lines("\t\n🎵").isEmpty)
    }

    @Test func captionWordWrap() {
        let full = String(repeating: "a", count: 32)
        #expect(CaptionFormatter.lines("Hi \(full) \(full)abc.") == ["Hi", full, full, "abc."])
        #expect(
            CaptionFormatter.lines("The quick brown fox jumps over the lazy dog.") == [
                "The quick brown fox jumps over", "the lazy dog.",
            ])
    }
}
