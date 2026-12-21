# Linnet: a native Mac app for Claude Code

**A lightweight, native macOS GUI for the Claude Code CLI.** Read long answers comfortably, start a chat in a second, and keep your Mac fast. Linnet is written in SwiftUI. It isn't Electron, and it doesn't need an editor running.

![Linnet, a native macOS app for Claude Code: switching projects, a streaming reply with tool cards, a permission prompt and a subagent](docs/media/demo.gif)

> Linnet is an independent, unofficial project. It is not affiliated with, endorsed by, or sponsored by Anthropic. "Claude" and "Claude Code" are trademarks of Anthropic, PBC.

## Why Linnet?

Claude Code is great, but where you use it matters:

- **In the terminal**, long replies are hard to read. Scrollback is clumsy, formatting is limited to what a terminal can show, and finding something Claude said ten minutes ago means a lot of scrolling.
- **In VS Code**, you wait for the editor to start and the extension to load before you can type, and you carry a whole editor around just to chat.
- **The Claude desktop app** has far more features, but it's a large Electron app.

Linnet is the middle ground: a **small, native Mac app** that does one thing well. It gives Claude Code a clean, readable chat window. It runs the `claude` CLI you already have installed, so you keep your login, subscription, `CLAUDE.md`, memory, MCP servers, skills and subagents, exactly as in the terminal.

### At a glance

|  | Linnet | Claude Code in Terminal | Claude Code in VS Code | Claude desktop app |
|---|---|---|---|---|
| Reading long replies | Rendered markdown, tables, code blocks, easy scrolling | Terminal scrollback | Good | Good |
| Time until you can type | As fast as any Mac app | Fast | Wait for VS Code and the extension | Electron app start |
| App size (measured on one Mac) | **6 MB** | n/a | VS Code + extension | 670 MB |
| Memory used by the app itself | **188 MB** | n/a | VS Code + extension | 959 MB |
| Features | Focused on Claude Code chats | Full Claude Code | Full Claude Code + editor | The most features |

### Memory, measured side by side

We ran **5 Claude Code sessions in each app** on the same Mac and measured memory with macOS's physical footprint (the number Activity Monitor shows):

|  | Linnet | Claude desktop app |
|---|---|---|
| Memory used by the app itself | **188 MB** | **959 MB** |

**Linnet uses about a fifth of the memory of the Claude desktop app.**

These numbers leave out the sessions on purpose. In both apps, each Claude Code session runs as its own `claude` process, and its memory depends on the conversation, not on the app around it.

## Features

- **Readable chats:** streaming markdown, tables, code blocks with copy, selectable text across paragraphs, collapsible thinking, light and dark mode, adjustable text size (⌘+ / ⌘−)
- **Projects:** a searchable in-window project switcher, one window per project folder, Open Recent and Dock menu
- **Sessions:** every Claude Code session grouped by project, full-text search across all chats, resume any session, short AI titles, archive and delete
- **Tool calls you can follow:** cards with live status, diffs for edits, nested subagent output, and an agent map of every subagent in the session
- **Permissions inline:** Allow, Always allow or Deny right in the chat, with keyboard shortcuts
- **Control:** model picker (switches live), effort level, permission mode (⇧Tab cycles)
- **Usage at a glance:** 5-hour and weekly limit bars, plus a prompt-cache countdown
- **Input:** drag and drop or paste images, voice dictation, a `/` slash-command menu, `/btw` side questions, and follow-ups you can queue while Claude works; Esc interrupts
- **Background work:** a notification and Dock bounce when a session finishes
- **Sign in from the app** if the CLI isn't logged in yet

| Project switcher | Inline permission cards | Subagent map |
|---|---|---|
| ![Linnet project switcher for Claude Code projects](docs/media/project-switcher.png) | ![Claude Code permission prompt in Linnet](docs/media/permission.png) | ![Claude Code subagent map in Linnet](docs/media/agents.png) |

## Install

**Requirements:** macOS 15 or later (Apple Silicon or Intel) and [Claude Code](https://claude.com/claude-code) installed. If you're not signed in to Claude Code yet, Linnet walks you through it.

1. Download the latest `Linnet-x.y.z.dmg` from [Releases](https://github.com/munna505/linnet/releases/latest).
2. Open the DMG and drag **Linnet** into **Applications**.
3. Open Linnet. The first time, macOS blocks it because the app isn't notarized by Apple (see below).

### Opening it the first time

Linnet is free and open source, and it isn't signed with a paid Apple Developer ID. macOS therefore shows *"Apple could not verify 'Linnet' is free of malware…"* the first time you open it. To allow it, do this once:

1. Click **Done** on that message. Don't click Move to Trash.
2. Open **System Settings → Privacy & Security**.
3. Scroll down to **Security**. Next to *"Linnet was blocked to protect your Mac"*, click **Open Anyway**.
4. Enter your Mac password, then click **Open Anyway** again.

After that, Linnet opens normally.

**Or use Terminal** instead of steps 1–4:

```sh
xattr -dr com.apple.quarantine /Applications/Linnet.app
```

You can always check the source in this repo or build it yourself (below).

## Build from source

```sh
./scripts/build-app.sh            # builds build/Linnet.app
./scripts/build-app.sh --install  # also copies it to /Applications
./scripts/build-app.sh --dmg      # universal build/Linnet-<version>.dmg for a release
```

## FAQ

**Is Linnet an official Anthropic app?**
No. It's an independent, open-source project that runs the official Claude Code CLI.

**Does it need an API key?**
No. Linnet uses whatever login your `claude` CLI already has, whether that's a Claude subscription or an API key.

**Does it work with my CLAUDE.md, MCP servers, skills and subagents?**
Yes. Linnet runs the CLI in headless stream-JSON mode, so everything you've set up for Claude Code applies, including Claude in Chrome.

**Can I keep using the terminal or VS Code too?**
Yes. Linnet reads the same session files as the CLI, so you can start a chat in one place and resume it in another.

**Why is it so much lighter than the Claude desktop app?**
Linnet is a native SwiftUI app. It doesn't bundle a browser engine the way Electron apps do, so it needs a fraction of the disk space and memory.

**Does it run on Windows or Linux?**
No. Linnet is macOS only.

**Is it free?**
Yes. It's MIT licensed. You need Claude Code and a Claude plan or API access to use it.

## Development

### Demo video

The GIF and screenshots above are recorded automatically with made-up projects and chats. Nothing comes from your real `~/.claude`:

```sh
scripts/demo/record.sh          # dark + light; or: record.sh dark
```

See [`scripts/demo/README.md`](scripts/demo/README.md) for how it works.

### Self-tests

```sh
.build/debug/Linnet --selftest <empty-dir>   # real turn: image, permission, Write, model switch
.build/debug/Linnet --indextest              # session index + history load timing
.build/debug/Linnet --logictest              # markdown, permissions, agent turns, crashes (no login needed)
```

See `PLAN.md` for the protocol notes and design decisions.

## License

MIT — see [LICENSE](LICENSE).
