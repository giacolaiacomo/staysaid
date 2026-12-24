# Changelog

## 0.25.1
- The recap is rewritten. It now has key points: the conclusions, the figures and the problems of the discussion, in the model's own words. In 0.25.0 a real meeting often came back as a list of open questions copied from the transcript.
- To-dos, decisions and open questions get a reading of their own, so a long discussion no longer hides them. A recap takes longer to write: about six minutes for an hour of meeting with the larger model.
- The recap has its own page in Settings, with a switch for each part: summary, key points, decisions, to-dos, open questions.
- In a meeting the Transcript and Recap tabs are easier to see, "Write the recap" sits next to them, and the recap is laid out in sections.
- Assistants connected through the MCP server can save key points too.

## 0.25.0
- Meeting recap, off by default. Turn it on in Settings, Meetings, and Staysaid lists the decisions, the to-dos and the open questions of a meeting, each with its minute. Click a point to hear that moment.
- A model on your Mac writes it: choose between two (2.7 GB or 5 GB to download), on request or after every meeting. The model is loaded only while it writes, never while a meeting is being recorded or transcribed, and quits when it is done.
- Or ask your assistant: Claude, Cursor and the others connected through the MCP server can save the recap of a meeting. It is the only thing they can write.
- A recap is a draft. It says who wrote it, a point Staysaid could not match to the transcript is marked "to check", and you can remove any point or write the recap again.
- The PDF of a meeting includes the recap when there is one.

## 0.24.0
- Quick texts. Say a phrase on its own and Staysaid writes the text you saved for it: a signature, an address, a reply you send often. They are in the Dictionary, next to the words.
- Export a meeting as subtitles (SRT) or as a PDF, from the menu of the reader.
- "Import audio" also takes mp4 and mov videos and uses their audio.
- Settings, Dictation: pause what is playing while you dictate. Off by default.
- Settings, Meetings: stop asking whether to record, for every call or for the apps you choose. The call is still recognised: a recording you start by hand follows your mute and ends with the call.
- Settings, Advanced: `staysaid://` addresses let Shortcuts and other apps start and stop dictation and meetings. Off by default.

## 0.23.0
- Lighter on memory. The speech model takes more than 2 GB while it is loaded. Staysaid now gives it back sooner when the Mac runs short on memory, and the copy kept for dictation leaves when a meeting starts transcribing.
- Settings, Advanced: choose how long the model stays in memory after a dictation (1 minute, 10 minutes or 1 hour).
- The README says what Staysaid costs your Mac, with measured numbers, and `scripts/misura.sh` repeats the measurement on yours.

## 0.22.0
- The last traces of the previous name are gone from inside the app. Your settings come along; macOS asks once more for the microphone, accessibility and system audio permissions, and "Open at login" has to be switched on again.
- First launch: the window comes back to the front after a permission dialog, and the last step says why "Get started" is not yet available.
- If you connected an AI assistant to your meetings, copy the command again from Settings: the program is now `staysaid-mcp` only.

## 0.21.0
- One name everywhere. Staysaid's data folder is now `Application Support/Staysaid`; on first launch the app moves your existing data there and nothing is lost. The program assistants start is `staysaid-mcp`; a setup made before keeps working.
- Older dictations can be retried again: their audio was there, but the app was looking for it in the wrong place.
- Staysaid is now licensed under the GPL v3.

## 0.20.0
- Voices to confirm, all in one place. When Staysaid recognises a voice you have already named, Meetings shows "To confirm" with the number waiting: each one comes with a line that person said, and you answer yes or no without opening the meeting.
- A play button on each line lets you hear that voice before you decide.
- "Yes, in all" confirms the same person across every meeting with one click.

## 0.19.0
- Staysaid can recognise a voice it has already heard. Turn on "Recognise voices across meetings" in Settings, Meetings: once you give someone a name, the next meetings suggest it ("Person 1 sounds like Sara") and you confirm with a click. It never writes a name by itself.
- The feature is off until you turn it on, and downloads a small voice model (about 8 MB) the first time. Voice prints stay on your Mac.
- Settings, Meetings lists the voices Staysaid knows, with a button to forget one, and a button that deletes them all.

## 0.18.0
- New name: Staysaid, because what you say stays said. New mark too, an S drawn with three lines. Same app, same data.
- Nothing to do on your side: your dictations, meetings, settings and permissions stay where they are. If you installed with Homebrew, the cask is now `staysaid`.

## 0.17.0
- Quote with proof: hover a line in a meeting and copy it as a quote, with who said it, the minute and the meeting. The button next to it saves the audio of just that line as a small file, so whoever gets the quote can hear it.

## 0.16.0
- Fix a meeting's text inside Staysaid: hover a line and click the pencil to rewrite what was said or change who said it. The audio and the minute stay where they are, and a new transcription never overwrites your fixes.
- Shift and a tap of the dictation key types your last dictation again at the cursor, for when it landed in the wrong place.

## 0.15.0
- AI assistants can read your meetings: Settings, Advanced, "AI assistants" gives you the command for Claude Code and the config for Claude, Cursor and others (MCP). Ask "what did we decide with Sara?" and the assistant searches and quotes the minute. Read-only, and only when you ask.
- Today's numbers in Dictations stay on one line.

## 0.14.0
- Search inside your meetings: type a word and see who said it and when, across every meeting. Click a line to open the meeting right there, ready to play.
- Copy for ChatGPT or Claude: from a meeting's menu, copies the transcript with a request for a summary, ready to paste. Staysaid itself sends nothing.

## 0.13.0
- Help: write what went wrong or what you'd like and press Send. No GitHub account needed.
- Dictionary: one compact list in alphabetical order with search, made for hundreds of words. Click a word to change it.

## 0.12.0
- New Help tab in Settings: report a problem or suggest an idea. Staysaid prepares the text with your version and Mac model, shows you all of it, and you decide where to send it.
- The Dictionary section is new: one card per word with all the ways it gets misheard, how often you say it, and a box to try a sentence.
- The update window now shows what's new instead of a GitHub page.

## 0.11.2
- Meetings: if the call shows you as muted but Staysaid hears you talking while the others are quiet, it now tells you and lets you record your voice anyway. Nothing is recorded until you choose.
- Rounder buttons in the first run and in the menu bar panel.
- Building from source works without an Apple developer certificate.

## 0.11.1
- The disk image now opens on a proper install window.
- First run: a hint for when Accessibility looks enabled but Staysaid still asks for it.

## 0.11.0
- First public release: dictation anywhere on your Mac, meeting recording and transcripts with speakers, all on your Mac.
