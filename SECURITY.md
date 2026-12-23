# Security & privacy

Staysaid hears what you say and, during a meeting you choose to record, what the other people say.
It is built so that none of that leaves your Mac.

## Network

Staysaid has no account, no telemetry and no crash reporting. It makes three kinds of request:

- **Model download**, on first launch: the two model files from Hugging Face
  (`handy-computer/cohere-transcribe-2.0-gguf` and `handy-computer/Nemotron-3-Diarization-gguf`).
  Each file is checked against a SHA-256 built into the app before it is used.
  If you turn on "Recognise voices across meetings", a third model (about 8 MB, from
  `FluidInference/speaker-diarization-coreml`) is downloaded and checked the same way.
  If you turn on the meeting recap and press Download, so is the model you picked (2.7 or 5 GB, from
  `unsloth/Qwen3.5-4B-GGUF` or `unsloth/gemma-4-E4B-it-GGUF`, at a fixed revision).
- **Update check** ([Sparkle](https://sparkle-project.org)): `appcast.xml` from the latest GitHub release,
  about once a day. No system profile is sent. An update is installed only if its EdDSA signature matches
  the public key built into Staysaid.
- **AI assistants**: Staysaid ships an MCP server (`staysaid-mcp`) that an assistant on your Mac can start, if you configure it, to list, read and search transcribed meetings. It can write one thing: the recap of a meeting, in the file `recap.json` inside that meeting's folder. It cannot change a transcript, the audio or anything else. Staysaid itself sends nothing; what the assistant reads goes to that assistant's service.
- **Reports**, only when you press Send in Settings, Help: your text, the email if you typed one, Staysaid's and macOS's
  version, the Mac model, the languages, and which permissions and models are present. You can read it all before sending.
  It goes to `vocely.gianlucola.it` ([its code](servizio/segnala.js)), which files it in a private repository and keeps
  no copy and no IP address.

Transcription runs in a separate local process (`staysaid-engine`). Audio and text are never sent anywhere.

The recap, when you turn it on, is written by another local process (`staysaid-recap`, the server of [llama.cpp](https://github.com/ggml-org/llama.cpp)). It listens only on `127.0.0.1`, on a random port, and answers only requests that carry a random key made for that run. Staysaid's requests to it skip any system proxy. The process starts when a recap is written and exits when it is saved. It logs nothing.

## What it reads, and why

| Permission | Used for |
|---|---|
| Microphone | Dictation, and your voice in a meeting. |
| Accessibility | Hearing the dictation key, typing the text where your cursor is, and reading the call app's mute button so that you are not recorded while muted. |
| System audio recording | The other people's voices in a meeting. Only while a recording is running. |
| Calendar (optional) | The title of the current event, to name a recording, and today's meetings in the sidebar. Titles and times only. |

## Where things are kept

- Recordings, settings and the dictation history: `~/Library/Application Support/Staysaid`, readable only by your user.
- Meeting transcripts: Markdown files in `~/Staysaid` (you can change the folder).
- Voice prints, only if you turn on "Recognise voices across meetings": a `voci.json` file inside each meeting's folder,
  readable only by your user. They are biometric data: they never go into reports, to the MCP server or onto the network.
  Deleting a meeting deletes its voice prints; Settings, Meetings has a button that deletes all of them.
- Dictation audio is deleted after the number of days you choose. Meeting audio stays until you delete the meeting.

## Reporting a problem

Open a private report from the repository's **Security** tab, or an issue if it is not sensitive.
