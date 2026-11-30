# Scripts Dashboard

[![Release](https://img.shields.io/github/v/release/ni-k1ta/skripts-dashboard)](https://github.com/ni-k1ta/skripts-dashboard/releases/latest)
![Windows 10/11](https://img.shields.io/badge/Windows-10%20%7C%2011-0078D4?logo=windows&logoColor=white)
![PowerShell 5.1](https://img.shields.io/badge/PowerShell-5.1-5391FE?logo=powershell&logoColor=white)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

A launcher panel for PowerShell scripts (and any other files) on Windows: search, groups, per-script launch configuration and a tray menu — a replacement for a desktop full of shortcuts.

Written in plain PowerShell + WPF. No dependencies, no build step: runs on the Windows PowerShell 5.1 that ships with Windows 10/11.

## Features

- Add scripts via file picker or drag-and-drop (files, folders, `.lnk` shortcuts); import existing shortcuts including their arguments and "Run as administrator" flag.
- Full control over the launch command: interpreter (`powershell.exe`, `pwsh.exe`, `cmd.exe`, any executable or the default file handler), arguments, working directory, window style, elevation.
- Live preview of the exact command line that will be executed.
- Last run time and exit status on each card; notification when a hidden script finishes.
- Tray icon with a menu of all scripts grouped by category — run scripts without opening the window.
- Keyboard-driven: type to search, arrows to select, `Enter` to run.
- Always-on-top mode, remembered window size and position.
- Portable mode.

## Installation

1. Download the archive from the [latest release](https://github.com/ni-k1ta/skripts-dashboard/releases/latest) and extract it to a permanent location (e.g. `C:\Tools\ScriptsDashboard`).
2. Run `Install.cmd` — it unblocks the downloaded files and creates Desktop and Start menu shortcuts.

| Option | Effect |
| --- | --- |
| `Install.cmd -AutoStart` | Also start minimized to tray at logon |
| `Install.cmd -NoDesktop` | Start menu shortcut only |
| `Install.cmd -Uninstall` | Remove shortcuts (settings are kept) |

To run without installing, open `Start-Dashboard.vbs`, or from a console:

```powershell
powershell -ExecutionPolicy Bypass -STA -File .\ScriptsDashboard.ps1
```

## Usage

### Keyboard shortcuts

| Key | Action |
| --- | --- |
| Type / `Ctrl+F` | Search |
| `Enter` | Run selected script |
| `Ctrl+N` | Add script |
| `F2` | Edit launch settings |
| `Del` | Remove from list |
| `Alt+↑` / `Alt+↓` | Move up / down |
| `Esc` | Clear search / hide to tray |

Closing the window hides it to the tray; use *Exit* in the tray menu or settings to quit.

### Launch configuration

Arguments support the following placeholders:

| Placeholder | Value |
| --- | --- |
| `{script}` | Full path to the file |
| `{dir}` | Directory of the file |
| `{name}` | File name without extension |
| `{file}` | File name with extension |

The script path may contain environment variables (`%USERPROFILE%`, etc.). The default working directory is `{dir}`.

Default template for new `.ps1` files (configurable in settings):

```
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "{script}"
```

## Configuration

Settings are stored in `%APPDATA%\ScriptsDashboard\config.json` (with a `config.json.bak` backup and a `dashboard.log` error log).

**Portable mode:** if a `config.json` file (may be empty) exists next to `ScriptsDashboard.ps1`, settings are stored there instead.

## Troubleshooting

- **Nothing happens on start** — the panel may already be running in the tray. To see startup errors, run it from a console with the command above.
- **"Running scripts is disabled on this system"** — launch via `Install.cmd` / `Start-Dashboard.vbs`, or run `Get-ChildItem -Recurse | Unblock-File` in the program folder.
- **Elevated script can't find its files** — Windows ignores the working directory for elevated processes. `pwsh.exe` gets `-WorkingDirectory` automatically; for Windows PowerShell 5.1 use `$PSScriptRoot` in the script or start it with `Set-Location $PSScriptRoot`.

## Project structure

```
ScriptsDashboard.ps1            application entry point (window, tray, events)
Start-Dashboard.vbs             console-less launcher used by shortcuts and autostart
Install.cmd / Install.ps1       shortcut installer
src/ScriptsDashboard.Core.psm1  non-GUI logic: model, config, command line, .lnk import
src/*.xaml                      WPF windows and dark theme
tests/Run-Tests.ps1             test suite
tools/New-AppIcon.ps1           icon generator
```

## Development

```powershell
# full test suite, including a GUI smoke test
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Run-Tests.ps1
# skip GUI tests
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Run-Tests.ps1 -SkipGui
```

Tests do not touch the user's real configuration.

> **Note:** all `.ps1` / `.psm1` files must be saved as **UTF-8 with BOM** — Windows PowerShell 5.1 reads BOM-less files in the ANSI code page, which breaks non-ASCII UI strings.

## License

[MIT](LICENSE)
