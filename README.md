# Meeting Transcriber

Meeting Transcriber is a macOS menu bar app. It detects calls in Zoom, Teams and other apps,
transcribes them live with Soniox and writes notes using a model you choose on OpenRouter.
You can customize the notes for different types of meetings.

## Quick start

You need a Mac running macOS 15 or later and the full version of Xcode. The project uses
**Sign to Run Locally**. You can build it without a paid Apple Developer account or a
personal signing certificate.

1. [Download the source](https://github.com/petekblaz/meeting_transcriber/archive/refs/heads/main.zip)
   and unzip it, or clone the repository.
2. Open `MeetingTranscriber.xcodeproj` in Xcode, select **My Mac** and press **Command-R**.
3. Click the waveform icon in the menu bar and open **Settings > General**.
4. Create an API key in your project under **API Keys** in the [Soniox Console](https://console.soniox.com/).
   Paste it into **Soniox API key** for transcription.
5. To generate notes, create an [OpenRouter API key](https://openrouter.ai/settings/keys)
   and paste it into **OpenRouter API key**. You can change the model in the same section.
6. Check your name and set **Languages** to the language codes you expect, such as `en` or `en, de`.

The app saves keys in your Mac's Keychain. Each provider bills your own account.
Check [Soniox pricing](https://soniox.com/pricing) and the [OpenRouter model list](https://openrouter.ai/models)
before recording. Calls normally use two transcription streams, one for each audio source.

### Try a short recording

Pause unrelated audio and use a non-sensitive test phrase. Click the waveform icon, select
**Record** and grant microphone and system audio recording access when prompted. Speak for
a few seconds, then choose **Stop & summarize**. Open **Meetings** to check the transcript
and notes. If notes fail, check your key, model and credits, then choose **Summarize** to
reuse the transcript without uploading the audio again.

You can review permissions in **System Settings > Privacy & Security**. Calendar, Accessibility
and Location are optional. The app uses them for calendar matching, window titles and
place-based schedules respectively.

### Build from Terminal

As an alternative to running from Xcode, run these commands from the project directory.

```sh
xcodebuild -project MeetingTranscriber.xcodeproj -scheme MeetingTranscriber \
  -configuration Debug -destination 'platform=macOS' -derivedDataPath build/DerivedData build
open build/DerivedData/Build/Products/Debug/MeetingTranscriber.app
```

## Privacy and storage

Get permission from participants before recording. Check that you can send the meeting
content to the services you select.

- **Audio capture** usually targets the call app. Manual recordings without a detected call,
  recordings without a matching audio process and the all-system-audio setting can capture
  sound from other apps too.
- **Soniox** receives audio and context such as names, meeting titles and vocabulary.
  If live transcription is incomplete, the app may automatically upload saved audio to
  Soniox to recover the transcript.
- **OpenRouter and the selected model provider** receive the transcript, meeting details,
  profile instructions and any available participant names when generating notes.
- **Your Mac** stores meetings in `~/Documents/Meeting Transcriber/` by default. Each
  folder contains `meeting.json`, `transcript.md`, notes when available (`summary.md`)
  and optional audio tracks. You can change the folder in **Settings > General**.
  Check whether your chosen folder syncs to a cloud service.
- Profiles, schedules and saved places live in `~/Library/Application Support/MeetingTranscriber/`.
  Diagnostics in `~/Library/Logs/MeetingTranscriber/` can contain meeting and device names.
  Keep keys, logs and meeting files out of bug reports and commits.

## How it works

| Step | What |
| --- | --- |
| Detect | Core Audio reports which app uses the mic (`Detection/CallDetector.swift`). |
| Identify | Calendar event now (title, Zoom ID / Teams link, attendees) + call window title (`Detection/MeetingContextResolver.swift`). |
| Profile | First profile whose rules match, checked from top to bottom (`Models/Profile.swift`). |
| Record | Mic = you, process tap on the call app = others. Two Soniox streams, so "me" is always known (`Audio/`, `Transcription/`). |
| Notes | Transcript + profile instructions → OpenRouter (`Services/Summarizer.swift`). |

## Optional Model Context Protocol (MCP) server

Only connect clients you trust with your meeting history. Running `MeetingTranscriber --mcp`
lets a client read saved meetings over standard input and output, even when the menu bar
app is closed. During recording, the app saves the transcript every five seconds.

| Tool | What |
| --- | --- |
| `get_live_meeting` | The call being recorded now. `since: "12:30"` returns only newer lines. |
| `list_meetings` | Meetings by date range (`from`/`to`, YYYY-MM-DD), `person`, `title`. |
| `search_meetings` | Words across all transcripts and notes (case and accents ignored). |
| `get_meeting` | One meeting: `part` = notes / transcript / all, optional `from`/`to` (mm:ss). |

For the Terminal build above, run the following from the project directory. If you built
in Xcode, use the executable inside your own build instead.

```sh
APP="$PWD/build/DerivedData/Build/Products/Debug/MeetingTranscriber.app/Contents/MacOS/MeetingTranscriber"

# Claude Code
claude mcp add --scope user meetings -- "$APP" --mcp

# Codex: ~/.codex/config.toml
# [mcp_servers.meetings]
# command = "<APP>"
# args = ["--mcp"]
```

Claude Desktop / Cursor (JSON config):

```json
{ "mcpServers": { "meetings": { "command": "<APP>", "args": ["--mcp"] } } }
```

Code: `MeetingTranscriber/MCP/`, entry point `App/Entry.swift`.

## License

Meeting Transcriber is available under the [MIT License](LICENSE).
The audio capture approach draws on [AudioCap](https://github.com/insidegui/AudioCap).
See [third-party notices](THIRD_PARTY_NOTICES.txt).
