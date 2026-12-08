# Demo recordings

`scripts/demo/record.sh` produces the README GIF, an MP4 and screenshots without any personal data
and without anyone touching the mouse.

```sh
scripts/demo/record.sh          # dark + light takes
scripts/demo/record.sh dark     # one take
```

Output goes to `build/demo/<appearance>/`: `linnet-demo.mp4` (1920 px, 60 fps), `linnet-demo.gif`,
and `NN-*.png` stills. Copy the ones you want into `docs/media/`.

The first run asks for Screen Recording permission for **Linnet Demo**. Allow it in
System Settings › Privacy & Security › Screen & System Audio Recording, then run again. While a take
records (~50 s), leave the Mac alone: the app drives itself, and clicking into it would get in the way.

## How it works

- **Separate app.** `scripts/build-app.sh --demo` builds `build/Linnet Demo.app` with its own bundle id
  (`local.linnet.demo`), so its settings, caches and permissions never mix with the real Linnet.
  All demo code is gated on that bundle id.
- **Made-up data.** `seed.py` builds a sandbox in `~/LinnetDemo` (override with `LINNET_DEMO_ROOT`):
  six fictional projects under `home/Developer/` and chats under `home/.claude/projects/`. The demo
  app treats `home` as `~` and reads nothing from the real `~/.claude`.
- **Scripted replies.** `fake-claude` is bundled in the app and used instead of the `claude` CLI. It speaks
  the same stream-JSON protocol and replays a scripted turn (thinking, tool calls, an edit, a permission
  prompt, a subagent, a summary), so every take is identical and costs no tokens.
- **Autopilot.** `LINNET_DEMO_AUTOPILOT=1` runs `DemoDirector`, which sends real mouse and keyboard
  events to the app: it opens the project switcher, types, presses ⌘N and Return, and clicks Allow.
- **Recorder.** `LINNET_DEMO_RECORD=<file.mp4>` runs `DemoRecorder`, which captures only Linnet's own
  windows with ScreenCaptureKit (no desktop, other apps or real cursor). It frames the window on a
  gradient with a shadow, and draws a smooth cursor, click ripples and key labels.

To change the story, edit the storyboard in `Sources/Linnet/Demo/DemoDirector.swift` (`run()`), the
scripted turn in `fake-claude` (`forecast_turn`), and the chats in `seed.py`.
