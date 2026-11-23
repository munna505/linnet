# Native Claude Code app for macOS (SwiftUI) — build plan

Personal-use Mac app: a native SwiftUI front end that drives the installed `claude` CLI in headless mode. Not for distribution. This file is the brief for whoever writes the code.

## What was verified on this machine (2026-11-16)

Checked against Claude Code 2.1.325, Swift 6.4, Xcode 27.0, macOS 27.0.1.

- Headless streaming works with:
  `claude -p --input-format stream-json --output-format stream-json --verbose --include-partial-messages`
- A user turn is one JSON line on stdin:
  `{"type":"user","message":{"role":"user","content":"..."}}`
- Stdout is one JSON object per line. Types seen in a simple turn:
  - `system` / `init`: `session_id`, `model`, `cwd`, `tools`, `mcp_servers`, `slash_commands`, `skills`, `agents`, `permissionMode`
  - `system` / `status`
  - `stream_event`: wraps raw API events (`message_start`, `content_block_start`, `content_block_delta`, `content_block_stop`, `message_delta`, `message_stop`); carries `parent_tool_use_id`
  - `assistant`: the complete message once a block finishes
  - `rate_limit_event`: `rate_limit_info.unifiedWindows.five_hour` and `.seven_day`, each with `utilization` (0–1), `resetsAt` (unix seconds), `status`
  - `result`: `total_cost_usd`, `usage`, `modelUsage`, `duration_ms`, `num_turns`, `stop_reason`, `is_error`, `permission_denials`
- Sessions are stored at `~/.claude/projects/<encoded-cwd>/<session-id>.jsonl`. Record types that matter for the UI:
  - `user`, `assistant`: the transcript (`message`, `uuid`, `parentUuid`, `timestamp`, `cwd`, `isSidechain`, `isMeta`)
  - `ai-title`: `aiTitle`, the session title for the sidebar
  - `last-prompt`: `lastPrompt`
  - `cost-state`: `totalCostUSD`, `modelUsage`
  - Everything else (`api-request`, `queue-operation`, `file-history-snapshot`, …) is ignored.
- Useful flags: `--resume <id>`, `--session-id <uuid>`, `--model`, `--effort`, `--permission-mode` (`manual`, `acceptEdits`, `auto`, `plan`, `dontAsk`, `bypassPermissions`), `--permission-prompts host|none`, `--permission-prompt-tool`, `--fork-session`, `--no-session-persistence`, `--replay-user-messages`, `--name`.

## Not verified yet (milestone 0 settles these)

1. **Permission prompts.** Expected: with `--permission-prompt-tool stdio` the CLI writes a `control_request` (subtype `can_use_tool`) to stdout and waits for a `control_response` on stdin. Confirm the exact flag value and both JSON shapes.
2. **Interrupt.** Expected: a `control_request` with subtype `interrupt` on stdin stops the current turn and keeps the process alive. Fallback is SIGINT.
3. **Image input.** Expected: `content` as an array with a base64 `image` block next to the `text` block.
4. **Changing model or permission mode mid-session.** Expected: control requests (`set_model`, `set_permission_mode`). Fallback is restarting the process with `--resume` and new flags.
5. **Markdown library.** MarkdownUI (gonzalezreal/swift-markdown-ui) is the first candidate; check its current status and streaming performance before committing.

## Decisions

- **Target:** macOS 27, Swift 6 strict concurrency, SwiftUI with `@Observable`. Xcode project, no App Sandbox (the app must spawn processes and read `~/.claude`). Signed to run locally only.
- **Process model:** one long-lived `claude` process per open session, started with the session's project folder as its working directory. Turns are sent over stdin. This keeps the prompt cache warm and avoids CLI startup on every turn. Processes for sessions that are not open are not running.
- **Auth:** none in the app. The CLI uses the existing login. If the CLI reports an auth error, show "run `claude` in a terminal to log in". Never read the keychain or call the API directly.
- **Finding the binary:** GUI apps do not inherit the shell `PATH`. On first launch resolve it with `/bin/zsh -lc 'command -v claude'`, store the path, and capture the login-shell environment to pass to the child (MCP servers and `node` need it).
- **Tolerant decoding:** the CLI updates often. Decode into an enum with an `unknown(type, rawJSON)` case, never fail on missing or extra fields, and log unknown types to a debug pane.
- **History comes from the JSONL files, live state comes from the stream.** Read `cwd` from the records inside a session file; the folder name is a lossy encoding and must not be decoded back to a path.
- **Default look:** pure black background, `#c6ccdc` text, Iosevka Charon Mono Medium 17, no proportional fonts.

## Architecture

```
Linnet/
  Engine/
    CLILocator.swift        find binary, capture login-shell env
    ClaudeProcess.swift     actor: Process + pipes, line framing, send/interrupt/terminate
    StreamEvent.swift       Codable enum for stdout events (with .unknown)
    ControlProtocol.swift   control_request / control_response types
  Sessions/
    SessionIndex.swift      scan ~/.claude/projects, titles, mtimes; FSEvents watcher
    TranscriptLoader.swift  JSONL -> [Message] for history (background, streaming read)
    LiveSession.swift       @Observable: messages, streaming state, pending permission, usage
  Models/
    Message.swift           Message, ContentBlock (text, thinking, toolUse, toolResult, image)
    Usage.swift             RateLimits (5h, 7d), SessionCost, context tokens
  UI/
    Sidebar/                projects -> sessions, usage footer
    Transcript/             message list, markdown block, tool-call cards, diff view
    Composer/               multiline input, attachments, model/mode/effort pickers
    Permission/             inline approval card
    Debug/                  raw event log
```

Data flow: `ClaudeProcess` emits `AsyncStream<StreamEvent>` → `LiveSession` reduces events into observable state on the main actor → views render.

## UI

- **Sidebar:** projects (grouped by `cwd`), each with its sessions sorted by last modified, titled from `ai-title` with `last-prompt` as fallback. "New session" picks a folder. Footer shows the 5-hour and weekly limit bars with reset times, from the latest `rate_limit_event`.
- **Transcript:** user and assistant messages, collapsible thinking, tool calls as compact cards (tool name, one-line summary, expandable input and result). `Edit`/`Write` calls render as a diff from `old_string`/`new_string`. Subagent output (non-null `parent_tool_use_id`) nests under its parent tool card.
- **Composer:** Enter sends, Shift+Enter inserts a newline, Esc interrupts. Image paste and drag-in. `/` opens the slash-command list from `init`. Pickers for model, effort and permission mode.
- **Header:** session title, model, context usage, session cost from `result.total_cost_usd`.
- **Permission card:** appears inline when a tool needs approval, with Allow, Always allow and Deny.

## Performance rules

These are where a SwiftUI chat app gets slow, so they are requirements:

- Coalesce streaming deltas and update the UI at most about 30 times per second.
- Only the message being streamed re-renders. Finished messages are immutable values with stable IDs, and their parsed markdown is cached.
- The transcript uses a lazy container. Long tool results are truncated with "show more".
- JSONL loading and parsing run off the main actor. Large sessions load the tail first.
- Smooth scrolling is a hard requirement. Test at M2 with a real 500+ message session, including scrolling while a reply streams. If the SwiftUI lazy container hitches or jumps, replace only the transcript with an AppKit `NSTableView` (or TextKit 2 text view) wrapped in `NSViewRepresentable`; the rest of the app stays SwiftUI.
- Auto-scroll follows the stream only while the user is at the bottom; scrolling up stops it.
- The sidebar index reads only the records it needs (title, last prompt, mtime) and caches them keyed by file mtime.

## Milestones

Each milestone ends with something runnable.

- **M0 — Protocol spike (no UI).** A small Swift command-line target that starts `claude`, sends a prompt, prints events. Settle the five unverified items above. Save captured event streams as fixture files for decoder tests.
- **M1 — Engine and bare chat.** `CLILocator`, `ClaudeProcess`, `StreamEvent` decoding with fixture tests, `LiveSession`, one window with streaming plain text for a single new session in a chosen folder.
- **M2 — Real transcript.** Markdown and code blocks, thinking, tool-call cards, permission card, interrupt, error states (CLI missing, not logged in, process crashed).
- **M3 — Sidebar and history.** `SessionIndex`, `TranscriptLoader`, resume, new session, live refresh when files change.
- **M4 — Usage and controls.** Limit bars, session cost, context meter, model/effort/permission-mode pickers.
- **M5 — Polish.** Diff rendering, image paste, slash commands, keyboard shortcuts, a notification when a turn finishes in the background, theme settings.

## Risks

- **CLI format drift.** Mitigated by tolerant decoding, fixture tests and the debug pane. Record the CLI version the app was last tested with and show a notice when it differs.
- **Orphaned processes.** Terminate all child processes on quit and on session close; put each child in its own process group so its subprocesses die with it.
- **Same session open twice.** Resuming a session that is live in a terminal or VS Code can interleave writes. Detect a recently modified session file and warn before resuming.
- **Environment mismatch.** MCP servers failing to start is almost always a `PATH` problem; the captured login-shell environment addresses it.

## Out of scope for the first version

File tree, code editor, embedded terminal, IDE diagnostics, multiple windows, plugin management UI, background/cloud sessions.

## Additions (2026-11-23)

- **Milestone 0 also checks:** the `claude-in-chrome` MCP server and the `browser` subagent show up in the `init` event (`mcp_servers`, `agents`) when the CLI runs headless from the app, and a browser task's permission prompts arrive as `can_use_tool` control requests. If Chrome isn't connected by default in headless mode, find the flag or setting that turns it on.
- **Must-haves confirmed by the user:** the usage display (5h/7d limits) and a one-click model picker in the composer, like the VS Code extension. If switching model mid-session doesn't work as a control request, restart with `--resume <id> --model <new>` without the user noticing.
- **Thinking animation:** an animated indicator while a turn is running (in the style of the VS Code extension's playful spinner, drawn ourselves in SwiftUI), plus rotating status words. Respect Reduce Motion.

## Status (2026-11-23)

M0 done against CLI 2.1.330. All verified:
- `--permission-prompt-tool stdio` → `control_request` `can_use_tool` (fields `tool_name`, `input`, `description`, `permission_suggestions`, `tool_use_id`); answer with `control_response` `{subtype: success, request_id, response: {behavior: allow, updatedInput} | {behavior: deny, message}}`.
- Interrupt: `control_request {subtype: interrupt}`; process stays alive.
- Images: content array with `{type: image, source: {type: base64, media_type, data}}`.
- `set_model` control request works live. `--chrome` loads claude-in-chrome; agents list includes `browser`.

M1–M5 first pass built in one go (no external dependencies, own markdown renderer). Known gaps: text selection is per block (not across messages); effort change restarts the process on next message; context meter assumes 200k.
