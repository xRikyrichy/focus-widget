# Focus Widget

A liquid-glass desktop widget for Windows: focus timer, tasks, sticky notes, weather, crypto prices and media controls in one small, good-looking panel.

![Focus Widget](screenshot.png)

## Features

- **Focus timer (Pomodoro)** - focus / break / long break, presets (25/5, 50/10, 15/3, 90/20) or your own durations. Scroll on the timer to change one session. Liquid-metal ring with a draining "liquid" level.
- **Tasks** - add, check off, pick the current task; the widget counts focus sessions per task.
- **Notes** - a quick notepad inside the widget plus **sticky notes** on the desktop (colors, resize, always-on-top).
- **Weather** - current conditions, hourly and 5-day forecast with vector icons. City is detected automatically or set by hand. Celsius or Fahrenheit.
- **Crypto ticker** - up to 4 coins (BTC, ETH, SOL by default) with 24h change.
- **Now playing** - shows what is playing in Windows (Spotify, YouTube in the browser and more): cover art, play/pause, next/previous and system volume.
- **Mini mode** - collapses into a small pill with the timer and temperature.
- Stats for today, tray icon, notifications, launch with Windows, remembers everything between runs.

## Requirements

- Windows 10 (1809 or newer) or Windows 11
- Windows PowerShell 5.1 (built into Windows, nothing to install)

## Install

**Option 1 - one command.** Open PowerShell and paste:

```powershell
iwr https://raw.githubusercontent.com/xRikyrichy/focus-widget/main/FocusWidget.ps1 -UseBasicParsing -OutFile "$env:TEMP\FocusWidget.ps1"; powershell -NoProfile -ExecutionPolicy Bypass -File "$env:TEMP\FocusWidget.ps1"
```

**Option 2 - download.** Download [`FocusWidget.ps1`](FocusWidget.ps1), right-click it and choose **Run with PowerShell** (on Windows 11: *Show more options* -> *Run with PowerShell*).

The script copies itself to `%LOCALAPPDATA%\FocusWidget`, adds **Focus Widget** to the Start menu and opens the widget. Run it again any time to update or restart.

## Controls

| Action | How |
| --- | --- |
| Move the widget | Drag any empty area |
| Start / pause | Play button or **Space** |
| Change session length | Scroll on the timer (**Shift** = 5 min) |
| Make a task current | Click the task |
| Mini mode | Pill button in the header; double-click the pill to expand |
| Show / hide, new sticky note, quit | Tray icon |
| Durations, weather city, coins, autostart | Gear button |

## Privacy and network

The widget has no account, no tracking and no analytics. It only talks to these public services:

- [Open-Meteo](https://open-meteo.com) - weather forecast and city search
- [ipapi.co](https://ipapi.co) / [ipwho.is](https://ipwho.is) - approximate city from your IP (only when the city is not set by hand)
- [Binance](https://www.binance.com) / [CoinGecko](https://www.coingecko.com) - crypto prices

Your tasks and notes are stored locally in `%LOCALAPPDATA%\FocusWidget\data.json`.

## Uninstall

Quit the widget from the tray icon, then run in PowerShell:

```powershell
Remove-Item "$env:LOCALAPPDATA\FocusWidget" -Recurse -Force
Remove-Item "$([Environment]::GetFolderPath('Programs'))\Focus Widget.lnk" -ErrorAction SilentlyContinue
Remove-Item "$([Environment]::GetFolderPath('Startup'))\Focus Widget.lnk" -ErrorAction SilentlyContinue
```

## Troubleshooting

Errors are written to `%LOCALAPPDATA%\FocusWidget\error.log`. Please attach it when you open an issue.

## License

[MIT](LICENSE)
