import SwiftUI
import VocalStreamerCore

@main
struct VocalStreamerApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            Panel(model: model)
        } label: {
            Label(model.title, systemImage: model.icon)
        }
        .menuBarExtraStyle(.window)
    }
}

private struct Panel: View {
    @Bindable var model: AppModel
    @State private var phrase = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: model.icon)
                    .font(.title)
                    .foregroundStyle(model.mode == .live ? Color.green : Color.accentColor)
                    .frame(width: 34)
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.title).font(.headline)
                    Text(model.detail).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let warning = model.warning {
                HStack(alignment: .top) {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Dismiss", systemImage: "xmark") { model.warning = nil }
                        .labelStyle(.iconOnly).buttonStyle(.plain)
                }
            }

            Divider()
            if model.editing {
                settings.disabled(model.preparing)
            } else {
                phraseTester
            }
            Divider()
            HStack {
                if model.configured && !model.editing {
                    Button(model.paused ? "Resume" : "Pause") { model.togglePause() }
                }
                if !model.editing {
                    Button("Settings…") { model.editing = true }
                }
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }.keyboardShortcut("q")
            }
        }
        .padding(18)
        .frame(width: 380)
        .onDisappear { phrase = "" }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("OBS WebSocket").font(.headline)
            HStack {
                Text("127.0.0.1").monospacedDigit()
                TextField("Port", text: $model.draft.port).frame(width: 70)
                SecureField("OBS password", text: $model.draft.obsPassword)
            }
            Toggle("Enable Abbott commands", isOn: $model.draft.botEnabled)
            if model.draft.botEnabled {
                TextField("Bot URL", text: $model.draft.botAddress)
                SecureField("Bot password", text: $model.draft.botPassword)
                if model.draft.botAddress == Bot.originalAddress {
                    Toggle("Allow unencrypted HTTP to minipc", isOn: $model.draft.allowPlaintext)
                    Text(
                        "The bot password and command will travel in plain text on your network. Use HTTPS if available."
                    )
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            Text(
                "Save credentials in Keychain, prepare Apple’s US English model and request microphone permission. Listening starts only during a livestream."
            )
            .font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                if model.configured { Button("Cancel") { model.cancelEdit() } }
                Spacer()
                if model.preparing { ProgressView().controlSize(.small) }
                Button("Save and connect") { model.save() }.buttonStyle(.borderedProminent)
            }
        }
    }

    private var phraseTester: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Test a phrase").font(.headline)
            TextField("Type a phrase without triggering actions", text: $phrase)
            Text(testResult).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var testResult: String {
        guard !phrase.isEmpty else { return "Try “engage privacy mode” or “check out the code jam command”." }
        var matcher = CommandMatcher()
        switch matcher.consume(phrase, at: 0).first {
        case .privacy: return "Switch to Privacy. Keep the live microphone on."
        case .resume: return "Return to Regular streaming and unmute from Intro, Stream game or Spreadshoots."
        case .bot(let query): return "Ask Abbott for “\(query)” when enabled and live."
        case nil: return "No matching command."
        }
    }
}
