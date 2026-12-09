# Teleprompter

A small always-on-top panel that sits under the MacBook camera notch, shows your script in large text, and follows your voice using on-device speech recognition (`SpeechAnalyzer`, macOS 26+). Menu bar only, no Dock icon. Audio never leaves the Mac.

## Build and run

```sh
scripts/bundle.sh            # builds release, assembles build/Teleprompter.app, ad-hoc signs it
open build/Teleprompter.app  # launch via open so the mic permission is attributed to Teleprompter
swift test                   # PrompterCore unit tests
```

Launch it with `open`, not by running the binary from Terminal (the mic prompt would be attributed to Terminal).

## Hotkeys (global, work while another app is focused)

| Keys | Action |
|---|---|
| ⌃⌥P | Start / pause listening |
| ⌃⌥V | Voice / manual mode (also retries voice after a failure) |
| ⌃⌥R | Reset to top |
| ⌃⌥↑ / ⌃⌥↓ | Previous / next line |
| ⌃⌥H | Hide / show panel |
| ⌃⌥C | Click-through on / off |
| ⌃⌥= / ⌃⌥- | Larger / smaller text |

Menu bar icon: edit script, open `.txt` / `.md` file (drag and drop onto the editor or the panel also works), settings, status, and a "Retry voice" / "Open Microphone Settings" item when voice fails. The last script is saved to `~/Library/Application Support/Teleprompter/last-script.txt`.

## Follow modes

Settings › Speech › Follow mode:

- **Word tracking** matches the on-device English recognizer's words to your script (best for English scripts).
- **Pace + snap** is for scripts the recognizer cannot read (for example Tagalog or Taglish; Apple's on-device recognizers have no Tagalog). The panel advances while you speak (from mic level), holds in pauses, and snaps to the exact spot when the recognizer confidently hears at least 3 matching script words. Use ⌃⌥↑ / ⌃⌥↓ to correct drift; in this mode each nudge also teaches the app your reading speed. It works even without a speech model (footer: "Pace only").
- **Auto** (default) picks Word tracking when the script is detected as English, otherwise Pace + snap. The footer briefly says "Non-English script — following your pace".

**Voice sensitivity** (Settings) sets how far above the room's background noise the mic must be to count as speaking. The app measures noise for about 1 second each time listening starts, so stay quiet for that moment. Drag the slider right (High) for soft speech; drag it left (Low) in a noisy room.

## Debug mode (off by default)

Shows a footer line `#count Lline · last words` and writes everything the recognizer hears to `~/Library/Application Support/Teleprompter/voice-debug.log`.

```sh
defaults write local.teleprompter debugVoice -bool true    # enable (restart the app)
defaults delete local.teleprompter debugVoice              # disable (restart the app)
rm ~/Library/Application\ Support/Teleprompter/voice-debug.log   # delete the log
```

The log contains what you said. Delete it after use. System log lines (subsystem `local.teleprompter`) never include transcript text.

## Tips

- Speech Recognition permission is not needed (SpeechAnalyzer does not use it); only the microphone is requested.
- First voice start asks for microphone access and downloads the on-device speech model once.
- Camera-only recording never shows the panel; it is an overlay on your screen.
- Hiding the panel from screen capture is best effort (`sharingType = .none`). ScreenCaptureKit-based recorders may still capture it. When screen-recording, record a single window/app, or hide the panel with ⌃⌥H.
- Click-through lets clicks pass to the app below; turn it off again with ⌃⌥C (or the menu).
- Any voice failure drops to manual mode (hotkeys still work) and shows one line in the panel footer.
- Every rebuild changes the ad-hoc signature, so macOS may re-prompt or silently deny the mic. Reset the permissions:

```sh
tccutil reset Microphone local.teleprompter
```

## Layout

- `Sources/PrompterCore` — pure Swift: normalizer, script parser, alignment state machine (all tunables in `AlignerConfig`).
- `Sources/Teleprompter` — AppKit/SwiftUI app, panel, speech source, hotkeys.
- `Tests/PrompterCoreTests` — unit tests and replayable transcript fixtures.
