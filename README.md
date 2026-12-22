<div align="center">

<img src="docs/icon.png" width="128" height="128" alt="Staysaid icon">

# Staysaid

**Talk instead of typing. Keep every meeting, word for word.**<br>
Dictation anywhere on your Mac and meeting transcripts with who said what, all on your Mac.

<a href="https://github.com/giacolaiacomo/staysaid/releases/latest/download/Staysaid.dmg"><img src="docs/download.svg" width="280" height="60" alt="Download for macOS"></a>

<sub>Staysaid was called Vocely until version 0.17. Same app, same data.</sub><br>
<sub>macOS 15+ · Apple Silicon · signed &amp; notarized · updates itself · free</sub><br>
<sub>or with Homebrew: <code>brew install --cask giacolaiacomo/tap/staysaid</code></sub>

<br>

<a href="https://github.com/giacolaiacomo/staysaid/releases/latest"><img src="https://img.shields.io/github/v/release/giacolaiacomo/staysaid?label=release&color=D9583B" alt="Latest release"></a>
<img src="https://img.shields.io/badge/macOS-15%2B-black?logo=apple" alt="macOS 15+">
<img src="https://img.shields.io/badge/runs-on%20your%20Mac-2ea44f" alt="Runs on your Mac">
<img src="https://img.shields.io/badge/account-none-2ea44f" alt="No account">
<img src="https://img.shields.io/badge/telemetry-none-2ea44f" alt="No telemetry">
<a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT"></a>

</div>

<br>

<p align="center">
  <img src="docs/hero.png" alt="A meeting open in Staysaid: the transcript with speakers, the waveform coloured by who is talking, the word being played highlighted">
</p>
<p align="center"><sub>Images use made-up demo data.</sub></p>

Staysaid lives in the menu bar and does two things.

**Dictation.** Tap a key, talk, tap again: the text lands where your cursor is, in any app, without the "ehm".

**Meetings.** When a call starts, Staysaid asks whether to record it. Afterwards you get the transcript with one line per speaker, and you can listen back with the text following the audio word by word.

Both run on your Mac with [Cohere Transcribe 2](https://huggingface.co/handy-computer/cohere-transcribe-2.0-gguf). There is no account and no subscription, and nothing you say is uploaded.

<p align="center">
  <img src="docs/opening.gif" width="720" alt="Staysaid's opening animation: three voice lines become the V mark">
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
- For the apps you choose, Staysaid presses Return after typing: handy in chats and terminals.
- Follows the system microphone, or one you pick. Plug in AirPods mid-sentence and it carries on.

## Meetings

<img src="docs/meetings.png" alt="The Meetings section: filters, today's calendar, people, and the list of meetings with their waveforms">

- **Asks, never assumes.** Staysaid notices when an app starts a call (Meet in the browser, Zoom, Teams, WhatsApp, FaceTime…) and asks whether to record.
- **Two tracks.** Your microphone and the other people's audio are recorded separately, so your voice is always "You".
- **Muted means muted.** While you are muted in the call, your microphone is not recorded.
- **Who said what.** The other speakers are told apart automatically. Give them a name once and it applies to the whole transcript.
- **Recognises a voice it has heard.** Optional, off by default: once you name someone, Staysaid suggests that name when the same voice shows up in another meeting. It only suggests; you confirm, from one list with a line of that voice you can play. Voice prints stay on your Mac and you can delete them.
- **Quote with proof.** Copy any line as a quote with who said it, the minute and the meeting, and save the audio of just that line to send along.
- **Fix it in place.** Hover a line and click the pencil to rewrite the text or change who said it. A new transcription never overwrites your fixes.
- **Read and listen.** The waveform shows who talks when. Click any line to listen from there; the current word is highlighted. 1×, 1.5× and 2×.
- **Search everything.** Type a word and see who said it and when, across all your meetings. Click to listen from there.
- **Summaries, your way.** "Copy for ChatGPT or Claude" puts the transcript and a summary request on the clipboard. Staysaid sends nothing.
- **Ask your assistant.** A built-in MCP server lets Claude, Cursor and others search and read your meetings: "what did we decide with Sara?". Read-only, set up from Settings, Advanced.
- **Import audio.** Drop a recording made elsewhere and it is transcribed the same way.
- **Plain files.** Every transcript is a Markdown file in `~/Staysaid`, ready for your notes or your own tools.

## Dictionary

<img src="docs/dictionary.png" alt="The Dictionary section: add a word, try a sentence, and a searchable list of words with the ways they get misheard">

Names and jargon the model gets wrong, fixed for good. One searchable list, each word with all the ways it gets misheard, and a box to try a sentence before you trust it.

## Settings

<img src="docs/settings.png" alt="The Settings section, with the state of permissions and model at a glance">

Everything is in five tabs, with the state of permissions and model always visible. English and Italian.

## Install

1. Download **[Staysaid.dmg](https://github.com/giacolaiacomo/staysaid/releases/latest/download/Staysaid.dmg)** and drag Staysaid to Applications.
2. Open it. The first launch walks you through the permissions and downloads the models (about 2.5 GB, once).
3. Tap the right Command key and talk.

Staysaid checks for new versions by itself and asks before installing one. You can also check from Settings or from the menu bar icon.

Requirements: macOS 15 or later, a Mac with Apple Silicon, about 3 GB of free disk space.

## Privacy

- Audio and text never leave your Mac. Transcription runs in a local process.
- By itself Staysaid makes two kinds of request: the one-time model download from Hugging Face, verified with a checksum (plus a small voice model if you turn on voice recognition), and a daily check for a new version on GitHub. A report from the Help tab leaves only when you press Send.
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

The code and its comments are written in Italian.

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

[MIT](LICENSE)
