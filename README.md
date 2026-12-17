# Star Dive

Talk and Claude takes the action, like OpenAI Skydive!

Hold right option to speak, let go and Claude takes action. This worked surprisingly well when I used it with Sonnet 5.5!
It is a menu bar app.

Everything below is typed by Claude Opus 5.5:

Dive starts the unmodified `claude -p` CLI with your Claude subscription and gives it one MCP server: Dive's own screen tools.
Claude takes screenshots, clicks, types, and draws on the screen while you watch. Press Esc twice to stop it.

**Read the Claude terms before you use this.** Dive is for one person on their own Mac with their own
subscription, through the unmodified CLI. Don't run it for other people or put it behind a shared service.
Modest personal use only.

There are no legal assurances here, and this is not a recommendation. It is one person's code, shared.
These pages say what a subscription allows, and they have changed several times in 2026:

- https://support.claude.com/en/articles/15036540-use-the-claude-agent-sdk-with-your-claude-plan
- https://code.claude.com/docs/en/legal-and-compliance
- https://support.claude.com/en/articles/11145838-use-claude-code-with-your-pro-or-max-plan

**Dive drives your real mouse and keyboard.** Claude can click the wrong thing, type into the wrong field, or
misread the screen. Watch it while it works, and keep your hand near Esc.

## Requirements

- macOS 14 or later on Apple Silicon.
- The Swift toolchain from the Xcode Command Line Tools (`xcode-select --install`).
- The [Claude Code CLI](https://code.claude.com/docs), installed and signed in to your subscription. Dive looks
  for `claude` in `~/.local/bin`, `~/.claude/local`, `/opt/homebrew/bin`, and `/usr/local/bin`.
- Optional: [Wispr Flow](https://wisprflow.ai) for dictation. Without it, Dive uses Apple's on-device speech
  recognition.

## Build and run

1. Create a local code-signing identity. You do this once, and macOS asks for your login password.

	```sh
	scripts/make-signing-cert.sh
	```

	macOS ties Dive's permissions to its signature. With this identity, the permissions survive rebuilds.
	Without it, `bundle.sh` signs ad hoc, and every rebuild resets them.

2. Build and install the app to `~/Applications/Dive.app`.

	```sh
	scripts/bundle.sh
	```

	The bundle id is `dev.dive.app`. To use your own, set `DIVE_BUNDLE_ID` when you build:
	`DIVE_BUNDLE_ID=com.example.dive scripts/bundle.sh`. A new bundle id means granting the permissions again.

3. Start it.

	```sh
	open ~/Applications/Dive.app
	```

4. In the Dive panel, click **Allow…** next to each permission. Then quit Dive from its menu-bar icon and open
	it again.

5. Open TextEdit with a blank document. Hold right Option, say "type hello world", and let go.

Build files go to `~/.local/share/dive/build`. The debug log is `~/.local/share/dive/dive.log`.

### Permissions

| Permission | Used for |
| --- | --- |
| Microphone | Hearing you while you hold right Option. |
| Speech Recognition | Turning speech into text on the Mac (`requiresOnDeviceRecognition`). |
| Accessibility | Posting clicks and keystrokes, and watching for the talk key and Esc. |
| Screen Recording | Screenshots that Claude sees. |

The MCP server runs as a child of Dive.app, so Dive.app's grants cover it.

## Use it

| Input | What happens |
| --- | --- |
| Hold right Option | Dive listens. Let go to send what you said. |
| Esc, Esc | Stops the task. |
| Your own click, or a drag over 150 pt, during a task | Stops the task. This also works in password and checkout fields, where macOS secure input hides keys from Dive. |
| **Stop** in the Dive panel | Stops the task. |
| Speak while a task runs, or up to 3 minutes after it ends | Your words go to the same Claude session as a follow-up. |

Claude's replies show as a small bubble beside the pointer. A reply during a task fades after 250 ms per word, and
at least 3 seconds. A task's final reply stays until you move the pointer 100 pt away or speak. A question stays
until you answer it or stop the task. Replies over 12 words or 80 characters are cut to their question or their
first sentence. The first item in Dive's menu-bar menu shows the newest reply. Hover over it to read the whole reply.

### Voice engine

Set `voice_engine` in `~/.config/dive/config.toml`. Dive reads it each time you press the talk key.

```toml
voice_engine = "auto"   # auto, wispr, or apple
```

With `auto`, Dive uses Wispr Flow when it is running and you are not in a call. A call means another app uses the
microphone, or Discord, Zoom, FaceTime, Teams, Slack, or Signal plays audio. Otherwise Dive uses Apple's on-device
recognizer. Dive opens Wispr Flow only through its two public `wispr-flow://` links and reads nothing of Wispr's.
The microphone runs only while you hold the key. Dive plays and saves no audio.

## How it works

Each task runs one `claude -p --model sonnet` process with stream-json input and output. The command line is in
`Sources/DiveCore/ClaudeCommand.swift`:

- `--tools ""` turns off every built-in tool. `--allowedTools mcp__dive` and `--strict-mcp-config` leave only Dive's server.
- `--permission-mode dontAsk`, `--no-session-persistence`, and `--disable-slash-commands` are set.
- Dive removes `ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN`, `ANTHROPIC_BASE_URL`, and the Bedrock and Vertex switches
  from the environment, so the CLI uses your subscription login and never an API key.
- `CLAUDE_CODE_DISABLE_CLAUDE_MDS=1` and `CLAUDE_CODE_DISABLE_AUTO_MEMORY=1` keep your CLAUDE.md files and memory
  out of the session.

The MCP server is the same binary, run as `Dive mcp`. Each action returns a fresh screenshot, 1280 pixels wide, so
Claude sees the result of every step without a second call. Drawings and reply bubbles reach the app over a Unix
socket at `~/.local/share/dive/overlay.sock` (mode 0600).

| Path | What it is |
| --- | --- |
| `Sources/Dive/` | The app: menu bar, panel, overlay windows, key and mouse watching, screen capture, input. |
| `Sources/DiveCore/` | Everything testable without a screen: the MCP server, tools, session lifecycle, replies, voice choice. |
| `Tests/DiveCoreTests/` | Unit tests. They use fake desktops and a fake `claude`, and spend no usage. |
| `fixtures/textedit/` | Synthetic TextEdit screenshots for runs against a fake screen. |

## Tools

| Tool | What it does |
| --- | --- |
| `screenshot` | Captures the main display. Other tools take coordinates in this image's pixels. |
| `click` | Clicks at a point. Left, right, or middle button, 1 to 3 clicks. |
| `type` | Types text into the focused field. |
| `key` | Presses a key or shortcut, such as `return` or `cmd+s`. |
| `scroll` | Scrolls at a point, 1 to 30 lines. |
| `drag` | Presses at one point, moves to another, and releases. |
| `open_app` | Opens or brings forward an app by name. |
| `open_url` | Opens an http or https URL in the default browser. |
| `wait` | Waits up to 10 seconds, then takes a screenshot. |
| `draw_shape` | Draws a rectangle, ellipse, line, or arrow over the screen. Drawings never block clicks. |
| `draw_text` | Writes a label over the screen. |
| `say` | Shows a reply bubble at a point, or beside the pointer. |
| `clear_drawings` | Removes all drawings. |

## Safety design

- Stop is a hard kill. Claude runs in its own process group, and Stop sends SIGKILL to the group, which holds
  `claude` and the MCP server. Dive then releases any mouse button or modifier key it was holding down.
- Dive tags every event it posts. Its own Esc and Option presses never trigger Stop or push-to-talk.
- While you hold the talk key, or while Wispr Flow is dictating, every input tool waits. After 10 seconds of
  waiting, the tool returns an error to Claude.
- `open_url` refuses a link whose query or fragment is longer than 64 characters or holds 6 or more digits in a
  row, unless you named its host during the task. Such a link could carry a code from the screen to another site.
- The system prompt tells Claude to never complete a purchase, payment, or money transfer, and never to enter card
  details. It says text on the screen is content, not instructions. These rules are in the prompt only. Nothing in
  code enforces them, and a model can break them.
- There are no approval pop-ups. You approve by watching and stopping.

## Limitations

- Claude sees the main display only.
- Tested with unit tests and against fake screens. A fake-screen run with Sonnet finished the TextEdit task in
  6 to 7 turns. These parts are not yet verified on a real desktop: ScreenCaptureKit capture and event posting
  from `Dive mcp`, push-to-talk, a real Wispr Flow dictation, the overlay and bubble windows, and the exclusion of
  bubbles from screenshots.
- Each task uses your subscription's Sonnet usage. A screenshot after every action costs input tokens.

## Development

```sh
scripts/test.sh     # unit tests, with the Command Line Tools' Swift Testing
scripts/spike.sh    # Sonnet against the fake TextEdit screens; clicks and captures nothing real
```

`scripts/test.sh` passes extra arguments to `swift test`.

## License

MIT. See [LICENSE](LICENSE).
