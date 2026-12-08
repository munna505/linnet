# Linnet

A small native SwiftUI Mac app for Claude Code. It drives your installed `claude` CLI in headless stream-JSON mode, so it uses your existing login/subscription, CLAUDE.md, memory, MCP servers (including Claude in Chrome), skills and subagents, exactly like the terminal.

![Linnet: switching projects, a streaming turn with tool cards, a permission prompt and a subagent](docs/media/demo.gif)

> Linnet is an independent, unofficial project. It is not affiliated with, endorsed by, or sponsored by Anthropic. "Claude" and "Claude Code" are trademarks of Anthropic, PBC.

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

## Build & run

```sh
./scripts/build-app.sh            # builds build/Linnet.app
./scripts/build-app.sh --install  # also copies it to /Applications
```

## Features

- Sessions sidebar grouped by project (reads `~/.claude/projects`), search, resume any session
- Streaming markdown, code blocks with copy, tables, collapsible thinking
- Tool-call cards with live status, diffs for edits, subagent output nested
- Inline permission cards (Allow / Always allow / Deny)
- Model picker (switches live), effort, permission mode (⇧Tab cycles)
- 5-hour and weekly usage bars, context meter
- Drag & drop images anywhere, ⌘V pastes images, attach button
- `/` slash-command menu, Esc interrupts, ⌘N new session, ⌘+/⌘− text size
- Notification + dock bounce when a background session finishes

| Project switcher | Inline permission cards | Subagent map |
|---|---|---|
| ![Project switcher](docs/media/project-switcher.png) | ![Permission card](docs/media/permission.png) | ![Agent map](docs/media/agents.png) |

## Demo video

The GIF and screenshots above are recorded automatically with made-up projects and chats. Nothing comes from your real `~/.claude`:

```sh
scripts/demo/record.sh          # dark + light; or: record.sh dark
```

See [`scripts/demo/README.md`](scripts/demo/README.md) for how it works.

## Self-tests

```sh
.build/debug/Linnet --selftest <empty-dir>   # real turn: image, permission, Write, model switch
.build/debug/Linnet --indextest              # session index + history load timing
```

See `PLAN.md` for the protocol notes and design decisions.

## License

MIT — see [LICENSE](LICENSE).
