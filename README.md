# Scripts Dashboard

![Windows 10/11](https://img.shields.io/badge/Windows-10%20%7C%2011-0078D4?logo=windows&logoColor=white)
![PowerShell 5.1](https://img.shields.io/badge/PowerShell-5.1-5391FE?logo=powershell&logoColor=white)
[![Release](https://img.shields.io/github/v/release/ni-k1ta/skripts-dashboard)](https://github.com/ni-k1ta/skripts-dashboard/releases/latest)
[![License: freeware](https://img.shields.io/badge/License-freeware-blue.svg)](LICENSE)

One panel for all your PowerShell scripts (and any other files) instead of a desktop full of shortcuts: find a script by typing, run it with `Enter`, keep scripts in groups and set exactly how each one starts. It lives in the tray, so a script is always two clicks away. Nothing to install: it runs on the Windows PowerShell that comes with Windows 10 and 11.

The interface is in Russian.

<p>
  <img src="screenshots/main.png" width="360" alt="Main window">
  <img src="screenshots/settings-menu.png" width="330" alt="Settings menu">
</p>
<img src="screenshots/edit.png" width="500" alt="Launch settings of a script">

[![Download from GitHub](https://img.shields.io/badge/GitHub-download-2AABEE?style=for-the-badge&logo=github&logoColor=white)](https://github.com/ni-k1ta/skripts-dashboard/releases/latest)

## Features

- **Bring your shortcuts along**: drag `.ps1` files, a whole folder or your old desktop shortcuts into the window. Arguments, working folder and "Run as administrator" come with them, and the panel offers to move the old shortcuts to the Recycle Bin.
- **Launch line under control**: `powershell.exe`, `pwsh.exe`, `cmd.exe` or any program; arguments with `{script}`, `{dir}`, `{name}` placeholders; `-NoExit`, `-NoProfile` and `Bypass` checkboxes; working folder; normal, minimized or hidden window; run as administrator. The exact command is shown before you save.
- **Status at a glance**: which script is running, when it last ran and how it ended. Missing files are marked red; a hidden script tells you when it's done.
- **Fast to use**: type to search, arrows and `Enter` to run, groups, your own order.
- **Tray menu** with every script, grouped, to run them without opening the window.
- Always on top if you like, remembers its size and place, starts with Windows if you want.

## Installation

1. Download `ScriptsDashboard-v#.#.#.zip` from the [latest release](https://github.com/ni-k1ta/skripts-dashboard/releases/latest) and extract it to a permanent place, for example `C:\Tools\ScriptsDashboard`.
2. Run `Install.cmd`. It creates the *Scripts Dashboard* shortcut on the Desktop and in the Start menu. `Install.cmd -AutoStart` also starts the panel with Windows (in the tray), `Install.cmd -Uninstall` removes the shortcuts.

Requires Windows 10 or 11. To update, extract the new version over the old one; your list of scripts is kept.

## Using it

| Action | How |
| --- | --- |
| Add scripts | **+** button, or drop files, a folder or shortcuts onto the window |
| Run | ▶ on the card, double click, `Enter`, or right-click the tray icon |
| Change how a script starts | ✎ on the card or `F2` |
| More | **…** or right click: run as administrator, run with extra arguments, duplicate, move, open folder, copy the command, remove |
| Keys | `Ctrl+F` search, `Ctrl+N` add, `Del` remove, `Alt+↑/↓` move, `Esc` clear search / hide to tray |

Closing the window hides it to the tray; *Exit* is in the tray menu and the ⚙ menu.

**Script run as administrator can't find its files?** Windows starts elevated programs in `System32`. With `pwsh.exe` the panel passes the folder itself; with Windows PowerShell use `$PSScriptRoot` in the script (or put `Set-Location $PSScriptRoot` at its top).

## Privacy

Scripts Dashboard has no servers and sends nothing anywhere. It only starts the programs you add. Your list and settings are kept in `%APPDATA%\ScriptsDashboard` (`config.json`, a backup and an error log); delete that folder to remove them.

## Support

Scripts Dashboard is free. If it came in handy, you can support the author: [ni-k1ta.github.io/support](https://ni-k1ta.github.io/support/).

## License

Scripts Dashboard is free to download and use: [ni-k1ta Freeware License](LICENSE). Publishing the app anywhere else, or changed versions of it, needs written permission from the author.

Third-party components are listed in [licenses](licenses/README.md).
