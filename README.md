<p align="center"><img src="docs/icon.png" width="128" alt="Glass Widgets icon"></p>

<h1 align="center">Glass Widgets</h1>

<p align="center">Desktop widgets for macOS with a liquid glass look, live data and almost no CPU.</p>

<p align="center"><img src="docs/screenshot.png" alt="Quote, clock, network and battery widgets on the desktop"></p>

Glass Widgets puts small cards on your desktop that look and behave like the system's own widgets.
They snap to the same grid, come in the same sizes (small, medium, large, extra large), sit behind
your windows and hide with Stage Manager. One settings app turns each one on or off and changes how
it looks.

## Widgets

| | |
|---|---|
| **Quotes** | A motivational quote from your own list, typed in with a soft animation |
| **Clock** | Hand-lettered time, date and your next calendar event |
| **Sky** | Weather, sunrise and sunset, and the moon phase |
| **Network** | Live upload and download speed as a moving line (never reads your IP address) |
| **System** | CPU, GPU, memory and storage |
| **Focus** | A Pomodoro timer |
| **To-dos** | Your Reminders |
| **Habits** | Daily habits with a week view and streaks |
| **Countdown** | Days left until a date that matters |
| **Quick Notes** | A small notepad |
| **Battery** | Your Mac's battery, plus Bluetooth headphones, mice and keyboards |
| **Clipboard** | Recent things you copied (kept in memory only, never saved to disk) |
| **Launcher** | Your favourite apps and folders |
| **Now Playing** | Music or Spotify, with artwork and controls |
| **World Clocks** | Time in other cities |
| **Photo Frame** | A slideshow from a folder or your Photos library |
| **Year Progress** | How much of the day, month and year has gone |
| **Breathing** | A calm breathing guide |
| **Developer** | Git status of your projects, your GitHub contribution graph and open pull requests |
| **Calendar** | A month view with dots on days that have events |
| **Agenda** | What's left today and what's on tomorrow |
| **Time Tracker** | Start and stop timers per project, with today's totals |
| **Stocks & Crypto** | A watchlist with live prices and sparklines |
| **News** | Headlines from the RSS feeds you choose |
| **Currency** | Live exchange rates into the currencies you pick |
| **Air Quality & UV** | The air quality index, particles and UV for your city |
| **Activity** | Disk reads and writes, and the apps using the most CPU, memory or disk |
| **Wi-Fi** | Signal, link speed and ping (never reads your IP address) |
| **Uptime & Screen Time** | How long your Mac has been on, and how long you've used it today |
| **Quick Toggles** | Dark Mode, Keep Awake, Do Not Disturb, Mute, desktop icons, Screen Off |
| **Water & Mood** | Glasses of water and your mood, with a week view |
| **Word & On This Day** | A word a day, or what happened on this date in history |
| **Ambient Sounds** | Rain, ocean, fire and soft noise, generated on your Mac |
| **Desk Scene** | A little landscape that follows the time and your weather, with a cat |

<p align="center"><img src="docs/developer.png" width="344" alt="Developer widget with sample data"></p>

## Install

Download the latest `GlassWidgets-<version>.zip` from Releases and unzip it. Move **Glass Widgets**
to your Applications folder *before* opening it: the widgets start at login from wherever the app
was first opened, so a copy opened from Downloads keeps being used even after you move it. Then open
it and turn on the widgets you want.

If the release isn't notarized, macOS blocks it the first time ("Apple could not verify…"):

1. Click **Done** on that message.
2. Open **System Settings › Privacy & Security** and scroll down to Security.
3. Next to "Glass Widgets was blocked", click **Open Anyway** and confirm with your password or Touch ID.

You only need to do this once.

**Requires macOS 26 (Tahoe) or later on an Apple Silicon Mac.** Intel Macs aren't supported by the
release download; build from source on an Intel Mac to get a version for it.

## Build from source

You need the Xcode command line tools (`xcode-select --install`). There's no Xcode project; one
script compiles everything with `swiftc`.

```bash
git clone https://github.com/<you>/glass-widgets.git
cd glass-widgets
./build.sh --install     # builds, copies to /Applications and opens it
```

`./build.sh` alone builds into `build/`. `./build.sh --release` also zips the app into `dist/`.

To share a build that opens without warnings, sign it with a Developer ID and notarize it:

```bash
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" NOTARY_PROFILE=notary ./build.sh --release
```

## How it works

- **Glass Widgets.app** is the settings window. Everything else lives inside it, in
  `Contents/Helpers`.
- **Each widget is a login item.** Turning one on registers it with macOS (`SMAppService`); it then
  starts at login and restarts if it crashes. You'll see them under System Settings › General ›
  Login Items.
- **The five large widgets** (Quotes, Clock, Sky, Network, System) each run as their own small app.
  **The other fourteen** share one process, the Widget Engine, which also owns the menu bar icon.
- **Settings** go through `DistributedNotificationCenter`, so changes apply live without restarts.
- **Low CPU:** animations run on Core Animation (the GPU), clocks redraw once a minute, and widgets
  pause when they're covered. At idle most widgets use 0% CPU.

```
Sources/
  Hub/       the settings app
  Engine/    the fourteen-widget engine and menu bar icon
  Quote/ Clock/ Sky/ Net/ Sys/   one folder per standalone widget
  Shared/    glass card, grid snapping, drag and resize, theme, settings link
Resources/   Info.plists, the icon, the default quote list
scripts/     icon generator
```

## Privacy

Everything stays on your Mac. Nothing is collected or sent anywhere, with these exceptions, each of
which you choose to turn on:

- **Sky** asks for your location and fetches weather from Open-Meteo.
- **Developer** talks to `api.github.com` with a personal access token you paste in. The token is
  kept in your Keychain and sent nowhere else.
- **Network** measures speed from your Mac's own interface counters. It never looks up or shows your
  IP address.

Permissions (Calendars, Reminders, Photos, Location, controlling Music) are asked for only by the
widget that needs them, the first time you turn it on.

## Your data

- Your quote list: `~/Library/Application Support/QuoteWidget/quotes.txt`. Edit it in any text
  editor, one quote per line: `Quote text — Author`.
- Settings: `~/Library/Preferences/local.*.plist`.

## Troubleshooting

If a widget won't start, check System Settings › General › Login Items and make sure Glass Widgets
is allowed. From Terminal you can see each widget's login item, or switch one on or off:

```bash
"/Applications/Glass Widgets.app/Contents/MacOS/GlassWidgets" --login-items
"/Applications/Glass Widgets.app/Contents/MacOS/GlassWidgets" --login-item local.syswidget on
```

## Uninstall

Turn every widget off in the app, quit it, and drag it to the Trash. Remove the folders above if you
want your settings gone too.

## License

[MIT](LICENSE)
