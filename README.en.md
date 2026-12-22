<p align="center">
  <img src="assets/logo.svg" alt="Peri Logo" width="88" height="88" />
</p>

<h1 align="center">Peri (<code>agy-peri</code>)</h1>

<p align="center">
  A lightweight transparent floating companion &amp; animated desktop pet plugin for Google Antigravity on Windows
</p>

<p align="center">
  <a href="README.md">简体中文</a> · <strong>English</strong>
</p>

<p align="center">
  <sub><strong>Minimal Capsule Mode</strong> (Obsidian Dark &amp; Aurora Light — clean, distraction-free floating pill)</sub><br/>
  <img src="assets/capsule-demo.gif" alt="Peri Capsule Preview" width="840" />
</p>

<p align="center">
  <sub><strong>Animated Character Mode</strong> (Optional — built-in 6-state Peri companion, or drop in your own skin)</sub><br/>
  <img src="assets/peri-demo.gif" alt="Peri Character Preview" width="840" />
</p>

---

## Features

- **Auto Visibility**: Automatically hides while Antigravity is focused in the foreground and surfaces when minimized or in the background (with an Always On Top option in settings).
- **Non-Intrusive &amp; Click-Through**: Native Win32 `WS_EX_NOACTIVATE` and `WM_NCHITTEST` pass-through so transparent areas never steal keyboard focus or block clicks.
- **Two-Phase Timer &amp; Reminders**:
  - **Work Time**: Counts up live while AGY is running and freezes on completion with a subtle chime.
  - **Since Done**: Counts upward from `00:00` after completion, shifting color temperature (`Emerald → Amber → Coral`) with configurable milestone chimes (`3m / 5m / 10m / 15m / 20m`) until you return to AGY.
- **Live Stage Progress &amp; Summary**: Tracks `update_steps`, `update_focus`, active tools, and latest assistant reply snippets via Antigravity's official `hooks.json`.
- **Multi-UI Window Switcher**: Discovers all open local and SSH / WSL Antigravity UI windows and jumps to any window in one click.
- **Capsules &amp; Animated Skins**:
  - Ships with **Obsidian** (dark capsule), **Aurora** (light capsule), and the 6-state animated **Peri** character skin (idle, thinking, working, done, waiting, error).
  - In character mode, hovering the character triggers interactive motion and multi-monitor dragging; hovering the foot pill (`▴`) expands the detail card.
  - Skins, reminders, language, and visibility settings live inside the top-right `⚙` panel.
- **Zero External Dependencies**: Built with Windows' built-in `.NET Framework 4.x` and `WebView2CompositionControl` (~1 MB). No Electron, Node.js, Rust, or Python required.

---

## Installation

### Build &amp; Install from Source (Windows 10 / 11)

```powershell
git clone https://github.com/veruslana/agy-peri.git
cd agy-peri
.\install.bat
```

`install.bat` compiles with Windows' built-in `csc.exe`, fetches the official WebView2 SDK assemblies, installs the plugin into `%USERPROFILE%\.gemini\config\plugins\agy-peri`, and launches it.

### From Releases

Download `agy-peri-win-x64.zip` from [Releases](https://github.com/veruslana/agy-peri/releases), extract it, and run `install.bat`.

### Uninstall

Run `uninstall.bat` or:

```powershell
powershell -ExecutionPolicy Bypass -File .\uninstall-plugin.ps1
```
Pass `-PurgeConfig` to also remove `%LOCALAPPDATA%\AgyPeri`.

---

## Controls

- **Single-click capsule / character**: Restore and focus the Antigravity window.
- **Drag**: Smooth VSync-locked dragging across single or multi-monitor setups with auto-saved position and inward corner anchoring.
- **Hover to expand**: Hover the capsule (or the foot pill `▴` in character mode) to open the detail card.
- **System tray right-click**: Toggle visibility, jump to specific AGY windows, switch skins/languages, or preview states.

---

## Custom Skins (`skins/`)

Create a folder inside `skins/` (e.g. `skins/my-character/`) with your media assets and a `skin.json`:

```json
{
  "id": "my-character",
  "name": "My Character",
  "names": {
    "zh-CN": "自定义角色",
    "en": "My Character"
  },
  "author": "YourName",
  "version": "1.0.0",
  "type": "character",
  "theme": "dark",
  "states": {
    "idle": "idle.gif",
    "thinking": "thinking.gif",
    "working": "working.gif",
    "done": "done.gif",
    "waiting": "waiting.gif",
    "error": "error.gif"
  }
}
```

Supports `.png`, `.gif`, `.webp`, `.svg`, transparent `.webm`, and 32-bit RGBA horizontal sprite strips:

```json
"working": {
  "sheet": "working_strip.png",
  "frames": 4,
  "fps": 6,
  "pattern": [0, 1, 3, 1, 0, 1, 2, 3]
}
```

---

## Translations (`locales/`)

Ships with `zh-CN` and `en` (auto-detected from OS language). Copy `locales/en.json` to `locales/<lang>.json` and translate `strings` — Peri discovers it automatically with fallback to English.

---

## Remote SSH Forwarding (Optional)

Whether a remote session runs in its own SSH window or inside the main Antigravity window, you can forward live remote progress, steps, and completion alerts back to your local Peri over SSH `RemoteForward`:

1. Add a loopback forward in your local `~/.ssh/config`:
   ```sshconfig
   Host my-server
     RemoteForward 47891 127.0.0.1:47891
   ```
2. Copy `remote/` to the server and run (automatically checks connectivity; pass an optional second argument for a custom port):
   ```sh
   sh install-remote.sh my-server
   ```
3. Verify the tunnel or uninstall at any time:
   ```sh
   curl -s http://127.0.0.1:47891/health
   sh uninstall-remote.sh
   ```

---

## Requirements

- Windows 10 / 11 (x64) with built-in `.NET Framework 4.7.2+` and [Microsoft Edge WebView2 Runtime](https://developer.microsoft.com/en-us/microsoft-edge/webview2/).
- Uses Antigravity's official `hooks.json` lifecycle contract and a local Windows Named Pipe (`\\.\pipe\AgyPeriEvents`).

## License

[MIT](LICENSE)
