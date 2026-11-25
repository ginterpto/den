# Den

A native macOS terminal home for coding agents (**Claude Code**, **Codex**, **Antigravity**) and plain shells, with a pixel pet that keeps an eye on every session for you.

Built with SwiftUI + [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm).

## Features

- **Session sidebar.** Drag to reorder (Den never re-sorts it). Each cell is tinted in its own colour with a frame, and shows a live status pill, the project name, and the branch or worktree it's on with a changed-files count.
- **Precise status** for Claude and Codex through lifecycle hooks Den adds to its own sessions (your config isn't modified): *Thinking · Working · Background · Needs you · Done · Idle · Ended*. Other programs use an activity heuristic.
- **New session** (⌘N): pick Claude / Codex / Antigravity / Shell, a folder (recent list, drag & drop), an optional first prompt, a colour, extra CLI args, and optionally a **new git worktree** on its own branch.
- **Previous sessions**: everything open at quit, plus sessions closed during the last run, can be resumed in one click. Claude resumes the exact conversation (Den assigns the session id), Codex resumes by thread id, Antigravity continues the last one.
- **The pet**: always on top, on every Space. It acts out the most urgent state across all sessions, talks in speech bubbles ("den is done: …"), and celebrates or waves for attention. Click it to jump to the session that needs you. It wanders when idle, falls asleep when everything is quiet, and shows a dot per session. Drag it anywhere; right-click for options.
- **Your own pets**: drop images (or a folder) onto the pet. See [docs/PETS.md](docs/PETS.md). Three starter pets made with Codex: **Byte** the cat, **Mochi** the axolotl, **Bolt** the robot.
- **The selected pet is the app icon**, in the Dock while running and on the app bundle so it stays after quitting.
- **References panel**: images, Markdown, PDFs, HTML and text files that a session mentions, edits or that you drop into it. Each is scaled to fit, kept in first-seen order, and live-reloaded. The panel is resizable and Den remembers its width. Click to view large, double-click to open.
- **Copy / paste / drag & drop** in the terminal. Dropping files types their escaped paths as a paste, so agents attach dropped images. Images dragged from a browser are saved first.
- **Plain terminal** (⌘J) split under any session, in that session's current folder or worktree.
- **Extras**: command palette (⌘K), ⌘1–9 to switch, ⌘⇧A to jump to whoever needs you, Find (⌘F), text size (⌘+ / ⌘−), notifications with click-to-focus, Dock badge, menu bar status item, quit protection while agents work, Reveal in Finder / Open in editor, and the `den` CLI.

## The `den` command

```sh
ln -s ~/Applications/Den.app/Contents/Resources/bin/den ~/.local/bin/den
den                    # new-session sheet for this folder
den claude "fix the failing tests"
den ~/proj codex
den shell
```

## Build

Requires macOS 14+ and Xcode (Swift 6 toolchain).

```sh
tools/build_app.sh --install   # builds build/Den.app, installs to ~/Applications and opens it
swift test                     # core logic tests (status machine, launch commands, paths, pets)
```

## Layout

| Path | What |
|---|---|
| `Sources/DenCore` | Engine-free logic: status state machine, hook events, launch commands, path extraction, pet packs, pet brain |
| `Sources/Den` | The app: SwiftUI views, terminal hosting, session store, pet window, icon |
| `Sources/DenHook` | `den-hook`, the tiny helper the agents' hooks call; it appends events for Den to read |
| `Sources/Den/Resources/Pets` | Starter pets |
| `tools/art` | Codex pet generation (`gen_all_pets.sh`) and sprite processing (`process_pets.py`) |

## How status works

Den starts each agent with `DEN_SESSION_ID` and `DEN_EVENTS_DIR` in its environment.
- **Claude** runs with `--settings ~/Library/Application Support/Den/claude-hooks.json`. That file adds hooks (SessionStart, UserPromptSubmit, Pre/PostToolUse, PermissionRequest, Notification, Stop, Subagent*, PreCompact, SessionEnd) which call `den-hook`. It also gets `--session-id`, so the conversation can be resumed later.
- **Codex** runs with `-c notify=[den-hook…]` (finished turns plus the thread id). Full lifecycle hooks are optional in Settings, because Codex asks you to review them once.
- `den-hook` appends one JSON line per event and posts a Darwin notification. Den reads the new lines and updates the session's state machine (`SessionActivity`).
