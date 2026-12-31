# Claude Sidebar

A native macOS sidebar for the **Code tab of the Claude desktop app**. It lists your
Claude Code sessions grouped by project folder, in sections you arrange yourself, and has
an **Activity** view showing which sessions are running, which just finished, and which
need you to look at them.

The sidebar docks to the left edge of Claude's window, moving and resizing with it. You
can also undock it and use it as a free-floating window.

> This is an unofficial community project. It is not made by or affiliated with Anthropic.

<p align="center">
  <img src="docs/screenshot.png" alt="Claude Sidebar showing sessions grouped by project folder, in sections" width="290">
</p>

## Features

- **Projects view**: sessions grouped by folder. Folders go into sections you create, rename
  and reorder by drag and drop. Folders no section claims go under **其他 (Others)**.
  Sessions in a git worktree are listed under the project they came from, and side sessions
  appear nested under the session that started them.
- **No folder** drop-up for sessions started in Claude's scratch workspaces.
- **Activity view** (`⌘T`): *needs attention* (finished since you last looked), *running*,
  and *recently stopped*. While it is showing, `⌘1` to `⌘9` open the matching row.
- **Idle sessions still running**: Activity lists sessions idle for over a day whose Claude
  Code process (and its MCP servers) is still alive, with the memory each holds. Clicking one
  opens it in Claude, where archiving it frees that memory. Project rows mark them with 🌙.
- **MCP page** (server icon): every MCP server from `~/.claude.json` and the desktop app's
  config, by scope, with how many processes and how much memory each holds now. A global
  server can be moved to one project, made global again, or removed; each change runs
  `claude mcp` and first backs up `~/.claude.json` to
  `~/Library/Application Support/ClaudeSidebar/backups/` (last 10 kept).
- **Search** sessions by title or folder name.
- **Session actions**: open, start a new chat in a folder, rename, mark read or unread, copy
  the session link, reveal the folder in Finder, and archive. Archiving only hides the
  session in the sidebar; Claude keeps it, and it comes back when the session is used again.
- **Docking**: stays glued to Claude's main window and hides when Claude is hidden. Drag the
  right edge to change its width. When undocked it can be pinned on top of other windows.
- Never takes focus away from Claude. Clicks go through without activating the app, and
  the shortcuts are only held while Claude or the sidebar is frontmost, so other apps keep
  `⌘T` and the rest.

The interface text is currently in Chinese (Simplified). Translations are welcome.

## How it works

The project has two parts:

| Part | Where | What it does |
| --- | --- | --- |
| **Sidebar app** | `Sources/ClaudeSidebar` | SwiftUI and AppKit app that draws the sidebar and follows Claude's window. |
| **Companion mod** | `mod/codex-sidebar` | A Claude desktop mod that reads your sessions using Claude's own session tools and writes them to a file the app reads. It also has a simpler sidebar pane of its own inside Claude. |

The two talk through JSON files in `~/.claude/mods/`:

- `codex-sidebar-live/`: a session's own report that its turn started or ended, written at that moment.
- `codex-sidebar-bridge.json`: the session list, written by the mod after each turn starts or ends,
  every 10 seconds while a session runs, and once a minute otherwise.
- `codex-sidebar-commands.json`: rename and archive requests from the app.
- `codex-sidebar-results.json`: how those requests went.
- `codex-sidebar-focus.json`: the session focused in Claude's window, which the app highlights.
- `codex-sidebar-search.json` and `codex-sidebar-search-results.json`: a search of conversation
  contents from the app's search box, and what it found.

The app's own settings (sections, docking, read state) are kept in
`~/Library/Application Support/ClaudeSidebar/state.json`.

The app needs no special permissions. It reads window positions only, which macOS allows
without Accessibility or Screen Recording access.

## Requirements

- macOS 14 Sonoma or later
- The [Claude desktop app](https://claude.ai/download) with the Code tab, and mods enabled
- Swift 5.10 or later (Xcode 15.3+ or the Command Line Tools) to build

## Install

```bash
git clone https://github.com/<your-username>/ClaudeSidebar.git
```

```bash
cd ClaudeSidebar
```

**1. Install the companion mod.** This links `mod/codex-sidebar` into `~/.claude/mods/`:

```bash
./install-mod.sh
```

Then open a Claude Code session in the Claude desktop app. The mod only runs while at
least one session is open, so the sidebar shows a paused status when none is.

**2. Build and open the app:**

```bash
./build-app.sh
```

```bash
open ClaudeSidebar.app
```

The script builds a release binary, wraps it in `ClaudeSidebar.app` and signs it ad hoc. You
can move the app to `/Applications` if you like. To work on it, `swift run` also starts the
sidebar straight from the source.

## Developing the mod

The mod is TypeScript that runs inside the Claude desktop app. Its type stubs under
`mod/codex-sidebar/.claude-plugin/types/` are generated by Claude and are not checked in.
From the repository root:

```bash
claude plugin validate mod/codex-sidebar
```

```bash
claude plugin test mod/codex-sidebar
```

Changes take effect in newly opened Claude sessions.

## Project layout

```
Sources/ClaudeSidebar/
  App.swift           entry point, panel window, top-level view
  Store.swift         reads the bridge file, keeps state, sends commands
  Dock.swift          follows Claude's window
  HotKeys.swift       ⌘T and ⌘1–⌘9
  Models.swift        bridge and state types, path helpers
  ProjectsView.swift  sections and folders
  ActivityView.swift  the Activity view
  Rows.swift          session rows and their menus
  Theme.swift         colors, sizes, animations
mod/codex-sidebar/    the companion Claude mod
docs/screenshot.png   the README screenshot
build-app.sh          builds ClaudeSidebar.app
install-mod.sh        links the mod into ~/.claude/mods
```

## License

[MIT](LICENSE)
