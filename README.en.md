# AI Stage

[简体中文](README.md) | **English**

<p align="center">
  <img src="assets/demo.gif" alt="AI Stage demo" width="960">
</p>

<p align="center">
  <a href="https://github.com/kekeforever/AI-Stage/releases/download/v1.2.0/AI-Stage-promo-1080p.mp4">🎬 HD promo video (1080p MP4)</a>
</p>

**AI Stage** is a native macOS workbench that pulls all your local AI clients into one stage. It works with the ChatGPT, Codex, Claude, Gemini, DeepSeek, Cursor, Windsurf, Grok, MiniMax, Doubao, Kimi and Cherry Studio apps already installed on your Mac. A frosted-glass control strip stays on the left edge (or the top) of the screen. You can switch between apps in an immersive single-window mode or compare two side by side. You can also see at a glance which background tasks are running, waiting for review, or finished.

> macOS does not let one process re-parent another app's windows. AI Stage uses the Accessibility API (`AXUIElement` / `AXObserver`), `NSWorkspace` and `CGWindowListCopyWindowInfo` to snap windows, split the screen, auto-hide and sense status. **Status sensing does not read chat text.**

---

## Features

- **Always-on frosted-glass strip**: switch between a **vertical sidebar** on the left (200 pt expanded / 64 pt compact) and a **horizontal tab bar** on top. The strip can stay on top so browsers and IDEs don't cover it.
- **Split Stage (side-by-side)**: right-click any app to compare two side by side, swap the left and right windows, or leave split mode with one click.
- **Prompt Launcher**: type a prompt once at the top of the overview, then click any AI icon. The prompt is copied and that app's window comes to the front, so you can paste it with `⌘V` and compare answers across models.
- **One-click scan for local AI apps**: finds 20+ popular AI clients and coding assistants in `/Applications` and `~/Applications`.
- **Local status sensing and native notifications**: process-tree aggregation (`ps` + `proc_pidinfo`), read-only local session/log adapters (Codex, ChatGPT, Claude MCP, MiniMax, DeepSeek, Gemini, Grok Bot), Dock badges and detection of Accessibility review prompts. When a background task enters "Awaiting review" or "Finished", AI Stage can send a native macOS notification and a soft sound.
- **Config backup and migration**: import and export JSON config, automatic recovery from a corrupt file (`config.corrupt.json`), and one-click restore of the default list.

---

## Download

Grab the latest `AI-Stage-<version>-macOS-arm64.zip` from the [Releases page](https://github.com/kekeforever/AI-Stage/releases/latest). It is built for Apple silicon and needs macOS 14.0 (Sonoma) or later. Unzip it and drag `AI Stage.app` into your Applications folder.

The build is ad-hoc signed and not notarized by Apple, so on first launch:

1. Right-click `AI Stage.app` in Finder, choose **Open**, then click **Open** again. Or run this in Terminal:

   ```bash
   xattr -dr com.apple.quarantine "/Applications/AI Stage.app"
   ```

2. Go to **System Settings → Privacy & Security → Accessibility** and allow AI Stage. Without this permission it cannot move or resize other apps' windows.

On an Intel Mac, build from source as described below.

---

## Requirements

- macOS 14.0 (Sonoma) or later, Apple silicon or Intel
- Swift 5.9+ (Command Line Tools or Xcode is enough; no third-party dependencies)

## Build from source

```bash
chmod +x build-app.sh
./build-app.sh
```

The script runs `swift build -c release`, packages `build/AI Stage.app` with the high-resolution rounded icon (`packaging/AppIcon.icns`), signs it and installs it to `/Applications/AI Stage.app`. To package without installing:

```bash
INSTALL=0 ./build-app.sh
```

If the login keychain already has a code-signing identity named **AI Stage Local**, the build uses it. Otherwise this build is still ad-hoc, and the script tells you to run:

```bash
./make-signing-identity.sh
```

That creates a self-signed certificate with openssl, imports it into the login keychain, and trusts it for code signing only. After you switch to that identity, allow AI Stage once in **System Settings → Privacy & Security → Accessibility**. Later rebuilds signed with the same identity stay the same app, so that grant remains. Ad-hoc builds get a new signature every time, and the grant has to be given again.

Run the core unit tests (they use the Swift `Testing` framework and only need the Command Line Tools):

```bash
swift test
```

> Ad-hoc rebuilds get a new signature, and macOS treats each one as a different app. Use `./make-signing-identity.sh` so later rebuilds keep the Accessibility grant. If you stay on ad-hoc, turn AI Stage off and on again in the Accessibility list after each reinstall, or remove it and add it back.

---

## Global hotkeys

| Hotkey | Action |
| --- | --- |
| `⌥0` | Open or close the AI Stage overview |
| `⌥1` – `⌥9` | Switch to and snap the 1st to 9th app in your list |
| `` ⌥` `` | Quickly flip between the two most recently used AI apps |

---

## Status reference

| Status | Meaning |
| --- | --- |
| **Not running** | No local process (apps that aren't installed are additionally marked "Not installed") |
| **Launching** | Transitional state after you click an app, until its process shows up (10 seconds at most; an already-running process never gets stuck here) |
| **Running** | Local sessions/logs are being written, or the window exposes a stop button or progress indicator. The elapsed time updates every second |
| **Awaiting review** | A review dialog, an approval keyword in the window title, an unacknowledged new Dock badge, or a status file with `awaiting_review` was detected |
| **Finished** | An unread completion notice after a background task went from running to idle. It becomes Idle once you open the app |
| **Idle** | Checked, waiting for your next instruction |

Apps you add manually that are not in the built-in AI catalog (for example Visual Studio Code or Terminal) stay on the stage, and switching, snapping and sorting all keep working. They get no session, status-file, Dock-badge or Accessibility task detection. The strip and overview show only their icon and name, with no task status, status bar or "Not installed" label, and status counts include AI apps only. Settings still marks an app "Not installed" when its bundle is missing. The catalog matches by bundle id, `.app` file name or display name, and besides the default six it includes clients such as Cursor and WorkBuddy.

External scripts or agent hooks can also write `~/Library/Application Support/AIStage/status/<BundleID>.json` (valid for 2 minutes):

```json
{
  "state": "awaiting_review",
  "detail": "Please approve the terminal command",
  "updatedAt": "2026-11-26T12:00:00Z"
}
```

---

## Privacy

Status sensing does not read, upload or store the text of your conversations. It uses process information, window metadata, Dock badges and, for some clients, read-only local session or log files, only to tell whether a task is active. Notifications are generated on your Mac.

The optional orchestrator is separate. It listens on `127.0.0.1` only. GUI sending stays off until you name a workspace; for those jobs AI Stage pastes into that workspace and can read the on-screen reply. See [orchestrator/README.md](orchestrator/README.md).

---

## Architecture

- `Sources/AIStageCore`: a pure domain layer with no AppKit dependency (data model, config migration, single-window and split geometry, state machine and notification rules, process-tree aggregation, read-only session parsers for several clients, polling budget and debounce gates).
- `Sources/AIStageApp`: the native UI and system bridge:
  - `StageController.swift`: state orchestration, workspace sync, split scheduling and prompt delivery
  - `WindowBridge.swift`: `AXObserver` window lifecycle tracking and snapping
  - `ProcessProbe.swift` / `SessionProbe.swift`: thread-safe process-tree sampling and session probes
  - `AppDiscoveryService.swift` / `IconRepository.swift` / `NotificationService.swift`: app discovery, Retina icon cache and system notifications
  - `Theme.swift` / `Components.swift` / `StripView.swift` / `OverviewView.swift` / `SettingsView.swift` / `Windows.swift`: the frosted-glass UI
- `packaging/`: `Info.plist` and the high-resolution `AppIcon.icns`
- `assets/`: the icon preview `app-icon.png`
- `Tests/AIStageCoreTests`: unit tests for geometry, state transitions, badge de-duplication, notification triggers, session parsing and config migration
- `orchestrator/`: a separate Python service. It picks a desktop client with DeepSeek or with rules, and AI Stage drives that app through Accessibility.

---

## Multi-agent dispatch

The Tasks item sends one prompt into Antigravity, Codex, DeepSeek or MiniMax by opening a new chat, pasting, and reading the reply back. A git repository is not required. Claude is left out unless you enable it.

The app starts `orch serve` itself when the Tasks panel opens and nothing is already listening on `127.0.0.1:8765`. Create the virtualenv once:

```bash
./setup-orchestrator.sh
# or: SETUP_ORCH=1 ./build-app.sh
```

That script needs Homebrew's Python 3.12. Setup, CLI login and how routing works are in [orchestrator/README.md](orchestrator/README.md).

---

## License

Released under the [MIT License](LICENSE).

Copyright (c) 2026 LIEAST
