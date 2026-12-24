<div align="center">

<img src="docs/icon.png" width="128" height="128" alt="Staysaid icon">

# Staysaid

**Talk instead of typing. Keep every meeting, word for word.**<br>
Dictation in any app, meeting transcripts with who said what, and a recap of each meeting.<br>
Free, open source, and nothing you say leaves your Mac.

<a href="https://github.com/giacolaiacomo/staysaid/releases/latest/download/Staysaid.dmg"><img src="docs/download.svg" width="280" height="60" alt="Download for macOS"></a>

<sub>macOS 15+ · Apple Silicon · signed &amp; notarized · updates itself · free</sub><br>
<sub>or with Homebrew: <code>brew install --cask giacolaiacomo/tap/staysaid</code></sub>

<br>

<a href="https://github.com/giacolaiacomo/staysaid/releases/latest"><img src="https://img.shields.io/github/v/release/giacolaiacomo/staysaid?label=release&color=D9583B" alt="Latest release"></a>
<img src="https://img.shields.io/badge/macOS-15%2B-black?logo=apple" alt="macOS 15+">
<img src="https://img.shields.io/badge/runs-on%20your%20Mac-2ea44f" alt="Runs on your Mac">
<img src="https://img.shields.io/badge/account-none-2ea44f" alt="No account">
<img src="https://img.shields.io/badge/telemetry-none-2ea44f" alt="No telemetry">
<a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL%20v3-blue" alt="GPL v3"></a>

</div>

<br>

<p align="center">
  <img src="docs/hero.png" alt="A meeting open in Staysaid: the transcript with speakers, the waveform coloured by who is talking, the word being played highlighted">
</p>
<p align="center"><sub>Images use made-up demo data.</sub></p>

Staysaid lives in the menu bar and does three things.

**Dictation.** Tap a key, talk, tap again: the text lands where your cursor is, in any app, without the "ehm".

**Meetings.** When a call starts, Staysaid asks whether to record it. Afterwards you get the transcript with one line per speaker, and you can listen back with the text following the audio word by word.

**Recap.** Turn it on and a meeting also gets a short summary, its key points, the decisions and the to-dos with who owns them. Each one carries its minute: click it and you hear that moment.

Dictation and transcripts run on your Mac with [Cohere Transcribe 2](https://huggingface.co/handy-computer/cohere-transcribe-2.0-gguf).

## Why Staysaid

There are a lot of dictation apps and a lot of meeting notetakers. These are the reasons to pick this one.

- **It is free, with no catch.** No subscription, no weekly word limit, no trial, no account.
- **What you say stays on your Mac.** Dictations and meetings are transcribed by a local process. The code is open, so you don't have to take my word for it: [SECURITY.md](SECURITY.md) lists every network request the app makes.
- **One app for both jobs.** The key you dictate with and the meeting recorder share the same model and the same dictionary. Teach it a name once and it is right everywhere.
- **No bot joins your call.** Staysaid records on your Mac, asks before it starts, and stops recording your microphone while you are muted.
- **It keeps the audio, so you can check.** Every line of a transcript can be played back. When you quote someone, you can send the audio of that sentence with it.
- **It remembers voices.** Name a person once. When the same voice turns up in another meeting, Staysaid suggests the name, plays you a sentence, and you say yes or no. The voice prints never leave your Mac.
- **The recap shows where it comes from.** A small model on your Mac writes it, so it is a draft. The minute next to each point is how you check it: one click and you hear what was said.
- **Your meetings are files.** Each transcript is a Markdown file in a folder you choose. Claude, Cursor and other assistants can read them through an MCP server.

### How it compares

| App | What it does | Where it transcribes | Price |
|---|---|---|---|
| **Staysaid** | Dictation and meetings | On your Mac | Free |
| Wispr Flow | Dictation and notetaker | Cloud | Free with weekly limits, Pro $15/month |
| Aqua Voice | Dictation and notetaker | Cloud | Free up to 2,000 words and 3 meetings, Pro $12/month |
| superwhisper | Dictation and meetings | On device or cloud | Free dictation with local models, Pro $8.49/month |
| MacWhisper | Dictation and meetings | On device, optional cloud | Free, Pro €64 once |
| Granola | Meetings | Cloud | Free with 30 days of history, Business $14/month |
| Otter | Meetings, with a bot that joins | Cloud | Free up to 300 minutes a month, Pro $16.99/month |
| Jamie | Meetings | Cloud | Free up to 10 notes a month, Plus €25/month |
| Handy | Dictation | On device | Free |
| anarlog | Meetings, dictation in Pro | On device by default | Free, Pro $14/month |

<sub>Prices and features as published on each product's own site on 23 December 2026. If something here is out of date, <a href="https://github.com/giacolaiacomo/staysaid/issues/new">tell me</a> and I will fix it.</sub>

These are good apps, and some do things Staysaid does not: Windows and phone versions, team sharing, summaries written by large models in the cloud. What Staysaid gives you is everything on the paid tiers that matters for one person on a Mac (unlimited dictation, unlimited meetings, speakers remembered from one meeting to the next, the audio to check every line) with nothing to pay and nothing uploaded.

The trade-off: Staysaid runs only on a Mac with Apple Silicon, and its recap is a draft. A small model on your Mac writes the key points, the decisions and the to-dos, and it makes mistakes a large cloud model would not. For a polished summary, hand the transcript to the assistant you already use.

<p align="center">
  <img src="docs/opening.gif" width="720" alt="Staysaid's opening animation: three voice lines become the S mark">
</p>

## Dictation

<img src="docs/dictations.png" alt="The Dictations section: status, today's numbers, the key gestures and the history">

| Gesture | What happens |
|---|---|
| **Tap** the key | Starts listening. Tap again to stop and type the text. |
| **Hold** the key | Dictates for as long as you hold it. |
| **Double tap** to finish | Types the text without pressing Return. |
| **Shift** and a tap | Types your last dictation again at the cursor. |
| **Esc** | Cancels. |

- The key is the right Command by default. You can pick right Option, right Control or Fn.
- Clean style removes filler words; word-for-word keeps everything.
- Pick the language you dictate in, or let Staysaid detect it.
- A **dictionary** fixes the names and words the model gets wrong, every time.
- **Quick texts.** Say "signature" on its own and Staysaid types your whole signature. You choose the phrases and the texts; inside a longer sentence nothing happens.
- If you turn it on, Staysaid pauses what is playing while you dictate and starts it again when you finish.
- For the apps you choose, Staysaid presses Return after typing: handy in chats and terminals.
- Follows the system microphone, or one you pick. Plug in AirPods mid-sentence and it carries on.
- Every dictation is kept in a history with its audio, for as many days as you choose.

## Meetings

<img src="docs/meetings.png" alt="The Meetings section: filters, today's calendar, people, and the list of meetings with their waveforms">

### Recording

- **Asks, never assumes.** Staysaid notices when an app starts a call (Meet in the browser, Zoom, Teams, WhatsApp, FaceTime…) and asks whether to record. You can turn the question off, for every call or for the apps you choose.
- **Two tracks.** Your microphone and the other people's audio are recorded separately, so your voice is always "You".
- **Muted means muted.** While you are muted in the call, your microphone is not recorded.
- **Import audio or video.** Drop a recording made elsewhere, mp4 and mov included, and it is transcribed the same way.

### Reading and listening

<img src="docs/search.png" alt="Searching every meeting for a word: the lines where it was said, with who said it and when">

- **Who said what.** The other speakers are told apart automatically. Give them a name once and it applies to the whole transcript.
- **Read and listen.** The waveform shows who talks when. Click any line to listen from there; the current word is highlighted. 1×, 1.5× and 2×.
- **Fix it in place.** Hover a line and click the pencil to rewrite the text or change who said it. A new transcription never overwrites your fixes.
- **Search everything.** Type a word and see who said it and when, across all your meetings. Click to listen from there.

### People and voices

<img src="docs/voices.png" alt="Voices to confirm: for each meeting, a sentence said by the voice Staysaid thinks it knows, a play button, and yes or no">

Optional, and off until you turn it on.

- **Name someone once.** Staysaid keeps a print of that voice on your Mac.
- **It suggests, you decide.** When the same voice shows up in another meeting, it appears under "To confirm" with a sentence that person said. Press play to hear it, then answer yes or no. Staysaid never writes a name by itself.
- **One click for all.** "Yes, in all" confirms the same person across every meeting where the voice was found.
- **You stay in control.** Settings lists the voices Staysaid knows. Forget one, or delete them all.

### Recap

<img src="docs/recap.png" alt="The recap of a meeting: a short summary, then the key points, the decisions, the to-dos with who owns them and the open questions, each with its minute">

Optional, and off until you turn it on in Settings, Recap.

- **Key points, decisions, to-dos, open questions.** A model on your Mac writes them in its own words, each with its minute. Click a point and you hear that moment. A switch for each part decides what the recap shows.
- **On your Mac.** Pick one of two models (2.7 GB or 5 GB to download). The model loads only while it writes, never during a recording or a transcription, and quits when it is done.
- **Or your assistant writes it.** Claude, Cursor and the others connected to Staysaid can save the recap of a meeting into the app.
- **It is a draft.** On a scripted 25-minute meeting written to sound like real talk, with broken sentences, small talk and changes of mind, it found 12 of the 15 to-dos, each with the right person, and 2 of the 5 decisions. It also wrote one decision the wrong way round and kept a to-do the meeting had dropped. A point Staysaid could not tie to what was said is marked "to check", and you can remove any point or write the recap again.

### Getting it out

- **Quote with proof.** Copy any line as a quote with who said it, the minute and the meeting, and save the audio of just that line to send along.
- **Summaries, your way.** "Copy for ChatGPT or Claude" puts the transcript and a summary request on the clipboard. Staysaid sends nothing.
- **Ask your assistant.** A built-in MCP server lets Claude, Cursor and others search and read your meetings: "what did we decide with Sara?". They can also save the recap of a meeting into Staysaid, and that is the only thing they can write. Set up from Settings, Advanced.
- **Subtitles and PDF.** Export a meeting as an SRT file, or as a PDF with who spoke and when. The PDF carries the recap when there is one.
- **Plain files.** Every transcript is a Markdown file in `~/Staysaid`, ready for your notes or your own tools.

## Dictionary

<img src="docs/dictionary.png" alt="The Dictionary section: add a word, try a sentence, and a searchable list of words with the ways they get misheard">

Names and jargon the model gets wrong, fixed for good. One searchable list, each word with all the ways it gets misheard, and a box to try a sentence before you trust it.

Quick texts live here too, in a second list: the phrase you say and the text it writes.

## Settings

<img src="docs/settings.png" alt="The Settings section, with the state of permissions and model at a glance">

Everything is in five tabs, with the state of permissions and model always visible. English and Italian.

## Automate it

Staysaid answers to addresses, so Shortcuts, a launcher or a script can drive it.

| Address | What it does |
|---|---|
| `staysaid://dictation/toggle` | Starts dictation, or stops it. `start` and `stop` do one thing only. |
| `staysaid://meeting/start` | Records a meeting. |
| `staysaid://meeting/stop` | Stops and saves. |
| `staysaid://open/meetings` | Opens a section: `dictations`, `meetings`, `dictionary`, `settings`, `help`. |

The addresses that start or stop a recording are off until you turn them on in Settings, Advanced, because a web page can open an address too.

## What it costs your Mac

Measured on a MacBook with an M5 chip and 24 GB of memory, macOS 27.2. The audio is a synthetic voice, and `scripts/misura.sh` prints the same table for your Mac.

| | |
|---|---|
| Download | 25 MB |
| App on disk | 71 MB, half of it the recap engine |
| Models on disk | 2.5 GB, downloaded once |
| Recap model, only if you turn the recap on | 2.7 GB, or 5 GB for the larger one |
| At rest | 84 MB of memory, 0.1% of one CPU core |
| A 25-second dictation | text in 0.4 seconds |
| An hour of meeting, every word with its time | about 70 seconds |
| Who spoke, on the same hour | about 7 seconds |
| CPU while transcribing | about 13% of one core; the GPU does the rest |

The model is the heavy part. While it is loaded it takes about 2.3 GB of memory that Activity Monitor does not list under Staysaid, because the system holds it for the GPU. Staysaid loads it when you start dictating and keeps it for ten minutes after your last dictation (one minute or one hour if you prefer, in Settings, Advanced). When the Mac runs short on memory it gives the model back within half a minute. A meeting is transcribed after it ends, so the model is not working during your call.

The recap is heavier, which is why it is off until you ask for it. Its model is a separate download (2.7 GB, or 5 GB for the larger one) and takes 3.4 or 5.3 GB of memory while it writes. It runs in its own process, waits until nothing is being recorded or transcribed, and quits as soon as the recap is saved: an hour of meeting takes about six minutes with the larger model, and less with the lighter one. These numbers come from the same Mac with 24 GB; the recap has not been measured on a Mac with 8 GB.

## Install

1. Download **[Staysaid.dmg](https://github.com/giacolaiacomo/staysaid/releases/latest/download/Staysaid.dmg)** and drag Staysaid to Applications.
2. Open it. The first launch walks you through the permissions and downloads the models (about 2.5 GB, once).
3. Tap the right Command key and talk.

Staysaid checks for new versions by itself and asks before installing one. You can also check from Settings or from the menu bar icon.

Requirements: macOS 15 or later, a Mac with Apple Silicon, about 5 GB of free disk space.

## Privacy

- Audio and text never leave your Mac. Transcription runs in a local process.
- By itself Staysaid makes two kinds of request: the one-time model download from Hugging Face, verified with a checksum (plus a small voice model if you turn on voice recognition, and the recap model if you turn on the recap), and a daily check for a new version on GitHub. A report from the Help tab leaves only when you press Send.
- No account, no telemetry, no crash reporting.

Details in [SECURITY.md](SECURITY.md).

## Build from source

You need the Xcode command line tools and `cmake`.

```sh
git clone https://github.com/giacolaiacomo/staysaid.git
cd staysaid
scripts/prepara-motore.sh   # fetches and builds transcribe.cpp at the pinned commit
scripts/verifica.sh         # builds and runs the tests
scripts/pacchetto.sh        # makes prodotti/Staysaid.app
```

Comments are in English. Type and function names are in Italian, the language the app was first written in.

## Known limits

Staysaid is young. Today:

- Reading the mute state does not work with every call app yet. If Staysaid shows you as muted while you are talking, tell me which app you were using.
- Without headphones, the other people's voices come back into your microphone. The transcript and the playback filter it out, but while people talk over each other some of your words can be lost.
- Apple Silicon only.

## Feedback

Settings, **Help** tab: write what went wrong or what you'd like and press Send. No account needed. It goes with Staysaid's version, your Mac model and the state of permissions, which you can read before sending; never your dictations or meetings. If you prefer GitHub, [open an issue](https://github.com/giacolaiacomo/staysaid/issues/new).

## Thanks

- [transcribe.cpp](https://github.com/handy-computer/transcribe.cpp) runs the models.
- [Cohere Transcribe 2](https://huggingface.co/handy-computer/cohere-transcribe-2.0-gguf) and Nemotron 3 Diarization are downloaded from their repositories and keep their own licences.
- The optional voice model is a Core ML conversion of [WeSpeaker](https://github.com/wenet-e2e/wespeaker) by pyannote and [Fluid Inference](https://huggingface.co/FluidInference/speaker-diarization-coreml), licensed [CC-BY-4.0](https://creativecommons.org/licenses/by/4.0/). The files are modified conversions and are downloaded only if you turn the feature on.
- Titles are set in [Bricolage Grotesque](https://github.com/ateliertriay/bricolage) (OFL).

## Licence

Copyright © 2026 Gianluca Colaiacomo.

Staysaid is free software under the [GNU General Public License, version 3](LICENSE). You can read it, change it and share it; if you distribute it, changed or not, you have to do it under the same licence and with the source.

The name "Staysaid" and its logo are not covered by the licence: a modified version needs its own name and icon.

Versions up to 0.20.0 were published under the MIT licence.
