# Alcove 1.7.7

Alcove (`com.henrikruscon.Alcove`, build 199) is a paid ($13.99, 72-hour trial) Dynamic Island for the notch. It focuses on media, system HUDs, live activities and Lock Screen widgets, and it is tuned for motion polish. **Reported** (tryalcove.com, changelog, FAQ).

## Bundle and process model

| Fact | Evidence |
| --- | --- |
| 23 MB universal (x86_64 + arm64), Developer ID, hardened runtime, not sandboxed, macOS 15+, `LSUIElement`, built with the macOS 27 SDK | V-static (REA `inspect-plist`, `inspect-signature`) |
| Entitlements: WeatherKit, Apple Events (Spotify, Music, Safari, Chrome, Dia), network client, calendars, location | V-static (REA `inspect-signature`) |
| Links two private frameworks directly: `MediaRemote` and `DisplayServices` | V-static (`otool -L`) |
| One XPC service, `AlcoveHelper.xpc`, whose bundle ID is `com.apple.controlcenter.AlcoveHelper`. It links MediaRemote and serves `getNowPlayingInfo`, `getIsPlaying`, `getNowPlayingBundle`, `MRMediaRemoteCommand`, plus an updater (`installUpdateWithZipPath`) | V-static (Info.plist, strings, `swiftmeta`) |
| Why the helper has an Apple-looking ID: on macOS 27.0.1, `MRMediaRemoteGetNowPlayingInfo` returns 0 keys to a probe with bundle ID `dev.lilt.mrprobe` and 13 keys to the identical probe with `com.apple.lilt.mrprobe`, ad-hoc signed | V-dynamic (`/tmp` probe, see comparison.md) |
| Embedded packages: Defaults, Vortex (particles), DominantColors, SimplyCoreAudio, KeychainAccess, LogStream, Shimmer, Atomics | V-static (`swiftmeta` module names, bundled resource bundles) |

## Architecture

341 Swift types of its own. **V-static** (`tools/swiftmeta.py`).

- **One controller per display.** `NotchCoordinator.controllersByDisplayUUID` maps each display to a `NotchController`.
- **A large implicit state machine.** `NotchController` has 115 stored properties. Phase is spread over about 20 booleans (`isExpanded`, `isExpanding`, `isCollapsing`, `isWidening`, `isQuickPeeking`, `isElevated`, `isPressed`, `isAdjusting`, `hasProgressiveBlur`, ...), coordinated by about 20 debounce `Task`s with generation counters (`quickPeekGeneration`, `expandedTransitionGeneration`, `notificationCloseGeneration`). It uses the Observation framework.
- **Closed activity vocabulary.** Activities are hard-coded enums:
  - `Notification` (transient): charging, low battery, low power mode, AirPods connected, AirPods low, Focus, volume, brightness, time to leave.
  - `LiveActivity` (persistent): locked, adjusting, calendar, playing.
  - `QuickPeek`: adjusting, calendar, playing.
  - `ExpandedActivity`: now playing, calendar, duo (both side by side).

  A new activity kind means editing the controller. There is no extension surface.
- **Two windows per display.** A `NotchPanel` (`NSPanel`) plus a separate backdrop window for blur and backdrop luminance (`backdropWindowController`).
- **Hover and swipes.** The controller holds global mouse monitors (`topEdgeGlobalMouseMonitor`, `NotchSwipeMonitor.globalMouseMonitor`), but they are not active at rest. Moving the mouse elsewhere for 30 s costs nothing measurable: 0.038 % CPU and 0.04 mW (**V-dynamic**). Hover waits on a debounce task (`NotchView.hoverDebounce`, `hoverDuration` setting).
- **Managers** (one per domain):
  - `MediaManager` (79 fields): ScriptingBridge for Spotify and Music, plus a polling timer for the seek position while playing.
  - `AudioManager`: a spectrum tap on the playing process for the live waveform.
  - `VolumeManager` (SimplyCoreAudio) and `BrightnessManager` (per display).
  - `MediaKeyManager`: a `CGEventTap` that intercepts volume and brightness keys to replace the system HUD, with a BetterDisplay bridge over distributed notifications for external displays.
  - `BatteryManager` (IOKit).
  - `ConnectivityManager`: Bluetooth and the CoreAudio output device. It detects AirPlay and HomePod routes with regexes over the unified log.
  - `FocusManager`: reads the Focus mode by streaming the unified log and parsing it with regexes.
  - `CalendarManager`: EventKit, seven `NSTimer`s (midnight, hourly chime, next event, countdown, duration, time to leave, section refresh), and MapKit for travel time.
  - `WeatherManager` (WeatherKit), `LockManager`, `GameManager` (hide while a game is frontmost).
- **Lock Screen.** `LockController` owns a `SpaceManager` (a private CGS space: `CGSSpaceCreate`, `CGSSpaceSetAbsoluteLevel`, `CGSAddWindowsToSpaces`, `CGSShowSpaces`) and a `LockPanel`, so its windows render above the lock screen. **V-static** (imports and types).
- **Visual system.**
  - `NotchShape(style: notch | pill, topCornerRadius, bottomCornerRadius)`.
  - Animated cutout state in `NotchView`: `cutoutScale`, `cutoutWidthProgress`, `cutoutContentWidthProgress`, `cutoutScaleAnchor`.
  - A private variable blur (`VariableBlurEngine`, `ProgressiveBlurView`), a custom glass layer (`ClearGlassLayerView` with an SDF layer), and `MaterialLuminanceAggregator`, which adapts contrast to the backdrop.
  - `SnapshotManager` freezes expanded views into cached `CGImage`s during transitions, so heavy views do not re-layout while morphing.

## Motion

Constants recovered from 640 animation call sites. **V-static** (`tools/anim-constants.py`; `None` means the value was computed at run time).

| Use (inferred from shape) | Calls | Parameters |
| --- | --- | --- |
| Bouncy morphs | 154 × `spring(Spring(duration:bounce:))` | duration 0.275–0.6 s, bounce mostly 0.25–0.45; some bounce −0.2 (overdamped) |
| Critically damped moves | 300+ × `spring(response:dampingFraction:)` | response 0.15–0.6 s (0.2 most common), damping always 1.0; a few slow 1.2–4.0 s ambient springs |
| Fades | 29 × `easeOut(duration: 0.1)` | plus a few 0.15–0.6 s eases |
| Staggering | `delay(_:)` | 0.05, 0.075, 0.1, 0.25, 0.3 s |

Content transitions combine opacity, blur radius, vertical offset and scale with per-element delays (`ExpandedActivityTransitionModifier {opacity, blurRadius, verticalOffset, delay, duration}`, `SlideBlurScaleModifier`, `DelayedBlurFadeModifier`). **V-static.** The setting `HUDSpeed` is `smooth | fast | instant`. **V-static.**

On-screen timing on the unlocked desktop. **V-dynamic**, `research/raw/alcove/runs/`, springs fitted with `tools/analyze-run.py`:

| Moment | What happens | Fitted spring |
| --- | --- | --- |
| Pointer arrives at the notch | Acknowledges about 60 ms later: grows 16 × 6 pt (from 182 to 198) in 150 ms; with media playing, from 260 to 280 pt with ~15 % overshoot. Does not open on hover with current settings. | (0.35 s, 0.52) |
| Click | Opens 52–56 ms after the click to 366–372 × 174 pt; 98 % at 267–300 ms, 8–9 % overshoot | (0.62–0.71 s, 0.60) |
| Pointer leaves | Collapses ~150 ms after leaving, no overshoot, 98 % at ~420 ms | (0.33–0.40 s, 1.0–1.14) |
| Track change | Peeks to 280 × 73 pt only **132 ms** after the player changes track; retracts after ~2 s | open (0.42, 0.65), close (0.36, 1.1) |
| Rapid in/out hovering | Stays in the acknowledged state; no flicker | none |
| Volume keys | No HUD: replacement needs the Accessibility grant, which Alcove lacks on this Mac | none |

These match the statically recovered constants: `Spring(duration: 0.6, bounce: 0.4)` opens, `spring(response: 0.4, dampingFraction: 1)` and `Spring(0.35, bounce: -0.2)` close.

## Features and settings

From its 264 English UI strings (**V-static**) and the changelog (**Reported**).

- **Island:** hover to expand (with hover duration), click to expand, quick peek with a peek duration, idle activity, notch width, height and offset tuning, a simulated notch (pill) for notchless displays, Duo mode (two activities side by side), contrast outline, progressive blur, haptics, and natural movement.
- **Gestures:** swipe vertically to open or close, swipe horizontally to skip tracks, swipe down to cycle activities, swipe to dismiss.
- **Now Playing:**
  - Sources are the system player, Spotify, Music and browsers. It can identify and focus the browser tab playing audio.
  - Artwork with a flip on track change, a live waveform from captured audio, and a compact waveform.
  - Like, shuffle, repeat, playback speed, AirPlay and output volume, copy link, podcast and live indicators.
  - Can hide while the source app is frontmost.
- **HUDs:** volume and brightness replace the system HUD (Accessibility). The style is notch or pill, speed is smooth, fast or instant, and there is percentage display and HUD overshoot.
- **Live activities:**
  - Battery: charging, low battery with a threshold, low power mode, with sounds.
  - Connectivity: AirPods and Bluetooth devices with per-model 3D videos and battery levels.
  - Focus modes, with a sleep sound.
  - Calendar: countdown, join a call, time to leave with travel mode, hourly chime.
  - Weather.
  - Notifications, with a duration, and keep awake.
- **Lock Screen widgets:** now playing, focus, weather, battery, connectivity, calendar, and lock and unlock sounds.
- **Display:**
  - Main, built-in, all, or a selected display.
  - Hide in fullscreen, while gaming, in Mission Control, or from screen capture.
  - Show on the screen saver, and iCloud settings sync.

## Performance

**V-dynamic**, `proc_pid_rusage` deltas (`lilt-probe rusage`).

| Scenario | CPU | Energy | Idle wakeups | Interrupt wakeups | Footprint |
| --- | --- | --- | --- | --- | --- |
| Idle, no media (3 × 60 s) | 0.035–0.062 % | 0.023–0.059 mW | 0.25–0.33/s | ~1.1/s | 47 MB |
| Mouse moving elsewhere (30 s) | 0.038 % | 0.040 mW | 0.20/s | 1.1/s | 48 MB |
| Now Playing, silent track (60 s) | 0.34 % | 0.29 mW | 0.37/s | 5.7/s | 53 MB |

- Alcove is very lean at rest: about 20× less energy than Droppy.
- While media plays, its process wakes about five times more often (seek-position polling and the waveform), and the compact waveform repaints at 60 fps: 182 complete frames in 3 s in a 290 × 38 pt capture.
- WindowServer CPU was higher with playback on than off in 4 of 4 A/B rounds (+0.6 to +2.3 points, mean +1.5).
- The XPC helper costs nothing measurable (0 % CPU, 4 MB).
