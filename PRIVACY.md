# Mochi privacy policy

Last updated: 14 December 2026

Mochi is a meeting recorder for Mac and iPhone. It is built so that your recordings stay yours. The developer of Mochi does not run a server for your data and never receives your recordings, transcripts, notes or tasks.

## What stays on your device

- Audio recordings and transcripts are made and kept on your Mac or iPhone.
- Speech is transcribed on the device.
- Voiceprints used to tell speakers apart are kept only on the device that made them.
- If you turn on "Name speakers from the call window", Mochi reads the names shown in the call window on the Mac itself. The images are never saved and never sent anywhere.

## What leaves your device, and only if you set it up

- **Summaries and the live board.** If you turn on notes, the transcript text of a call is sent to Anthropic (Claude) to write its notes and suggested tasks, either with your own API key or through Claude Code on your Mac with your own Claude plan. The optional live board sends the new transcript lines during the call the same way. This is under your own agreement with Anthropic. With notes off, nothing is sent.
- **Sync.** If you turn on sync, Mochi stores the text of your calls, notes, projects and tasks in a Supabase project that **you** create and own. That lets your iPhone and Mac share them. If you choose to have the Mac identify speakers in an iPhone recording, that audio is passed through a private storage bucket in your own Supabase project. Without sync, nothing is stored online.
- **Sign-in.** Signing in to your own sync server uses an email link sent by your Supabase project.
- **Updates.** The Mac app checks GitHub for new versions. This request carries no personal data.

## What Mochi does not do

- No analytics, ads or tracking.
- No selling or sharing of data with anyone.
- No account with the developer.

## Recording others

Many places require everyone on a call to agree before it is recorded. Please tell the people you talk with that you are recording.

## Deleting your data

Delete recordings in the app, or delete the app. If you used sync, deleting your Supabase project removes everything stored there.

## Questions

Open an issue at https://github.com/olivierbbommel/mochi-recorder/issues.
