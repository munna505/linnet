# Linnet

A small native SwiftUI Mac app for Claude Code. It drives your installed `claude` CLI in headless stream-JSON mode, so it uses your existing login/subscription, CLAUDE.md, memory, MCP servers (including Claude in Chrome), skills and subagents, exactly like the terminal.

> Linnet is an independent, unofficial project. It is not affiliated with, endorsed by, or sponsored by Anthropic. "Claude" and "Claude Code" are trademarks of Anthropic, PBC.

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

## Self-tests

```sh
.build/debug/Linnet --selftest <empty-dir>   # real turn: image, permission, Write, model switch
.build/debug/Linnet --indextest              # session index + history load timing
```

See `PLAN.md` for the protocol notes and design decisions.

## License

MIT — see [LICENSE](LICENSE).
