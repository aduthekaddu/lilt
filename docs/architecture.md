# Lilt architecture

Lilt is a Dynamic Island for the Mac notch: *a little motion, a lot of magic*. This page is the design contract for v1. It is derived from what we measured in [research/](research/comparison.md).

## Goals and budgets

| Goal | Budget we test against |
| --- | --- |
| Motion that feels physical and coherent | Every surface uses the named springs below. Interrupting any transition retargets without a jump. No missed frames during morphs at 60 Hz. |
| Negligible idle cost | Idle: < 0.1 % CPU, < 0.5 mW, < 1 wakeup/s. Mouse moving elsewhere: no measurable increase. Idle footprint < 60 MB. |
| Predictable behaviour | Every state transition is a pure function with unit tests, including rapid hover in/out and events arriving mid-morph. |
| Open to extension | Any local process can show a live activity without loading code into Lilt. |

## Usage (the spec)

For people: hover or click the notch to open it, and swipe or move away to close it. Live activities (music, timers, charging, anything a script publishes) sit in the wings beside the notch. Volume and brightness show as HUDs in the island, closed or (in the header) open.

For scripts, through the bundled CLI:

```sh
lilt activity start build --title "Building Lilt" --symbol hammer --progress 0.3
lilt activity update build --title "Building Lilt" --progress 0.8   # updates replace the activity whole
lilt activity end build
lilt timer 10m "Tea"
lilt state            # current island state as JSON
lilt --pid 4242 close # address one instance; LILT_PID works too
```

For contributors adding a built-in source (a simplified battery source; the real one is fed by the app delegate's `PowerMonitor`):

```swift
@MainActor final class BatterySource: ActivitySource {
    private let monitor = PowerMonitor()

    func start(_ host: ActivityHost) {
        monitor.onChange = { previous, current in
            // The rules are pure and tested in LiltCore; the source only feeds them readings.
            guard let event = BatteryEvents.event(from: previous, to: current) else { return }
            let now = Date()
            host.upsert(Activity(id: "battery", source: "battery", priority: BatteryEvents.priority(for: event),
                                 content: .battery(BatteryEvents.content(for: current, event: event)),
                                 startedAt: now, expiresAt: now.addingTimeInterval(3)),
                        alert: true)
        }
        monitor.start()
    }

    func stop() { monitor.stop() }
}
```

## Shape

```
LiltCore   (pure Swift, no AppKit; fully unit-tested)
  Activity, ActivityContent      what wants to be shown, as data
  ActivityStore                  ordered by priority, then recency; picks primary and secondary
  IslandModel.reduce(_:now:)     mutates the model for one event, returns effects; timers are effects with tokens
  Presentation                   derived from the model: hidden, dormant, compact, peek, hud, expanded
  IslandLayout                   presentation + notch metrics -> target geometry (size, radii, shadow)
  MotionSpec / Spring            named springs, analytic overshoot and settle time
  ExternalActivityRequest        the CLI and IPC schema, validated at the boundary
  MediaBridgeMessage             the lines the Now Playing helper writes, with finite numbers only

Lilt (app)
  IslandController               owns the model, runs effects, feeds events in
  IslandPanel + IslandHostView   one non-activating panel per island; tracking area on the island's own pixels
  Views                          SwiftUI: IslandShape (Animatable), compact wings, peek, HUD, expanded pages
  Sources                        NowPlaying (via the bridge), Volume, Brightness, Battery, Timer, External,
                                 Drives, AudioOutput, Calendar (opt-in)
  Settings window, status item, debug interface

LiltMediaBridge (helper app, bundle ID com.apple.lilt.media-bridge)
  MediaRemote -> JSON lines on stdout; commands on stdin. Exits when Lilt closes the pipe.

lilt (CLI)  posts ExternalActivityRequest as a distributed notification. With --pid (or LILT_PID)
            every notification carries "pid" in its userInfo, and other Lilt processes ignore it.
```

### State lives in one place

`IslandModel` holds:
- the activities;
- the active HUD;
- the active peek;
- the pointer (`outside` or `inside`; hover intent and clicks arrive as events, not pointer states);
- the user's expansion (`collapsed` or `expanded(page:origin:)`), the page last viewed and when a hover opened it;
- which activities are new since the island last closed;
- whether a file drag is over the island and whether a page menu is open;
- suppressions (fullscreen, user-hidden, no display);
- the behaviour settings (hover delays, haptics and the like);
- the live timer tokens.

Nothing else in the app keeps island state. `Presentation` is computed from the model, never stored. `model.reduce(event, now: date)` applies one event to the model in place and returns effects (schedule or cancel a timer, play a haptic, watch for outside clicks), and the controller performs them. A timer fires as `.timerFired(token)`; the reducer ignores tokens it no longer holds. This replaces Alcove's 20 debounce tasks and generation counters with one rule.

The presentation follows a fixed order. A suppressed island is hidden. Otherwise the user's expansion wins, then a HUD, then a peek, then the top activity in compact form, and finally the dormant shape.

### Opening the island

The rules for what opens the island, and on which page, are stated here and applied in `IslandModel`.

- **A pointer that comes to rest on it opens it** (`HoverIntent` decides what a rest is, see [Windows and input](#windows-and-input)). Resting on a peek opens the page the peek came from. Resting on a peek's action button does not, since the button is about to be pressed; moving off it and resting does. Resting on a HUD does not either.
- **A pointer that only passes through opens nothing.** A peek or HUD under it is held, and its dismiss timer restarts when the pointer leaves.
- **An island that closed under the pointer does not reopen by hover** until the pointer has left and come back.
- **A click opens it at once**, whether or not the hover delay has passed. A hover delay that ends later changes nothing.
- **A click within 0.7 s after a hover opened it confirms the open.** The click was aimed at the closed island. The island stays open and now counts as opened by a click, so it takes the keyboard and Escape closes it. Every click in that time does the same, so a double click also leaves it open. After that, or if the clock went backwards, a click on empty space closes it.

However it is opened, except by a drag, it shows the first of these that exists:

1. the activity peeking now;
2. an activity that is new since the island last closed. New means it started or it alerted (a new track, a timer that started or finished, a drive that mounted, a script's activity). When several are new, the highest in the store's ranking wins;
3. the page last viewed, if the island closed less than five minutes ago;
4. the highest-ranked activity;
5. Home.

What counts as new:

- Opening on a page, picking one or dropping files makes everything old. A drag that drops nothing does not.
- An update without an alert is not new. With track peeks turned off, that includes a new track in a player already showing.
- Nothing that happens while the island is open is new.
- A `background` activity that starts without an alert is not new. That covers the shelf, which is published at launch and again when a file check finds its files.

What counts as viewed is the page the island opened on, one the user picked, or the shelf after a drop. A page the island falls back to by itself is not remembered: the next page when an activity ends, Home when nothing is live, or the shelf after a drag that dropped nothing.

### Motion

| Spring | Response | Damping ratio | Overshoot | Used for |
| --- | --- | --- | --- | --- |
| `open` | 0.40 s | 0.74 | ~3 % | silhouette growing to peek or expanded |
| `close` | 0.34 s | 0.95 | ~0 % | silhouette shrinking: decisive, no wobble |
| `shift` | 0.36 s | 0.80 | ~1.5 % | compact width changes, activity swaps |
| `hud` | 0.30 s | 0.78 | ~2 % | HUD in and out, its bar moving to a new level |
| `content` | 0.28 s | 1.00 | 0 % | content position, scale and blur |
| `micro` | 0.22 s | 0.72 | ~3.5 % | hover breathing, button press |
| `flip` | 0.45 s | 1.00 | 0 % | a new cover turning over; the bars easing to its tint |

Content morphs with the shape instead of cross-fading through it. Elements an activity shows in more than one presentation (artwork and bars; a timer's ring and time left; the leading symbol) are drawn once, in a layer above the presentation's content, and each presentation marks their place with an invisible anchor keyed by activity and role (`matchedGeometryEffect` in one namespace owned by the root view). Anchors are invisible through `opacity(0)`: a `hidden()` view is not registered as a matched-geometry source, which left every element unmatched and drawn at the size of the island. Each element has exactly one matched-geometry source (`MorphSources`): the anchor of the presentation being rendered when it has one, otherwise the anchor the element followed in the last rendered presentation, which stays the source until the element's removal has finished; an interruption hands the source back. The content view updates the table as it renders, in the same update that lays the anchors out, so a presentation the model passes through between two frames never becomes a source. Each element has a fixed frame per stage (`MorphMetrics`) and only its position is matched, and it is drawn only while the current presentation has laid out its anchor, so a lost match can misplace an element slightly but never let it cover the island. A cover fills its frame, a square, whatever shape the artwork has: the picture is cropped around its middle (`CoverShapeTests`). With the debug interface on, `lilt state` lists each drawn element's frame under `morph`. The presentation changes inside the silhouette's spring transaction, so the anchors move and the elements follow on that same spring, restyled (size, radius, scale, colour) as they go; an interruption retargets them from where they are. Compact and peek are one view, so a peek keeps the wings where they are and only fades in its extra line. The open island keeps one identity across page changes: its header and page buttons stay put, the page body fades, and each page's shared elements fade with it, since no two pages show the same activity; a title that both the peek and the open island show travels as two copies that cross-fade. Everything without a counterpart fades: in as the silhouette starts moving (the `content` spring, blur 3 → 0), out over 0.12 s (ease-out, blur 0 → 3), never scaled. A track change within the same player keeps the previous cover for up to 1 s while the new one loads (never across a change of player; an empty report ends any hold at once), then turns it over on `flip`. A change mid-turn replaces only the face turned away, judged from the spring actually running (position and velocity); a change mid-fade waits for that fade to finish (a later change replaces it), except that a real cover never waits for the placeholder: it fades in at once over the partly shown placeholder. Each change picks fade or flip when it starts, from what is on screen then: a blend that includes the placeholder fades, cover to cover flips. Nothing visible is ever dropped. Covers a turn still shows stay in the image cache until it settles. Presets (Gentle, Balanced, Lively) change response and damping together. Reduce Motion swaps springs for short cross-fades: nothing travels, nothing blurs, covers cross-fade over 0.25 s, and progress rings jump to each new value. SwiftUI's springs keep velocity when a transition is retargeted mid-flight.

### Windows and input

- One `IslandPanel` per island: borderless, non-activating, level just below pop-up menus, on all Spaces, beside fullscreen apps. It is fixed-size (the largest island plus shadow margin), so it never resizes during a morph.
- Hit testing is the window server's: transparent pixels pass clicks through to the menu bar, and the island's own black pixels receive them. The dormant island is an opaque shape exactly under the hardware notch: invisible, but it receives the pointer.
- Hover uses an `NSTrackingArea` on the island's bounds, so Lilt hears about the pointer only while it is over the island. There are no global mouse monitors. An outside-click monitor exists only while expanded.
- Hover intent: the island "breathes" (a micro grow) at once. It opens on hover only when the pointer moved onto it and then rested there, slower than about 120 pt/s, for the hover delay (0.35 s by default); fast movement restarts the clock, and an island that grows under a still pointer never opens until the pointer moves. `HoverIntent` decides this from timestamped samples, which the tracking area delivers as mouse-moved events only while the pointer is over the closed island; the reducer hears `.pointerRested` and applies the rules in [Opening the island](#opening-the-island). The open island stays open across brief exits (collapse delay).
- The tracking area is replaced whenever the island's rectangle changes, and AppKit sends no exit when an area shrinks away from a still pointer. `PointerTracker` tags each area, ignores events from replaced ones, and after every replacement reconciles with the real cursor position; reconciling never counts as movement. A page menu opened from the island holds it open until the menu closes, then reconciles the same way.
- Pages change with buttons in the header's right wing, not sideways swipes, which fired by accident. Two-finger swipes are vertical only (down opens, up dismisses) and can be turned off. [Opening the island](#opening-the-island) says which page it opens on.

### Extensibility

- Built-in sources implement `ActivitySource` and publish `Activity` values. Content is a closed set of templates (`nowPlaying`, `shelf`, `timer`, `battery`, `generic`) that the app knows how to render at fixed sizes.
- External clients publish `generic` activities through the CLI or a distributed notification, validated and rate-limited at the boundary.
- Built-in generic activities may carry actions (`ActivityAction`: id, title, symbol, role): pills in the open island, the first as a button in the peek. A press reaches `IslandActions.performAction(activity, action)`; `ActivityActionRouting` checks the activity still offers it and hands it to the source named by the activity's `source`. External activities never have actions. The peek's button has a fixed frame (`IslandLayout.peekActionFrame`) that the host view hit-tests, so a press there reaches the button instead of opening the island. A page with actions is taller by `IslandLayout.actionRowHeight`, scaled with the open size like the rest of the page, and the canvas is measured to fit it at Large.
- System sources are event-driven and cost nothing at rest: drives from NSWorkspace mount notifications, output changes from a Core Audio listener on the system object. Upcoming events is the one source with a timer, and only while it is on: it wakes at the moments `UpcomingEvents` names (ten minutes before, at the start, five minutes after), never within a minute of its last look, and also on EventKit's change notification. It asks for calendar access only when the user turns it on.
- No third-party code ever runs inside Lilt.

## Decisions and the alternatives that lost

| Decision | Picked | Lost, and why |
| --- | --- | --- |
| Island state | Pure reducer with tokened timers | Observable controller with flags (Alcove): invalid combinations are representable, and interruption logic scatters. Phase enum inside a view (Droppy): cannot be tested away from the UI. |
| Motion engine | SwiftUI springs on an `Animatable` shape, with content in the same transaction | Custom integrator on a display link: needs a second animation system kept in sync with SwiftUI content. Core Animation springs: smooth under main-thread load, but retargeting needs presentation-layer reads and velocity estimates, and content would run on another timeline. Revisit only if captures show jank. |
| Hover | Tracking area on the island's own pixels | Global mouse monitors: measured ~9× idle CPU and 50+ wakeups/s while the mouse moves anywhere (Droppy). Polling: wakes constantly. |
| Extensions | Declarative activities over IPC | In-process dylibs (Droppy): a crash in one takes down the island, and library validation must be disabled. |
| Now Playing | `com.apple.`-prefixed helper streaming JSON lines | Perl-hosted adapter: works today but depends on a system interpreter and an extra framework; same gate either way. |
| Packaging | SwiftPM targets plus a bundling script | Xcode project: not installed on the build machine, and harder for agents and contributors to drive from a terminal. |

## Slices

1. **Core:** `LiltCore` model, reducer, store, layout, springs, request schema, with unit tests.
2. **Shell:** the app bundle, panel, shape, hover and click, dormant ↔ expanded, debug interface. Proved with on-screen captures and energy runs.
3. **Now Playing:** the bridge helper, the source, compact, peek and expanded views. Proved with the test player.
4. **HUDs:** volume (CoreAudio, passive; a key tap when the user opts in and grants Accessibility) and brightness.
5. **Activities:** timer, battery and external (CLI).
6. **Settings:** preferences, motion presets with a live preview, display choice, launch at login, status item.
7. **Measurement:** side-by-side motion and energy numbers against Alcove and Droppy.

## As built: what changed while building

- **Clicks open on mouse down.** SwiftUI's tap fires on mouse up and measured 109–130 ms from click to motion. The host view now claims clicks on the closed island in `hitTest` and opens on mouse down (47–67 ms). Once the island is open, clicks go to the SwiftUI controls, and a click on empty space closes it, except just after a hover opened it (see [Opening the island](#opening-the-island)).
- **Pointer events are idempotent.** AppKit re-sends "entered" whenever a tracking area is rebuilt under the pointer, which could reopen an island the user had just closed. The reducer now ignores an enter while the pointer is already inside, and an exit while it is already outside.
- **The visualizer is driven by the app at ~15 fps.** Render-server animation cost the app nothing but cost WindowServer about 6 points of CPU. Updating four small layers from a display link costs the app 0.37 mW and WindowServer 2.3 points. See [performance.md](performance.md) for the experiments that did not help.
- **Limits on everything a local process can send.** External activities have a global token bucket (burst 40, 20 per second), a per-activity limit of 20 updates a second, and at most 16 live per client set. Command timers are capped at 8. The island itself holds at most 64 activities.
- **The bridge waits briefly for artwork.** MediaRemote sends a new track's metadata about 50 ms before its cover. The bridge checks every 25 ms for up to 100 ms, so the peek shows the new cover, and track changes reach the island in about 150 ms.
- **The bridge can die without consequences.** The app detaches the pipe reader at EOF, ignores SIGPIPE, writes with the throwing API, and restarts the helper with backoff. Killing the helper mid-playback was tested: Lilt kept running, did not spin, and a new helper took over about a second later.
- **Observed state is stored before anyone hears of it.** `@Observable` tells observers in `willSet`, before the new value is stored. SwiftUI can render a view during that notification. A new track stores its cover, then publishes the presentation. The cover's `onChange` starts an animation, the notification flushes the pending updates, and SwiftUI renders whichever of those views are invalid. A view rendered there read the old presentation, subscribed again after the change was announced, and was never told about it. The open Now Playing page kept the previous title, artist and scrubber while the cover turned over. Whether the page was among the views rendered then depended on observer order, and that order differs from process to process. `IslandViewState` and `ArtworkProvider` declare `StoreThenNotifyRegistrar` (LiltCore) as `_$observationRegistrar`. Current Swift 6 compilers make the `@Observable` macro use a declared registrar of that name, for assignment and for in-place changes. That is observed compiler behaviour. It is not a documented extension point. These two objects are the workaround. Other observables keep the registrar the macro generates. The declared registrar stores the new value, then tells observers, so a view rendered during the notification reads the stored value. `declaredRegistrarStoresOnIslandState` fails if `IslandViewState` notifies before the value is stored. That happens if this registrar notifies first, and it happens if a toolchain stops calling the declared registrar while the standard registrar still notifies before storing. `NowPlayingPageTests` checks the same contract with stand-in views that re-read inside every notification. Those stand-ins are not SwiftUI. `NowPlayingRenderedPageTests` hosts the real island views in an `NSHostingView` that is never ordered front, gives `NowPlayingSource` a track change and its cover, and compares the title the page drew with the same words drawn by a plain `Text`, pixel by pixel. The accessibility tree is empty while that window is off screen, and text recognition can take longer than the test to load. `Island.wait` advances only the source's presence deadline. The controller still uses `Date()` and real dispatch timers. Artwork expiry uses wall time.
- **A drop does no file work.** The drag source vouches for its files, so a drop only records paths, deduplicated and capped at 50 in `ShelfContent`. Existence checks run on a background thread on launch and every three seconds while the shelf is open, and tile icons load off the main thread into a cache. A drag cancelled over the island ends through `draggingEnded`, and hover exits and collapse timers leave an open drop zone alone until the drag ends.
- **Test input is guarded.** The probe presses a mouse button only when, at that moment, the accessibility hit test puts the press in the app under test and Mission Control is closed. The hit test follows the window server's routing, so a transparent part of a window reports the window underneath. Scenarios with malformed drag paths, or that would leave the button held, are refused before any input. This came after a drive ran with Mission Control left open by an earlier shelf test and dragged another app's window thumbnail into the Spaces bar.
- **Replacing the system HUD is opt-in.** By default Lilt observes volume and brightness changes and its HUD appears beside the system's. The setting "Replace the system volume and brightness HUD" (off by default, in the Activities tab with the Volume and Brightness switches) runs an active `CGEventTap` at the session level, inserted at the head, for system-defined events only, so the window server wakes Lilt for those and nothing else, and nothing runs while idle. When the user turns the setting on, Lilt asks macOS to show its Accessibility prompt (`AXIsProcessTrustedWithOptions`). It never asks at launch, and it never changes the permission itself. Until it is granted the setting reads "Needs Accessibility" with a button to the Accessibility pane, and Lilt re-checks when it becomes active and when settings open. The rule throughout: a key the user presses does what macOS would have done, by Lilt or by macOS, in the order pressed, and a burst of ordinary keys never loses a step.
  - *Where the HUD shows.* Closed, the HUD is the island's presentation. Open, it takes the title's place in the header's left wing (the closed HUD's icon and a bar as wide as the title area, with the same stretch past the ends), cross-fading with the title on `islandFade` (without a HUD, a title that changes in place, such as a drive's page as it ejects, is replaced through `InPlaceSwap`); the page buttons stay and keep working. So `IslandModel.showsHUD` is true whenever the island is not hidden (suppressed, except HUDs kept in fullscreen apps), and opening or closing the island never moves keys between Lilt and macOS.
  - *Controls and ownership.* The tap recognises media key events (subtype 8) for sound up, sound down, mute, brightness up and brightness down (`MediaKeyPress`); everything else goes back unchanged, keyboard illumination included. Keys belong to two controls: the output (volume and mute of the current default output device) and the built-in display's brightness. Each control is Lilt's or macOS's at any moment (`KeyOwnership`, on one monotonic clock, system uptime). Lilt takes a new press only if the control is not latched, Lilt's HUD can show (decided when the key is accepted), the hardware allows that key (from the snapshot), and the control has been quiet for at least a second, counted from the later of its latest event passed to macOS and the start of its generation. Every event of a control that goes to macOS (a press, a repeat or a key up, a system shortcut, a key Lilt could not take) restarts its quiet second. Presses with Control or Command, and with Option but not Shift, are macOS shortcuts (an external display's brightness, mirroring, Sound or Displays settings) and always go to macOS (`MediaKeyModifiers`). Ownership overrides press claims (`MediaKeyDecider`): the moment a control is macOS's (a passed press of it, a latch, a new generation) the rest of any press Lilt took on it goes to macOS; a press that started with macOS stays with macOS to its key up, and the repeats and key up of a press Lilt still owns follow its first decision.
  - *Generations and latches.* A generation starts when a tap session starts, when the default output device changes (output only) and when the tap is turned back on after the window server disabled it (every control), so each starts as macOS's for a second. A control is latched to macOS after a press that came out unchanged or uncertain, or a transaction (reads, writes and readback) slower than 250 ms, until its next generation.
  - *With the HUD switches.* A switch that is off stops its source, and a stopped source reports no output or display, so that control is unavailable and its keys are macOS's: Lilt never takes a key it would answer with nothing on screen. With both switches off the tap is not installed at all.
  - *One key at a time, answered in place.* Each key is handled synchronously inside the tap's callback, in arrival order, on the tap's own thread: it first drains what the listeners observed since the last key (below), reads a snapshot of what main knows (`MediaKeySnapshot`: HUD visibility from the model, the output's device, name, settable elements and mute from the volume source, the display from the brightness source, and the output's generation), decides, and if the key is Lilt's applies it there (`LevelKeys`), never on main. After its reads and immediately before its first setter it reads the current default output device (one property read); if that is no longer the snapshot's device (even if it changed while the press was reading), the key goes to macOS and the output starts a new generation, so it stays macOS's until a second after main catches up. The output's name comes from the snapshot. HUDs go to the main queue, which keeps them in order. Nothing is queued or re-posted. Main never reads the session's state: the session's starting ownership is published under the tap's lock before its thread starts, and after that only what the session publishes.
  - *Three outcomes, no undo.* A press's writes are submitted in order and stop at the first setter that reports an error (`WriteOutcome`). Applied (every setter succeeded): the event is consumed and the plan's HUD shows. Unchanged (no setter was called: a read failed, or there was no plan): the original event goes back to macOS in its place, and the control latches. Uncertain (any setter reported an error, first or later, such as a muted output whose level write fails after the unmute): a setter that reports an error may still have changed the device, so the event is consumed (passing it could apply it twice), the control latches, and the HUD shows the level read back if it can be read. Nothing is written back: a write the device accepted may land later, so an undo could race it. A mute that exists but cannot be read is never guessed at.
  - *Intents, resolved by observation.* Core Audio may apply a write some time after `AudioObjectSetPropertyData` returns, and brightness ramps through intermediate values, so Lilt never assumes a write has landed. `LevelKeys` keeps a `PendingIntent` per control, which tracks each property (each volume channel, the mute, brightness) on its own: the value Lilt last asked for, the value before its unresolved writes and every target since, the time of its own latest write, and the latest observation applied to it. A property is tracked from the first setter Lilt calls for it, and a press advances only the properties whose setters it called, so a mute-only press leaves the channels' state and window as they were. A press that writes some volume channels also tracks the others it read, as passive baselines (their reading, with no write or window of their own): on a two-channel output with one channel held at 0, a change to that channel shows an external change for the group even while the other channel's value lies in its pending span. Each read and each setter of a press is timed immediately before it (the transaction's start is never used): a press's reading of a property counts as an observation at the moment of that read, so it can confirm writes and makes any sample of that property taken before it stale, and a passive baseline is observed at its member's read; each setter's time is its property's write cutoff. The volume source's Core Audio listener (each volume element and the mute) and the brightness source's DisplayServices callback post every value they observe, with its device and the time it was sampled (taken just before the read; the brightness callback reads the display itself rather than trust the notification's value), to a thread-safe inbox while a tap runs (`ObservationInbox`, read where each change is reported rather than after the hop to main); the session drains it in sample order before each key. An observation sampled before the latest write of its own property (the moment that property's setter was called), or before one already applied to that property, is stale and ignored; a write to another property never makes it stale. An observed value within the tolerance of the latest intended one resolves that property's pending writes, unless it is short of the target on the side the writes came from (a ramp or an earlier write can pass through it there) or the target lies within the range of earlier values of the burst (a reversal or a return); then it counts as still landing, and the trust window confirms it; a value inside the span (from the level before the writes through every target since, with a tolerance of 1/128 for rounding) is a write still landing; any other value, or a different value on a resolved channel or mute, is an external change (a slider, another app, a mute from Control Center) and stops tracking that property; the volume channels stop together, since a slider moves them together and planning half from intent and half from readings would break their balance, while the mute stops alone. A press plans from the intended (canonical) level while a channel's writes are unresolved and the reading lies in their span, and also after they resolve while the reading stays within the tolerance of it, so a device that rounds (or a ramp that stops just short) never costs the next key its step; it plans from the intended mute while a mute write is unresolved. Otherwise it plans from the reading, and a reading that contradicts the intent stops tracking that property. So after Up lands at 56.25 % and a slider returns to 50 %, Down steps from 50 %; and after an external mute the next volume key unmutes. Unresolved writes are trusted only for a second after their own property's latest write, as a backstop: after that each value must read as its intended one (it landed), or that property stops being tracked; an uncertain outcome or an output that moved clears every property. With a master control (element 0) Lilt steps that; without one it steps each settable channel by the same amount, the loudest landing on a boundary, so balance holds. Steps are sixteenths, or sixty-fourths with Shift and Option, landing on boundaries as macOS does; up and down unmute, mute toggles on its own. A press against the limit changes nothing, and the HUD's bar stretches 6 pt toward it, stays out while a held key repeats (until 0.12 s after the latest press) and springs back on `micro`. With Reduce Motion it does not stretch.
  - *Sessions.* Each start of the tap is a session with its own thread and run loop, its own ownership, `LevelKeys` and intents. Stopping marks the session stopping (keys reaching it meanwhile pass unchanged, in order) and schedules its teardown on its own run loop, after any callback in progress: it disables and invalidates the tap, removes its source, stops the run loop and tells main. A stopped session publishes nothing more, however late its last key ends. There are never two sessions, and main never waits for a stopping one, which a stalled driver can hold up: starting then leaves the status unavailable, and Lilt starts the new session as soon as the old one tells main it is done. A session does not keep its tap in memory: it stops when the tap goes away. If the window server disables the tap (a callback timed out, or secure input), keys go to macOS unseen while it is off, so brightness observation treats the tap as not running and the input heuristic applies to them; a second later Lilt turns it back on on the tap's thread, marks it running again and starts a new generation of every control, or stops if the permission is gone. If the tap cannot be created, Lilt keeps observing. With the debug interface on, `lilt state` reports `hudReplacement` and, while the tap runs, `keyOwners` (for `output` and `brightness`, `lilt` or `macOS` with the reason: quiet, latched, hidden, unavailable). Ad hoc builds change identity on every build, so a grant must be renewed after rebuilding.
  - *Assumptions and limits.* These are stated limits of an opt-in feature, not platform guarantees. macOS never says when it has applied a key it was handed: Lilt assumes it has done so within the quiet second. If a device applies writes late, a key handed to macOS within a moment of one of Lilt's own writes to that control can be applied by macOS against the level before that write. A driver call blocked past the window server's tap timeout delays keys until the tap is disabled, after which they go to macOS. Observations are read when Core Audio or DisplayServices report a change, not delivered with it: if a write lands and an external change takes the level back inside the pending span before either is read, and the next key comes within the second, that key plans from the intended level. A device that rounds a write by more than 1/128 never reads as the intended value: the first observation or reading outside the span stops tracking it at once, and one that lands inside the span (a rounding back toward the level before) keeps it unresolved until a second passes without another write to that property, after which the reading, not being the intended value, stops tracking it. Within a burst that reverses or returns to an earlier level, and on a device that stores a write short of its target, an external change inside the span is not told apart from a write still landing until the property's trust window ends. An external change made while a press is between its first read and the landing of its last write races that press on the device, as macOS's own writes would: whichever reaches the device last wins. A change within the tolerance (1/128) is not seen. The randomized model test (`MediaKeyModelTests`) skips exactly the external changes these limits describe (racing a press, inside a span still in doubt, a mute still in doubt, within the tolerance) and names the limit for each skip. An ambient brightness change inside the second after a passed brightness key can still show a HUD (below). The rules are unit-tested, and `MediaKeyModelTests` drives the planning and intents through 5,000 randomized runs per case (a master, two balanced channels, or the built-in display; writes that land late, rounded or ramping; listener samples taken and posted late; external changes; random keys, modifiers and spacing; every read and setter its own step on the simulated clock, so samples, landings and external changes fall between them) and checks each key against a separate implementation of how macOS steps (`MacOSKeys`), not against Lilt's own code; it also checks that it catches reads stamped at the transaction's start. `KeyTapLifecycleTests` starts, stops and restarts sessions through a stand-in for the window server (`KeyTapSystem`: a plain Mach port that calls the session's callback). The tap itself has not been driven on a machine with the grant.
- **Brightness HUDs follow the user, not the sensor.** DisplayServices reports automatic changes too (ambient light, dimming before display sleep, the ramp back after unlock), which popped a HUD with no key press. An observed brightness change now shows the HUD only within a second of a media key (`ObservedBrightness`, from `CGEventSourceSecondsSinceLastEventType` for system-defined events, which needs no permission), so typing or moving the mouse during an automatic change shows nothing. Whether the window server tracks that event type is undocumented, so until a fresh media key age has been seen once the rule falls back to the age of any input; a real brightness key shows the HUD either way. This is a heuristic: without the tap Lilt cannot see which key was pressed, so an automatic change within a second of another media key can still show a brightness HUD. While the tap runs (and the window server has not disabled it), brightness keys Lilt applies show the HUD from their own write, and an observed change shows one only within a second after the tap passed a brightness key event to macOS (`ObservedBrightness.tapAllows`); an ambient change inside that second can still show a HUD. The input age is sampled in DisplayServices' callback, not after the hop to the main thread, so a delay cannot cost a real press its HUD. The volume HUD still shows every change, including a script's. The source watches the built-in display, or the main one while no built-in display is online, and registers again when that changes, as when the lid opens with another display attached.
