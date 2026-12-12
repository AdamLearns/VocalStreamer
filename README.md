# VocalStreamer

VocalStreamer is a macOS menu bar app that gives Twitch viewers switchable closed captions and lets Adam change OBS scenes and trigger Abbott commands by voice. It listens only during an active OBS livestream. Recording alone leaves the microphone off.

This was originally made by hand by Adam, but then he got frustrated with a bunch of decisions and had AI overhaul everything.

[See the commit that overhauled VocalStreamer.](https://github.com/AdamLearns/VocalStreamer/commit/9747b446ae169e4ac325beb006d50d1bd49e35cd)

## Set up

Use an Apple silicon Mac running macOS 26 or later, Xcode 26 with Swift 6.2, and OBS Studio with its built-in WebSocket 5 server. The app uses US English and the scene and input names listed below.

1. **Migrate while offline.** If you used the Python version, remove `main.py` from **Tools → Scripts** in OBS, even if OBS says the file is missing. Remove the LocalVocal transcription filters from **Mic/Aux** and **Test duplicate mic**. Leave your other audio filters alone. You can remove the duplicate mic if nothing else uses it. Restart OBS to make sure the old timer and models are gone.
2. In **Tools → WebSocket Server Settings**, enable the server and authentication. Note the port (normally `4455`) and use **Show Connect Info** to get the password. Keep that window off stream.
3. In **Mic/Aux → Properties**, choose the actual Core Audio input device. VocalStreamer refuses **Default** to avoid silently capturing a different microphone.
4. Build and open the app from this checkout.

   ```sh
   ./build.sh
   open .build/VocalStreamer.app
   ```

5. Click the captions icon in the menu bar. Enter the OBS password and port, optionally enable Abbott, then choose **Save and connect**. Allow microphone access. Setup can download Apple's US English speech model. Preparation doesn't record audio.
6. Look for **Ready for your stream**. Leave the app running. It reconnects when OBS restarts. To start it at login, put the app in Applications and add it in **System Settings → General → Login Items & Extensions**.

The build script signs the local app ad hoc. To use a stable signing identity across rebuilds, set `CODE_SIGN_IDENTITY` before building. macOS may ask you to grant microphone or Keychain access again if the signature changes.

## What happens on stream

| Say | Effect |
| --- | --- |
| “I'm back” | Only in **Intro**, **Stream game** or **Spreadshoots**, switch to **Regular streaming**. If muted, unmute **Mic/Aux** after OBS confirms the switch. |
| “Engage privacy mode” | Switch to **Privacy**. The microphone, captions and Abbott remain live. |
| “Check out the FOO command” | Send the command name to Abbott for fuzzy matching. Multi-word names work. |

Other privacy phrases include “engage privacy”, “engaged privacy mode”, “activate privacy” and “Chat, please look away for a second”. There are no game launch or shutdown commands.

**Privacy hides the screen only.** Wait until OBS shows the Privacy scene before opening sensitive material. Keep a manual scene hotkey available. Recognition can miss a phrase, and a provisional match can hide your screen early. Unmuting and posting a bot command always require a finalized match, which can take several seconds.

- With **Mic/Aux** muted in the three return scenes, the app listens locally for “I'm back” only. The ear icon indicates this state. It sends no captions or bot requests. Muting in any other scene stops capture.
- On loss of OBS state, a stream stop or a change in listening permissions, the app discards pending speech. It won't replay muted audio after unmuting. **Pause** disconnects the app and stops listening without changing OBS.
- The app reads the physical mic directly, before OBS filters. It follows the **Mic/Aux** mute event. Lowering a fader, excluding an audio track, or changing scenes is **not** a mic mute. Use **Pause** for a private conversation, especially in an automatic return scene.
- Viewer captions go to the main OBS stream output via [SendStreamCaption](https://github.com/obsproject/obs-websocket/blob/5.7.6/docs/generated/protocol.md#sendstreamcaption). [Twitch accepts embedded CEA-608 captions](https://help.twitch.tv/s/article/guide-to-closed-captions?language=en_US). There is no overlay or separate Twitch login.

## Speech and credentials

[Apple SpeechAnalyzer and SpeechTranscriber](https://developer.apple.com/videos/play/wwdc2025/277/) run on-device using a system-managed model. The app has no third-party dependencies, transcription server, cloud fallback, mic recordings or transcript files. If the model becomes unavailable, open Settings and save again to prepare it. Public captions leave the Mac with your stream. OBS debug logging can also include caption text.

OBS access is limited to `127.0.0.1`. The app saves connection settings and passwords in the macOS login Keychain under `com.adamlearns.VocalStreamer`. Never paste credentials into the repository. The old ignored `password.txt` is no longer read. If migrating, enter its value in the bot password field and retire the file after verifying the setup.

### Optional Abbott integration

Enable **Abbott commands** and enter the bot's HTTPS endpoint and password. The app sends one JSON POST containing `query` and `password` to the configured endpoint. Abbott can post to both Twitch and YouTube. Requests have a timeout, reject redirects and aren't retried automatically.

Adam's original endpoint, `http://minipc:3001/run-fuzzy-command`, requires local name resolution and the **Allow unencrypted HTTP to minipc** checkbox. This sends the password and query in plaintext across the LAN. Prefer HTTPS. App setup and the phrase tester never send a bot request.

## Verification

- Use **Test a phrase** in the menu bar to check text matching without opening the mic or triggering an action. Live listening continues independently if you are on stream.
- Run `swift test` to check OBS authentication and events, mute and scene transitions, stale callbacks, command matching, bot requests and caption formatting. Tests use simulated inputs and outputs.
- To measure offline throughput on a local audio file, run the commands below. The tool prints timing and word counts. Add `--show-text` before the file path to inspect recognized words privately. It doesn't connect to OBS or Abbott.

  ```sh
  swift run SpeechCheck --prepare
  swift run -c release SpeechCheck /path/to/sample.wav
  ```

- To check streaming performance, compare equal-length 60 FPS captures of steady motion on a test stream, first with the app paused and then active. Keep the old script and LocalVocal disabled for both. Inspect motion frame by frame, especially for a repeated frame every 30 frames. OBS can report zero lagged frames even when capture timing varies. Confirm the **CC** control in the Twitch player and verify that muted speech never appears.

## Why the separate app?

The original Python script reread the growing caption files every 500 ms in an [OBS Python timer](https://github.com/obsproject/obs-studio/blob/33.0.3/shared/obs-scripting/obs-scripting-python.c#L1390-L1465). That work ran on the [video thread before source updates](https://github.com/obsproject/obs-studio/blob/33.0.3/libobs/obs-video.c#L28-L75). The new app subscribes to OBS events and runs one speech analyzer outside OBS. It sends paced, short captions, drops stale work on overload and keeps only a short command history. Stable words can appear before the whole phrase is final, so viewers may see an occasional recognition error.

The original project was made for [Adam's Code Jam](https://jam.adamlearns.com/) in early 2024. [Watch the original demo](https://youtu.be/I0lcK_lfLOI).
