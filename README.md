# Lilt

*A little motion. A lot of magic.*

Lilt turns the MacBook notch into a Dynamic Island. Music, timers, charging, volume and anything your scripts send appear live beside the notch, and the island opens into a full view when you hover or click. It is a native Swift app (AppKit and SwiftUI), it is open source, and at rest it uses no measurable energy: 0.003 mW and about one wakeup a minute.

## What it does

- **One shape, a few springs.** A single silhouette morphs between rest, live activity, peek, HUD and open, using a handful of named springs. You can interrupt any transition mid-flight and it keeps its momentum. What you see in the small island (artwork, bars, a timer's ring and time, an activity's symbol) travels into its place in the large one on the same spring as the shape; everything else fades lightly, so the island is never empty or smeared mid-change. A new track's cover turns over to the next one.
- **Hover or click.** Rest the pointer on the notch to open it, or click. The island acknowledges the pointer at once and ignores brief exits. It closes when you move away, swipe up, or click elsewhere. Escape closes it after you open it with a click, the keyboard shortcut, or an accessibility press. Resting on the notch, or running `lilt open` or `lilt toggle`, leaves typing in the app in front.
- **Now Playing.** Artwork and bars in the wings; a full player with scrubbing, play, pause and skip when open. A new track peeks briefly with its cover.
- **Timers.** Quick timers from the open island (5, 10, 25 minutes), which open the new timer's own page, or `lilt timer 25m Focus`; a countdown ring in the wings and a chime when done. Timers keep counting when Lilt quits, crashes or restarts: they are back at the next launch, and one that ended meanwhile (up to a day ago) says so then.
- **Battery moments.** Plugged in, unplugged, low, critical, full and Low Power Mode each peek once.
- **Volume and brightness HUDs** in the island; optionally in place of the system's (needs Accessibility). Pressing past 100 % or 0 % stretches the bar.
- **Drives.** A USB stick or external disk peeks as it connects, with its free space and an Eject button; the island says when it is safe to remove, or why it could not be ejected.
- **Audio output.** Switching to AirPods, a display or speakers peeks with the device's name. The player has an output picker.
- **Upcoming events** (opt-in). Ten minutes before a meeting the island counts down to it in the calendar's colour, with a Join button for Zoom, Google Meet, Teams, Webex and FaceTime links.
- **A shelf for files.** Drag files towards the notch and the island opens as a drop zone before they get there; drop them anywhere in it. Drag them back out to use them: Finder copies a file under its own name. Dropped files stay on the shelf until you remove them or clear it, and Lilt remembers them across launches. The newest four show at once and older ones are a page away. A file you rename or move keeps its place, under its new name. One that cannot be found, because it was deleted, is in the Trash or its drive is gone, stays too, dimmed and marked "Not found", until it is back or you remove it.
- **A tray anywhere.** Shake a file drag and a tray appears at the pointer: drop on Keep (the shelf), AirDrop, Mail or Compress.
- **Live activities from anywhere.** Any script can show progress, a countdown or a status with the bundled `lilt` command. Lilt never loads their code, and it checks and rate-limits every request.
- **Settings that take effect immediately.** Which activities report (track peeks, battery, HUDs, drives, audio output, events, the timer's chime), hover behaviour and delays, haptics, the shake tray and its sensitivity, opening the shelf as a drag approaches, fullscreen behaviour, motion character (Gentle, Balanced, Lively) with a live preview and each spring's curve, the visualizer's power mode, launch at login.
- **Appearance.** A black or (on macOS 26 and later) Liquid Glass open island, an accent that follows the artwork or a colour you pick, three open sizes, and a keyboard shortcut of your choice to open and close the island (no permission needed).

## Install

Needs macOS 14 or later on Apple silicon. The app is arm64 only. Lilt is designed for MacBooks with a notch. It was tested on macOS 27 on a MacBook Air with a notch.

v1 ships as `Lilt-1.0.0.zip` on the repository's [GitHub Releases](https://github.com/aduthekaddu/lilt/releases) page. Open the zip to get `Lilt.app`, then move it to `/Applications`.

Lilt is ad hoc signed and not notarized. Gatekeeper may warn or block the first launch. Only if you trust the source, open System Settings > Privacy & Security, find the message about Lilt, click Open Anyway and confirm.

After launch Lilt lives in the menu bar. Right-click the island for Settings. Settings > Automation shows the line that links the `lilt` command onto your `PATH`.

To uninstall, turn off the Open Lilt at login switch in Settings > General. Quit Lilt from its menu bar item, then delete `Lilt.app`. If Lilt is still listed in System Settings > General > Login Items after `Lilt.app` is gone, remove it there. If you linked the command, remove `/usr/local/bin/lilt`. Settings are in the `dev.lilt.Lilt` defaults domain. `defaults delete dev.lilt.Lilt` removes them.

There is no auto-update. Download the new zip from [Releases](https://github.com/aduthekaddu/lilt/releases).

## Build and run

Needs macOS 14 or later and Swift 6 (the Command Line Tools are enough; Xcode is not required).

```sh
make check   # unit tests and a release build
make app     # build/Lilt.app, signed ad hoc
make run     # build and open it
```

Lilt lives in the menu bar. Right-click the island for settings.

### Try a macOS preview

GitHub Actions previews are not releases. They share the installed app’s bundle ID and settings. Version `0.0.N` identifies workflow run N and the build number is the run attempt.

1. Choose a successful [main branch build](https://github.com/aduthekaddu/lilt/actions/workflows/macos.yml?query=branch%3Amain+event%3Apush). Only use a PR preview if you trust that revision.
2. Extract `Lilt-macOS-arm64-preview-N-attempt.zip`, then extract the enclosed `Lilt.zip` to get `Lilt.app`.
3. Quit any running copy of Lilt. Move the preview to a separate folder in Applications to avoid replacing the release, then open it. The same [Gatekeeper warning](#install) may appear.

CI verifies the extracted app’s signature and checks that its own process finishes launching and stays alive for five seconds. It does not test menu interactions or Gatekeeper on a downloaded copy.

### The `lilt` command

```sh
lilt activity start build --title "Building" --symbol hammer.fill --progress 0.3
lilt activity update build --title "Building" --symbol hammer.fill --progress 0.8 --subtitle "Linking"
lilt activity end build
lilt timer 25m Focus
lilt timer list              # id, time left, state and label; --json for scripts
lilt timer cancel timer.1
lilt open | close | toggle | settings
lilt version
```

When Lilt shows no activity with that id (a typo, one that expired, or one you closed on the island), `lilt activity update` starts it and `lilt activity end` has nothing to do. Both say so on stderr and exit 0.

It ships inside the app at `Lilt.app/Contents/Helpers/lilt`; link it onto your `PATH` to use it from anywhere. An update replaces the whole activity, so repeat every option you want to keep. The command checks every option before sending. Ids and symbols have fixed character sets, and a symbol macOS does not have is replaced with a default and a warning. Progress runs from 0 to 1, and countdowns and expiries run from 1 second to 24 hours.

Lilt answers each request, so the exit status can be trusted:

| Status | Meaning |
| --- | --- |
| 0 | Lilt took the request. The island may still be hidden, for example behind a full-screen app. |
| 1 | Lilt is not running, or it refused the request. The reason is on stderr. |
| 2 | The command is wrong. Nothing was sent. |

If no answer comes within a second, because Lilt is busy or older than the command, the command exits 0: the request was sent, but nothing confirms it. `lilt timer list`, `lilt timer cancel` and `lilt state` need the answer and fail without one. Lilt shows up to 16 activities from scripts and 8 timers at once and refuses further ones until one ends. The command finds Lilt by its executable name, `Lilt`.

`lilt state` prints what the island shows as JSON. It is for developing Lilt and works only with Lilt's diagnostics turned on: run `defaults write dev.lilt.Lilt LiltDebugInterface -bool true`, then quit and reopen Lilt.

## Measured against Alcove and Droppy

All three apps ran on the same Mac (Apple M5, macOS 27.0.1, 60 Hz notch display) with the same tools (`tools/`) and scenarios. Energy is Apple silicon's per-process energy counter; motion is fitted to 60 fps screen captures. Details and raw numbers: [docs/research/](docs/research/comparison.md).

| | Lilt | Alcove 1.7.7 | Droppy 16.1.2 |
| --- | --- | --- | --- |
| Idle energy | 0.003 mW, 0.02 wakeups/s | 0.02–0.06 mW, ~1.4 wakeups/s | 0.6–2.2 mW, ~2.3 wakeups/s |
| Mouse moving elsewhere | 0.005 mW | 0.04 mW | 3.1–5.0 mW |
| Memory footprint | 17 MB (+5 MB media helper) | 47 MB | 90 MB |
| Track change to peek | 148–174 ms | 132 ms | 986 ms |
| Open: spring and settle time | 0.40 s / ζ 0.74, ~0.35 s, 3 % overshoot | 0.62–0.71 s / ζ 0.60, ~0.7 s, 8–9 % | 0.69–0.75 s / ζ 0.60, ~0.75 s, 8–9 % |
| Close | 0.32 s / ζ 1.0, ~0.3 s | 0.33–0.40 s / ζ 1.0–1.14 | 0.47–0.67 s / ζ 0.9–1.0 |
| Click to first motion | 47–67 ms | 52–56 ms | 56–83 ms |
| Dropped frames in fast motion | 5.0 % (measurement floor ~4 %) | 3.2 % | 10.5 % |

Where Lilt is not ahead yet: Alcove reacts to a track change a little faster, and its music visualizer costs WindowServer less (Lilt +2.3 points of WindowServer CPU at 15 fps, Alcove +1.5, Droppy +2.4). Full method and numbers: [docs/performance.md](docs/performance.md).

## How it is built

- `Sources/LiltCore`: the island as data. A pure reducer turns events (pointer, clicks, activities, HUDs, timers) into state and effects; timers are effects with tokens, so a stale timer can never fire into a new state. Layout and springs are pure functions. Everything here is unit-tested, including randomized event storms.
- `Sources/Lilt`: the AppKit and SwiftUI shell. One fixed, non-activating panel per island; the window server's per-pixel hit testing passes clicks through clear pixels, and a tracking area on the island's own pixels replaces global mouse-move monitors. File drags are followed through global monitors on the left button only, so moving the pointer never wakes Lilt.
- `Sources/LiltMediaBridge`: reads Now Playing through MediaRemote. macOS only answers callers whose bundle ID starts with `com.apple.`, so the bridge is a separate helper with such an ID, streaming JSON lines to the app.
- `Sources/lilt-cli`: the `lilt` command.

Design notes: [docs/architecture.md](docs/architecture.md). Research on Alcove and Droppy, with evidence labels: [docs/research/](docs/research/README.md).

## Permissions

Lilt asks for none by default. Two opt-in features ask at the moment you turn them on, never at launch: Upcoming events asks for calendar access, and "Replace the system volume and brightness HUD" asks for Accessibility. No other feature needs Accessibility, Screen Recording, Calendar, Bluetooth or the microphone; drives and audio output come from system notifications that need no permission. Without the replacement, the volume and brightness HUDs observe changes rather than intercepting keys, so the system's own HUD appears as well. With it, Lilt answers those keys itself and only its HUD appears; Lilt asks macOS to prompt for the permission and never changes the setting itself.

## Known issues

- Holding a dragged file at the very top edge of the screen makes macOS open Mission Control within half a second, and it stays open after the drop. The drop zone now opens while a drag is still about 140 pt from it, so files can be dropped there before they reach the edge; only a drag held at the edge itself, or one made with "Open the shelf when a drag comes near the notch" turned off, still opens Mission Control. Preventing it outright needs an event tap and the Accessibility permission.

## Roadmap

- Focus and Bluetooth device activities.
- Lock Screen presence.
- Multiple displays: an island on each.

## License

Lilt is open source under the [Apache License, Version 2.0](LICENSE).
