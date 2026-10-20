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
- **Hover and swipes through global monitors.** `topEdgeGlobalMouseMonitor` and `NotchSwipeMonitor.globalMouseMonitor` mean the app sees every mouse and scroll event on the system. Hover expansion waits on a debounce task (`NotchView.hoverDebounce`, `hoverDuration` setting).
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

**Inferred:** the silhouette morphs on a bouncy spring (bounce about 0.3–0.4) while content rides critically damped springs with blur and fade, staggered by 50–100 ms. That is the iPhone Dynamic Island recipe.

**Gap:** on-screen hover, expand and collapse timing were not captured, because the Mac locked before Alcove's turn.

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

**Gap:** not measured yet. Droppy was the running notch app when the session started, and the Mac locked before the apps were swapped. The plan and harness are in comparison.md.
