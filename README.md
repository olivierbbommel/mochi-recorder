# Mochi

A meeting recorder for macOS 26 or later. Native SwiftUI, local first, MIT licensed.

Mochi records both sides of a call as two separate tracks, transcribes them on this Mac, and keeps calls, transcripts, tasks and projects in one place. It never touches the call app's audio devices: no BlackHole or other virtual driver, and no change to the default input or output.

## Install

1. Download **[Mochi.zip](https://github.com/olivierbbommel/mochi-recorder/releases/latest/download/Mochi.zip)** (signed and notarized), unzip it and drag Mochi to Applications.
2. Open it. The first launch asks for three things:
   - the microphone (the other side of the call is asked for on your first call),
   - your name, so your notes know which next steps are yours,
   - how Claude writes your notes after each call (optional, see below).

That is all Mochi needs to record, transcribe and write notes on that Mac. No account.

### Updates

Mochi updates itself. Every copy checks this repository's latest release (`latest.json`) every 6 hours and shows "A new Mochi is ready" on Today; one click installs it. **Mochi > Check for Updates** checks at once. Nothing to set up.

## Notes with your own Claude

Notes are optional; without them you still get every recording and transcript. Pick one in the first launch screen or later in **Settings > Summaries**:

- **Your Claude subscription (Pro or Max):** install [Claude Code](https://claude.com/claude-code) on the Mac and sign in to it once. Mochi runs it in the background on your plan. No key needed.
- **A Claude API key:** create one at [console.anthropic.com](https://console.anthropic.com/settings/keys) and paste it. It is kept in the Keychain; Anthropic bills you per call, usually a few cents.

Only the transcript text is sent to Claude, never audio.

## Sync, iPhone and the Claude connector (optional)

Sync keeps a text-only copy of your calls, notes, tasks and projects in **your own** Supabase project (free plan is enough), so your Macs and the iPhone app share them and Claude can read them through a connector. Audio never leaves the device that recorded it. Nobody else, including the author of Mochi, can see your data.

Mochi builds the server for you. In **Settings > Account > Sync > Set Up… > Set up a new server**:

1. Sign up at [supabase.com](https://supabase.com) (free) **with the email you want to sign in to Mochi with**. Supabase's built-in mailer only sends sign-in mail to members of the project's organization.
2. Create a new project: any name, any strong database password, the closest region, Free plan. Wait until it is ready.
3. In Supabase: account menu > **Access Tokens** > Generate new token. Copy it.
4. In Mochi: fill in your name and email, paste the token, **Find Projects**, pick the project, **Set Up**. Mochi creates the tables, deploys its two functions and sets the secrets.
5. Click the sign-in link in the email, on that Mac.
6. Other Macs and the iPhone: **Settings > Account > Copy Server Code** on the first Mac, then Paste Server Code on the new device and sign in with the same email.
7. Optional: delete the access token in Supabase; Mochi does not need it again.

The setup screen has **Copy a Prompt for Claude**: paste it into Claude with browser access and it walks you through the Supabase part.

### iPhone app

Mochi Recorder (iOS 26 or later) shows your calls, tasks and upcoming meetings and records in-person meetings, transcribed on the phone. It needs sync (above). It is in a TestFlight beta for now.

## How it records

- **The other side:** a Core Audio process tap on the call app only (Chrome, Zoom, FaceTime, WhatsApp, Teams and others), in a private aggregate device. It follows Chrome's audio helper as it comes and goes, follows the headset's real sample rate (AirPods drop to 24 or 16 kHz in call mode), and writes Bluetooth profile switches as silence so the track stays in step.
- **Your side:** a read-only IO proc on the exact input device the call app reads, next to the call app. No voice processing, no aggregate, no routing.
- Both tracks are 48 kHz WAV files in `~/Mochi/calls/<call id>/`, with start times so they line up.
- Recording stops when you stop it, or when the call app stops using audio (with a 60 second "Call ended? Still recording" prompt and Keep Recording). Never on a calendar end time.

## Transcription

- Live and after the call: Parakeet TDT v3 (FluidAudio, Neural Engine), English and Dutch.
- Dutch: a Whisper pass after the call on the parts that are Dutch.
- Models download on first use: Parakeet TDT v3 and the speaker models (FluidAudio) and Whisper large-v3 turbo (WhisperKit), all from Hugging Face.

## Build from source

You only need this to change Mochi; the download above is the same app. Needs macOS 26 or later and Xcode 26 or later.

```bash
cp mochi.env.example mochi.env   # optional: bundle id, signing identity, Supabase project
./build.sh                       # build/Mochi.app
./build.sh --install             # also copies it to /Applications
swift test                       # MochiKit tests
```

Without a `mochi.env`, `build.sh` signs ad hoc and builds a local-only Mochi. Set `MOCHI_SIGN_IDENTITY` to your own Apple Development identity (`security find-identity -v -p codesigning`) if you rebuild often: macOS ties the microphone and system audio recording permissions to the signature, so an ad-hoc build asks again after every rebuild. A build of your own does not take the public updates (they are signed by a different team).

To set up the Supabase server by hand instead of in the app:

```bash
supabase link --project-ref <ref>
supabase db push
supabase functions deploy mochi-api --no-verify-jwt
supabase functions deploy mochi-mcp --no-verify-jwt
supabase secrets set MOCHI_OWNER_EMAIL=you@example.com MOCHI_MCP_TOKEN=$(openssl rand -hex 32)
```

Then in Authentication add yourself as a user with that email, add `mochi://auth` to the allowed redirect URLs, and put the project URL and publishable key in `mochi.env` (`MOCHI_SUPABASE_URL`, `MOCHI_SUPABASE_KEY`).

The iPhone app, with [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```bash
set -a; . ./mochi.env; set +a      # MOCHI_BUNDLE_ID, MOCHI_TEAM_ID, MOCHI_SUPABASE_URL, MOCHI_SUPABASE_KEY
cd ios && xcodegen && open MochiPhone.xcodeproj
```

## Layout

| Path | What |
|---|---|
| `Sources/MochiCapture` | two-track capture: process tap, mic recorder, call app detection |
| `Sources/MochiTranscribe` | Parakeet and Whisper engines, live captions |
| `Sources/MochiKit` | models, local storage, transcript text and cleanup |
| `Sources/Mochi` | the app: window, menu bar, recording pill, tasks, projects, settings |
| `Sources/mochi-transcribe` | command line test tool for the engines |
| `supabase` | database migrations and the mochi-api (sync) and mochi-mcp (Claude connector) functions |
| `ios` | the iPhone companion app |

## Privacy

Audio is recorded and kept only on the Mac (or the iPhone that recorded it). Transcription runs on device. Voiceprints for speaker names stay on the Mac and are never synced. Only when you turn them on, the transcript text goes to Claude for notes, and a text copy goes to the Supabase project you set up. See [PRIVACY.md](PRIVACY.md).

Recording calls can need everyone's consent where you live. Tell people on the call that you are recording.

## Licence

MIT, see [LICENSE](LICENSE). Third-party code and models are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
