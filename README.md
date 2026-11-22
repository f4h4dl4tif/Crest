# Crest

A notch app for macOS: a black panel drops out of the MacBook notch (or a virtual
notch on displays without one) with 29 tools one hover away.

## Build

Requires macOS 14+ and the Xcode Command Line Tools.

```bash
./Scripts/make-signing.sh   # once: local signing identity so permissions survive rebuilds
./build.sh                  # builds build/Crest.app
open build/Crest.app
```

`UNIVERSAL=1 ./build.sh` builds for Apple silicon and Intel.

`./package.sh` makes a universal installer `dist/Crest-<version>.pkg` (installs to
/Applications and opens Crest) and a drag-to-Applications `dist/Crest-<version>.dmg`.

Developer aid: render every panel to PNG without showing windows (launch through `open` so
macOS attributes privacy checks to Crest itself):

```bash
open -n -W build/Crest.app --args --snapshot /tmp/crest-snaps [toolID…]
```

## Using it

- Hover the notch (or click, see Settings → Behaviour) to open; press ⌃⌥Space from anywhere.
- Esc closes, the pin keeps the panel open.
- Settings (gear in the panel): drag tools into any order, hide the rest, pick hover/click,
  record your own shortcut, panel size per display, which displays get a notch.
- Drop files on the closed notch to put them on the Shelf.
- Timers, screen recordings, music and new sales show live on the closed notch.
- Volume/brightness keys show a slim HUD in the notch (Alerts → "Replace system HUD" swallows the
  macOS pop-up; needs Accessibility).
- Drag any window onto the notch to snap it (halves, thirds, centre, fill; needs Accessibility).
- Green/orange dots on the notch show the camera/microphone is in use.
- Stats → Network: ping, speed test (`networkQuality`), VPN status. Units → Calc: "12% of 340",
  "3h 20m in minutes", "5 km in mi", "100 usd in eur". Pomodoro can be linked to a To-Do.

## Tools

| Group | Tools |
| --- | --- |
| Media | Home, Now Playing (Spotify/Music, synced lyrics), Calendar, Reminders, Weather |
| Productivity | Clipboard, Notes, To-Dos, Shelf (AirDrop), Image Converter (PDF), Shortcuts, Emoji, Units |
| System | Timers (timer/stopwatch/Pomodoro, focus sounds, water reminder), Stats, Mirror, Teleprompter, Capture, Controls |
| Ambient | Devices (Mac, AirPods, mouse, keyboard battery; camera/mic use), Alerts (calendar "Join" banners, messages, calls, volume HUD) |
| Workflow | Colour Picker (HEX/RGB/HSL/SwiftUI), Meeting mode |
| Data | Revenue (Stripe, Polar, Dodo, Lemon Squeezy, Gumroad, Paddle, Shopify), Analytics (DataFast, GA4), AI Usage (Claude Code, Codex, OpenRouter), Stocks, Ask Crest (on-device Apple Intelligence), Feedback |

Controls adds features beyond the reference app: Night Light (warm screen tint with
schedule), display and keyboard backlight brightness, Keep Awake, dark mode, volume and
hide-desktop-icons toggles.

## Layout

```
Sources/Crest/
  App/        entry point, menu bar item, background service start-up, snapshot mode
  Core/       Theme (shared UI kit), Services (Store, Keychain, LiveActivityCenter…), ToolID, AppSettings
  Notch/      notch shape, window controller (hover, click-through, hotkey), panel views
  Settings/   in-notch settings
  Tools/      Media, Productivity, System, Data
```

## Privacy

Nothing is sent anywhere except the APIs a tool needs (weather, exchange rates, quotes,
lyrics, and the revenue/analytics providers you connect). API keys live in the Keychain;
everything else is in `~/Library/Application Support/Crest`.
