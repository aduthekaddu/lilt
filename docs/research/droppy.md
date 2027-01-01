# Droppy 16.1.2-beta.1

Droppy (`iordv.Droppy`) is a paid ($9.99, 3-day trial) "supercharged Dynamic Island". Around the notch it builds a file tray, clipboard history, live activities, HUDs, a lock screen player and 42 optional extensions ("droplets"). **Reported** (getdroppy.app, docs, compare page).

## Bundle and process model

| Fact | Evidence |
| --- | --- |
| 182 MB, arm64-only build, Developer ID, hardened runtime, not sandboxed, macOS 14+ | V-static (REA `inspect-signature`, Info.plist) |
| Entitlements include `allow-jit` and `disable-library-validation` (droplets are third-party dylibs loaded into the app's process), plus camera, microphone, contacts, calendars, reminders, Downloads, Apple Events, network | V-static (REA `inspect-signature`) |
| `DroppyMediaHelper.app`, a background-only helper whose bundle ID is `com.apple.controlcenter.DroppyMediaHelper`. It is a CLI (`stream`, `get`, `send`, `seek`, `apple-clock-stream`) that streams Now Playing JSON, including the Up Next queue (`MRNowPlayingController`, `MRPlaybackQueueRequest`) | V-static (Info.plist, strings) |
| The same helper reads Clock app timers by tailing the unified log (`process == "mobiletimerd" AND subsystem == "com.apple.mobiletimer.logging"`) | V-static (strings) |
| `droppy-mcp`: a stdio MCP relay to a Unix socket in `~/Library/Application Support/Droppy/MCP`; it checks that the socket owner is a validly signed Droppy | V-static (strings) |
| Packages: FluidAudio (on-device speech), CryptoSwift, its own sync kit, and **SkyLightWindow** (open-source lock-screen windows) | V-static (`swiftmeta` modules) |
| Private API use: SkyLight spaces (`SLSSpaceCreate`, `SLSSpaceSetAbsoluteLevel`, `SLSSpaceAddWindowsAndRemoveFromSpaces`), `SLSSetWindowAlpha`, CoreDisplay and DisplayServices brightness, `KeyboardBrightnessClient`, MediaRemote commands, and Bluetooth power, all resolved with `dlsym` | V-static (strings) |
| Audio visualizer from real audio: Core Audio process taps (`CATapDescription`, `AudioHardwareCreateProcessTap`) and a vDSP FFT | V-static (imports) |

## Architecture

- **Monolith.** "491,286 lines in one Swift module." Layer rules (Core, Services, UI, App, Extensions) are enforced only by review. `NotchShelfView.swift` is 24,540 lines. There is no test target. They build Debug at `-O` because `-Onone` "made SwiftUI animations visibly choppier", a sign that animation smoothness depends on main-thread speed. **Reported** (`Contents/Resources/README.md` shipped in the bundle). 7,154 Swift types of its own. **V-static.**
- **One big window per display.** `NotchWindowController.notchWindows: [displayID: NotchWindow]`, where `NotchWindow` is an `NSPanel`. **V-static.** On screen it is a single 988 × 422 pt window at layer 100, centred on the notch, present even when collapsed. **V-dynamic** (`lilt-probe windows`).
- **Shell rendering.**
  - `NotchShape(topCornerRadius, bottomRadius, insetAmount)` and `DynamicIslandShape(cornerRadius, insetAmount)`.
  - A CALayer variable-blur halo (`NotchShellVariableBlurHaloView`), a separate shadow layer, and a rubber-band host (`NotchSurfaceStretchHost`) that stretches the shell at volume limits and on media swipes.
  - `NotchShellPresentationMirror` samples the shell's presented width, height and radii over time per display.
  - **V-static.**
- **Phases.** `NotchShelfView.NotchAnimationPhase = hidden | expanded | systemHUD | dragging | hovering | idle`. The shell and its content share a clock: `SharedClockAnimation` is a SwiftUI `CustomAnimation` that wraps a base animation on a `ShelfOpenAnimationClock`. **V-static.**
- **Extension SDK (DroppyKit, 172 public types).** **Reported** (DroppyKit docs), consistent with **V-static** types.
  - Droplets can provide shelf widgets, live activities, expanded surfaces, settings panes, HUDs, lock screen rows, menu bar tiles, URL handlers and MCP tools.
  - A live activity publishes `LiveActivityState(priority, isInteractive, accessibilityTitle)` through Combine. The host gives one "compact seat" to the highest priority. The wings are 70 pt each at rest and 120 pt when interactive.
  - An activity's own expanded view "is not mounted": hovering any activity opens the general shelf instead.
  - The docs warn that changing `priority` or `isInteractive` "resizes the shell and drops hover".

## Motion

Recovered constants. **V-static** (`tools/anim-constants.py` over 14.1 M disassembly lines).

| API | Most common parameters |
| --- | --- |
| `spring(response:dampingFraction:)` | (0.34, 0.9) ×10, (0.32, 0.82) ×10, (0.7, 0.86) ×6, (0.34, 0.86) ×6, (0.36, 0.9), (0.6, 0.76), (0.5, 0.78), (0.5, 1.0) |
| `interactiveSpring` | (0.1, 0.9, blend 0.05) |
| `Spring(duration:bounce:)` | (0.5, 0.3) |
| `easeOut` / `easeInOut` | hundreds of calls, 0.08–0.3 s, plus 0.9–1.6 s ambient eases |
| `Animation.speed(_:)` | 161 calls with a run-time value: the user's "Animation speed" setting scales the whole vocabulary |

Each surface has its own hand-tuned values, mostly lightly underdamped springs (damping 0.76–0.9) mixed with plain eases.

On-screen timing on the unlocked desktop. **V-dynamic**, springs fitted with `tools/analyze-run.py`:

| Moment | What happens | Fitted spring |
| --- | --- | --- |
| Pointer arrives | A hover peek ~60–70 ms after arrival: from 186 to 292 pt with no media, or from 266 to 292 pt with media, 9–23 % overshoot | (0.46–0.54 s, 0.44–0.60) |
| Click | Opens the shelf 56–83 ms after the click to 431 × 114 pt (the glass style fades the bottom edge, so the visible shell is taller); 98 % at ~320 ms, 8–9 % overshoot | (0.69–0.75 s, 0.60) |
| Pointer leaves | Collapses ~60 ms after leaving; 98 % at 430–650 ms | (0.47–0.67 s, 0.88–1.0) |
| Volume key | The HUD starts 66 ms after the key: from 186 to 388 pt, 8 % overshoot, 98 % at 267 ms; collapses ~1.6 s after the last key | open (0.61, 0.62), close (0.47, 0.97) |
| Track change | Peeks from 266 × 31 to 292 × 68 pt **986 ms** after the player changes track, 22 % overshoot, holds ~2.5 s | (0.46, 0.44) |
| Pause / play | The media wing hides 535 ms after pause and returns 571 ms after play | close (0.54, 0.96), open (0.56, 0.66) |
| Rapid in/out hovering | Stays in the hover peek; no flicker | none |

Runs taken while the Mac was locked (first session) showed the lock-screen island instead and are not used above.

## Performance

**V-dynamic**, measured with `proc_pid_rusage` deltas while Droppy was the user's running instance.

| Scenario | CPU | Energy | Idle wakeups | Interrupt wakeups | Footprint |
| --- | --- | --- | --- | --- | --- |
| Idle, no media (3 × 60 s) | 0.22–0.38 % | 0.6–2.2 mW | ~0/s | ~2.3/s | 90 MB |
| Now Playing, silent track (60 s) | 0.36 % | 0.66 mW | 0.9/s | 2.5/s | 109 MB |
| Mouse moving elsewhere (30 s) | **2.7–3.9 %** | **3.1–5.0 mW** | **30–53/s** | **55–101/s** | 102 MB |

- **Mouse elsewhere:** Droppy does 9–13× its idle CPU work for mouse movement that never comes near the notch, consistent with global mouse monitors.
- **While media plays,** the compact island repaints at 60 fps without pause. There were 180 complete frames in 3 s in a 290 × 38 pt capture around the island, with changes confined to the visualizer bars, even for silent audio. That work is billed to WindowServer rather than Droppy's process: with other animated windows closed, WindowServer CPU was higher with playback on than off in 4 of 4 A/B rounds (+1.6 to +3.2 points, mean +2.4).
- The media helper costs nothing measurable at rest (0 % CPU, 4–5 MB).

## Features (summary)

From 13,052 English UI strings (**V-static**) and the vendor docs (**Reported**).

- **Island:**
  - Hover or click to open (per-display "Auto-expand" and delay), auto-collapse delay, and an animation speed setting.
  - Notch or island shape per display, with size, position and Dynamic Glass or Liquid Glass styles.
  - Hide the physical notch, per-display visibility, hide in fullscreen and Mission Control, hold to reveal, hide from screenshots.
- **Live activities:** music, meetings (mute and camera controls), AirPods and other Bluetooth devices, downloads with time left, screen recording, coding agents with plan usage, calendar countdown, and Clock timers.
- **Media:**
  - Players: Apple Music, Spotify, browsers, YouTube Music, Apple TV.
  - Extras: a real-audio visualizer, Up Next queue, lyrics, motion artwork, a floating player in three sizes, lock screen player, per-app volume.
- **HUDs:** volume, brightness, keyboard backlight, battery, AirPods, Focus, Caps Lock, Wi-Fi, VPN, drives.
- **Files:**
  - Notch file tray and floating tray (summoned by jiggling a drag), Quick Actions.
  - Transform: convert, compress, trim, GIF, PDF merge.
  - Droppy Cloud share links, LocalSend, AirDrop.
- **Beyond the notch:** clipboard history, a launcher, window snapping, an action ring, screen capture and OCR, voice transcription, notification replies, an MCP server, iPhone sync, and a droplet store.
