# Security & privacy

Vocely hears what you say and, during a meeting you choose to record, what the other people say.
It is built so that none of that leaves your Mac.

## Network

Vocely has no account, no telemetry and no crash reporting. It makes two kinds of request:

- **Model download**, on first launch: the two model files from Hugging Face
  (`handy-computer/cohere-transcribe-2.0-gguf` and `handy-computer/Nemotron-3-Diarization-gguf`).
  Each file is checked against a SHA-256 built into the app before it is used.
- **Update check** ([Sparkle](https://sparkle-project.org)): `appcast.xml` from the latest GitHub release,
  about once a day. No system profile is sent. An update is installed only if its EdDSA signature matches
  the public key built into Vocely.

Transcription runs in a separate local process (`voce-motore`). Audio and text are never sent anywhere.

## What it reads, and why

| Permission | Used for |
|---|---|
| Microphone | Dictation, and your voice in a meeting. |
| Accessibility | Hearing the dictation key, typing the text where your cursor is, and reading the call app's mute button so that you are not recorded while muted. |
| System audio recording | The other people's voices in a meeting. Only while a recording is running. |
| Calendar (optional) | The title of the current event, to name a recording, and today's meetings in the sidebar. Titles and times only. |

## Where things are kept

- Recordings, settings and the dictation history: `~/Library/Application Support/Vocely`, readable only by your user.
- Meeting transcripts: Markdown files in `~/Vocely` (you can change the folder).
- Dictation audio is deleted after the number of days you choose. Meeting audio stays until you delete the meeting.

## Reporting a problem

Open a private report from the repository's **Security** tab, or an issue if it is not sensitive.
