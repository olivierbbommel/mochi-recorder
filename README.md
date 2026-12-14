# Mochi

A meeting recorder for the Mac. Native SwiftUI, local first, MIT licensed.

Mochi records both sides of a call as two separate tracks, transcribes them on your Mac, writes notes with Claude if you want, and keeps calls, transcripts, tasks and projects in one place. It never touches the call app's audio devices: no BlackHole or other virtual driver, and no change to your input or output.

## Get it

**Needs:** a Mac with Apple silicon on **macOS 26 (Tahoe) or later**. The iPhone app needs **iOS 26 or later**.

1. Download **[Mochi.zip](https://github.com/olivierbbommel/mochi-recorder/releases/latest/download/Mochi.zip)**, open it, and drag **Mochi** into **Applications**.
2. Open Mochi. It is signed and notarized by Apple, so it opens without warnings.
3. The welcome window asks for three things:
   - **Microphone** (your side of the call). Click Allow.
   - **Your name**, so the notes know which next steps are yours.
   - **Notes after each call** (optional): your Claude subscription or a Claude API key. See below. You can skip this and still get every recording and transcript.
4. The first time you record a call, macOS asks for **System Audio Recording** (the other side of the call). Allow it, then quit and reopen Mochi once if the other side stays silent.

That's all. Mochi works fully on this Mac from here: no account, no database, nothing online.

The first recording downloads the speech models (once, a few hundred MB to a couple of GB). Leave it on Wi-Fi for that.

## Notes with Claude (optional)

After each call Mochi can write Quick Notes, Full Notes, decisions and suggested tasks. Only the transcript text goes to Claude; the audio stays on your Mac. Pick one way, in the welcome window or later in **Settings > Transcription > Write notes with**:

**Your Claude subscription (Pro or Max): no key, no extra cost.**

1. Install Claude Code. In Terminal:
   ```bash
   curl -fsSL https://claude.ai/install.sh | bash
   ```
   (or `brew install --cask claude-code`)
2. Run `claude` once in Terminal and sign in with your Claude account. Then type `/exit`.
3. In Mochi: Settings > Transcription > Write notes with > **Claude subscription**, then **Test**. If it says Claude Code is missing, click **Find**.

Install Claude Code before you open Mochi the first time and the welcome window offers "Use my Claude subscription" straight away. Notes count toward your plan's usage.

**An API key: pay per call (usually a few cents).** Make a key at [console.anthropic.com](https://console.anthropic.com/settings/keys) and paste it in the welcome window or in Settings. It is kept in your Keychain.

The **live board** (Settings, off by default) shows what's happening, the actions so far and what to ask next during a call. It uses the same subscription or key.

## Sync with your iPhone and other Macs (optional)

You only need this for the iPhone app, a second Mac, or the Claude connector (ask Claude about your meetings and tasks). Your data goes to **your own** free Supabase project; nobody else, including the Mochi developer, can see it. Recordings never leave the Mac; only text syncs.

In Mochi: **Settings > Account > Sync > Set Up… > Set up a new server.** The window shows these steps, and **Copy a Prompt for Claude** gives you a prompt that walks you through the Supabase part in Claude with browser access.

1. Sign up at [supabase.com](https://supabase.com) (free) with the email you want to sign in to Mochi with. It must be this same email: Supabase's built-in mailer only sends sign-in links to members of the project's organization.
2. **New project**: any name, a strong generated database password, the region closest to you, Free plan. Wait until it is ready (a minute or two).
3. Account menu (top right) > **Access Tokens** > **Generate new token**. Copy it.
4. Back in Mochi: fill in your name and email, paste the token, click **Find Projects**, pick the project, click **Set Up**. Mochi creates the tables, deploys its two functions and locks the project to your email. The token is used once and not stored.
5. Open the sign-in email **on this Mac** and click the link.
6. Optional: delete the access token in Supabase. Mochi doesn't need it any more.

**Another Mac:** install Mochi there, then on the first Mac Settings > Account > **Copy Server Code**, and paste it on the new Mac (Settings > Account > Sync > Set Up… > **I have a server code**). Sign in with the same email.

**iPhone:** install Mochi Recorder (TestFlight beta: ask for an invite), tap **Paste Server Code**, paste the code from your Mac, and sign in with the same email.

## Updates

Mochi updates itself. It checks this page's releases at launch and every 6 hours, and shows "A new Mochi is ready" on Today. Click **Install and Relaunch**. To check now: **Mochi > Check for Updates…** in the menu bar. It only installs builds signed by the same developer as the one you are running.

## If something is off

| What you see | What to do |
|---|---|
| "Mochi can't be opened" or it won't start | Check the macOS version (Apple menu > About This Mac). Mochi needs macOS 26 or later. |
| The other side of the call is silent | System Settings > Privacy & Security > **Screen & System Audio Recording** > turn Mochi on, then quit and reopen Mochi. |
| Your side is silent | System Settings > Privacy & Security > **Microphone** > turn Mochi on. |
| No notes after a call | Settings > Transcription: check Summaries is on and the subscription **Test** passes, or that a key is saved. With a subscription, you may have hit your plan's limit: the call page says when it resets, then click **Try Again**. |
| Claude Code "missing" | Install it (above), then click **Find** in Settings. |
| No sign-in email | Use the email your Supabase account was made with, and check spam. |
| The app was moved and won't update | Keep Mochi in /Applications, not in Downloads. |

## How it records

- **The other side:** a Core Audio process tap on the call app only (Chrome, Zoom, FaceTime, WhatsApp, Teams and others), in a private aggregate device. It follows Chrome's audio helper as it comes and goes, follows the headset's real sample rate (AirPods drop to 24 or 16 kHz in call mode), and writes Bluetooth profile switches as silence so the track stays in step.
- **Your side:** a read-only IO proc on the exact input device the call app reads. No voice processing, no routing.
- **Echo removal:** on speakers without headphones, the other side's voice that leaks into your mic is taken out of your track before it is transcribed. The recorded file is never changed.
- Both tracks are 48 kHz WAV files in `~/Mochi/calls/<call id>/`, with start times so they line up.
- Recording stops when you stop it, or when the call app stops using audio (with a 60 second "Call ended? Still recording" prompt). Never on a calendar end time.

## Transcription

- Live and after the call: Parakeet TDT v3 (FluidAudio, Neural Engine), English and Dutch.
- Dutch: a Whisper pass after the call on the parts that are Dutch.
- Speakers: after the call Mochi splits the other side into voices. Name a voice once and Mochi recognises it next time. Voiceprints stay on the Mac.
- Names from the call window (Settings, off by default, needs Screen Recording): Mochi reads the speaker names shown in a Meet, Zoom or Teams window to suggest who said what. The images stay in memory and are never saved or sent.

## Build it yourself

Needs Xcode 27 or later (Swift 6.2).

```bash
./build.sh            # build/Mochi.app, signed ad hoc
./build.sh --install  # also copies it to /Applications
swift test            # MochiKit tests
```

Set `MOCHI_SIGN_IDENTITY` to your own signing identity (`security find-identity -v -p codesigning`) and `MOCHI_BUNDLE_ID` to your own bundle id if you rebuild often: macOS ties the microphone and system audio permissions to the signature, so an ad-hoc build asks again after every rebuild. Builds you make yourself don't self-update.

The iPhone app is in `ios/` ([XcodeGen](https://github.com/yonaskolb/XcodeGen)): `cd ios && xcodegen && open MochiPhone.xcodeproj`.

| Path | What |
|---|---|
| `Sources/MochiCapture` | two-track capture: process tap, mic recorder, call app detection |
| `Sources/MochiTranscribe` | Parakeet and Whisper engines, live captions, speaker voices |
| `Sources/MochiKit` | models, storage, transcript text, echo removal, live board, sync account |
| `Sources/Mochi` | the app: window, menu bar, recording pill, tasks, projects, settings, updater |
| `Sources/mochi-transcribe` | command line test tool for the engines |
| `supabase` | database migrations and the mochi-api (sync) and mochi-mcp (Claude connector) functions, installed by Set Up… |
| `ios` | the iPhone companion app |

## Privacy

Audio is recorded and kept only on the Mac (or the iPhone that recorded it). Transcription runs on device. Only when you turn them on: the transcript text goes to Claude for notes and the live board, and a text copy goes to the Supabase project you set up. No analytics. See [PRIVACY.md](PRIVACY.md).

Recording calls can need everyone's consent where you live. Tell people on the call that you are recording.

## Licence

MIT, see [LICENSE](LICENSE). Third-party code and models are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
