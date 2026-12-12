import Foundation
import Testing
import VocalStreamerSpeech

@testable import VocalStreamerCore

@MainActor
struct StreamSessionTests {
    private func state(
        _ scene: String = "Regular streaming", muted: Bool = false, streaming: Bool = true, device: String = "usb"
    ) -> OBSState {
        OBSState(streaming: streaming, scene: scene, muted: muted, deviceID: device)
    }

    @Test func noListeningOfflineOrDuringOrdinaryMute() async throws {
        let io = Fixture()
        defer { io.session.update(nil) }
        io.session.update(state("Intro", muted: true, streaming: false))
        io.session.update(state(streaming: false))
        io.session.update(state("BRB", muted: true))
        io.session.update(state("short BRB", muted: true))
        io.session.update(state("Privacy", muted: true))
        try await Task.sleep(for: .milliseconds(30))
        #expect(io.inputs.isEmpty)
        #expect(io.outputs.isEmpty)
    }

    @Test(arguments: ["Intro", "Stream game", "Spreadshoots"])
    func mutedReturnRequiresConfirmation(_ scene: String) async throws {
        let io = Fixture()
        defer { io.session.update(nil) }
        io.session.update(state(scene, muted: true))
        try await wait { io.inputs.count == 1 }
        io.inputs[0]("Engage privacy mode. Check out the private command.")
        io.inputs[0]("I’m back!")
        try await wait { !io.outputs.isEmpty }
        #expect(io.outputs == [.scene("Regular streaming")])
        io.session.update(state(muted: true))
        try await wait { io.outputs.count == 2 }
        #expect(io.outputs == [.scene("Regular streaming"), .mute(false)])
        io.session.update(state())
        try await wait { io.inputs.count == 2 }
        io.inputs[0]("Private speech. Check out the private command.")
        io.inputs[1]("Hello")
        try await wait { io.outputs.count == 3 }
        #expect(io.outputs == [.scene("Regular streaming"), .mute(false), .caption("Hello")])
    }

    @Test func interruptedReturnCannotUnmute() async throws {
        let io = Fixture()
        defer { io.session.update(nil) }
        io.session.update(state("Intro", muted: true))
        try await wait { io.inputs.count == 1 }
        io.inputs[0]("I'm back")
        try await wait { io.outputs.count == 1 }
        io.session.update(state("Privacy", muted: true))
        io.session.update(state(muted: true))
        try await Task.sleep(for: .milliseconds(100))
        #expect(io.outputs == [.scene("Regular streaming")])
    }

    @Test func screenPrivacyKeepsCaptionsAndBotButDoesNotEnableReturn() async throws {
        let io = Fixture()
        defer { io.session.update(nil) }
        io.session.update(state())
        try await wait { io.inputs.count == 1 }
        io.inputs[0]("Engage privacy mode.")
        try await wait { io.outputs.count == 2 }
        #expect(io.outputs.contains(.scene("Privacy")))
        #expect(io.outputs.contains(.caption("Engage privacy mode.")))
        io.session.update(state("Privacy"))
        io.inputs.last?("I’m back. Check out the code jam command.")
        try await wait { io.outputs.contains(.bot("code jam")) }
        #expect(!io.outputs.contains(.scene("Regular streaming")))
        #expect(!io.outputs.contains(.mute(true)))
        #expect(ListeningMode(state("Privacy")) == .live)
    }

    @Test func discardQueuedCaptionsAndCommandsAcrossTransitions() async throws {
        let io = Fixture()
        defer { io.session.update(nil) }
        io.session.update(state())
        try await wait { io.inputs.count == 1 }
        io.inputs[0]("Check out the")
        try await wait { io.outputs.count == 1 }
        io.inputs[0]("garbage")
        io.session.update(state(muted: true))
        io.session.update(state())
        try await wait { io.inputs.count == 2 }
        io.inputs[0]("engage privacy")
        io.inputs[1]("foo command")
        try await wait { io.outputs.count == 2 }
        io.session.update(state(device: "other"))
        try await wait { io.inputs.count == 3 }
        io.inputs[1]("Check out the stale command.")
        io.inputs[2]("Welcome!")
        try await wait { io.outputs.count == 3 }
        io.session.update(nil)
        io.inputs[2]("This is private.")
        try await wait { io.active == 0 }
        #expect(io.devices == ["usb", "usb", "other"])
        #expect(io.outputs == [.caption("Check out the"), .caption("foo command"), .caption("Welcome!")])
    }

    @Test func previewsCanHideScreenButCannotUnmuteOrCallAbbott() async throws {
        let io = Fixture()
        defer { io.session.update(nil) }
        io.session.update(state("Intro", muted: true))
        try await wait { io.inputs.count == 1 }
        io.previews[0]("I'm back")
        try await Task.sleep(for: .milliseconds(20))
        #expect(io.outputs.isEmpty)

        io.session.update(state())
        try await wait { io.inputs.count == 2 }
        io.previews[1]("Check out the preview command. Engage privacy")
        try await wait { io.outputs.count == 1 }
        io.previews[1]("Check out the preview command. Engage privacy mode.")
        io.inputs[1]("Engage privacy mode.")
        try await wait { io.outputs.count == 2 }
        #expect(io.outputs == [.scene("Privacy"), .caption("Engage privacy mode.")])
    }

    @Test(arguments: [true, false])
    func privacyTakesPrecedenceOverReturn(preview: Bool) async throws {
        let io = Fixture()
        defer { io.session.update(nil) }
        io.session.update(state("Intro"))
        try await wait { io.inputs.count == 1 }
        if preview { io.previews[0]("Engage privacy") }
        io.inputs[0]("Engage privacy mode. I'm back.")
        try await wait { io.outputs.count >= 2 }
        #expect(io.outputs.contains(.scene("Privacy")))
        #expect(!io.outputs.contains(.scene("Regular streaming")))
    }

    @Test func returnCannotCrossTwoEligibleScenes() async throws {
        let io = Fixture()
        defer { io.session.update(nil) }
        io.session.update(state("Intro", muted: true))
        try await wait { io.inputs.count == 1 }
        io.inputs[0]("I'm")
        io.session.update(state("Stream game", muted: true))
        try await wait { io.inputs.count == 2 }
        io.inputs[0]("I'm back")
        io.inputs[1]("back")
        try await Task.sleep(for: .milliseconds(30))
        #expect(io.outputs.isEmpty)
    }

    @Test func streamStopCancelsUnsentWork() async throws {
        let io = Fixture()
        io.session.update(state())
        try await wait { io.active == 1 }
        io.inputs[0]("Check out the foo command. Activate privacy!")
        io.session.update(state(streaming: false))
        try await wait { io.active == 0 }
        #expect(io.outputs.isEmpty)
    }

    private func wait(until ready: () -> Bool) async throws {
        let start = ContinuousClock.now
        while !ready() && start.duration(to: .now) < .seconds(2) {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(ready())
    }
}

@MainActor
private final class Fixture: SpeechSource, StreamOutput {
    enum Output: Equatable {
        case caption(String)
        case scene(String)
        case mute(Bool)
        case bot(String)
    }
    var outputs: [Output] = []
    var inputs: [@MainActor (String) -> Void] = []
    var previews: [@MainActor (String) -> Void] = []
    var devices: [String] = []
    var active = 0

    lazy var session = StreamSession(
        output: self, speech: self,
        sendBot: { [weak self] query in
            await self?.bot(query)
        }, warn: { Issue.record(Comment(rawValue: $0)) })

    func listen(deviceID: String, onText: @escaping @MainActor (Transcript) -> Void) async throws {
        #expect(active == 0)
        active += 1
        defer { active -= 1 }
        devices.append(deviceID)
        inputs.append { onText(Transcript(text: $0, isFinal: true, caption: $0)) }
        previews.append { onText(Transcript(text: $0, isFinal: false, caption: "")) }
        try await Task.sleep(for: .seconds(30))
    }

    func bot(_ query: String) { outputs.append(.bot(query)) }
    func sendCaption(_ text: String) async throws { outputs.append(.caption(text)) }
    func setScene(_ name: String) async throws { outputs.append(.scene(name)) }
    func setMuted(_ muted: Bool) async throws { outputs.append(.mute(muted)) }
}
