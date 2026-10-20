# Comparison and what Lilt does differently

Evidence labels follow [README.md](README.md). Lilt's design responds to these findings; it does not copy either app.

## Side by side

| Aspect | Alcove 1.7.7 | Droppy 16.1.2-beta.1 |
| --- | --- | --- |
| Focus | Media, HUDs, live activities, Lock Screen; polish first | Breadth: tray, clipboard, 42 droplets, HUDs, live activities |
| Size | 23 MB, 341 own Swift types (V-static) | 182 MB, 7,154 own Swift types, ~491k lines in one module (V-static, Reported) |
| Island state | One 115-field controller per display: ~20 booleans plus ~20 debounce tasks with generation counters (V-static) | Explicit `NotchAnimationPhase` enum in a 24.5k-line view (V-static, Reported) |
| Activities | Closed enums; adding one means editing the controller (V-static) | SDK with priority arbitration for one compact seat; per-activity expanded views not mounted (Reported) |
| Extensions | None | In-process dylibs with library validation disabled (V-static, Reported) |
| Windows | Notch panel plus a backdrop window per display (V-static) | One 988 × 422 pt always-on panel per display (V-dynamic) |
| Hover detection | Global mouse monitor at the top edge (V-static) | Global monitors; mouse movement anywhere costs ~9× idle CPU (V-dynamic) |
| Motion vocabulary | Small and consistent: bouncy `Spring(duration 0.35–0.6, bounce 0.3–0.4)`, critically damped springs, blur/fade/offset transitions, 50–100 ms staggers (V-static) | Many hand-tuned springs (damping 0.76–0.9) and eases per surface, plus a global speed multiplier (V-static) |
| Now Playing access | XPC helper with a `com.apple.*` bundle ID (V-static) | Helper app with a `com.apple.*` bundle ID, JSON over a pipe (V-static) |
| Visualizer | Live waveform from an audio tap (V-static) | Process tap plus FFT; repaints at 60 fps while playing, even for silence (V-dynamic) |
| Polling | Seek-position timer while playing, seven calendar timers, log scraping for Focus and AirPlay (V-static) | Fullscreen detection by "ticks", log scraping for Clock timers (V-static) |
| Idle cost | not yet measured | 0.2–0.4 % CPU, 0.6–2.2 mW, 90 MB (V-dynamic) |
| Tests | n/a (closed) | "no test target" (Reported) |

## What each gets right

**Alcove**
- The motion feels like one system: silhouette on a bouncy spring, content on critically damped springs, blur plus fade plus offset, short staggers.
- Snapshots of heavy views freeze them during morphs, so layout never fights the animation.
- Contrast adapts to backdrop luminance.
- HUD overshoot, haptics, sounds and per-model AirPods videos make events feel physical.

**Droppy**
- An extension surface with priority arbitration.
- A shared animation clock keeps the shell and its content in phase.
- Real-audio visualizer from process taps.
- An MCP server and a Live Activity model that third parties can target.
- A user-facing animation speed control.

## What each gets wrong

1. **Hidden state.** Alcove's phase lives in about 20 booleans and 20 debounce tasks. Combinations such as "expanding and collapsing" are representable, and interruption is handled by generation counters scattered across the controller. That shape produces stuck or flickering states under rapid input. **Inferred** from V-static structure.
2. **Energy spent on nothing.** Both apps use global mouse monitors. Droppy pays about 9× its idle CPU, 30 idle wakeups/s and 3 mW while the pointer moves anywhere on screen (V-dynamic). Droppy's visualizer redraws every frame during playback, even for silent audio (V-dynamic). Alcove polls the seek position while playing and keeps seven calendar timers (V-static).
3. **Closed or unsafe extensibility.** Alcove has none. Droppy loads third-party native code into its own process with library validation disabled: a crash or a bug in one droplet takes down the island, and the trust model rests on store review. Its docs admit the shell resizes and drops hover when an activity changes its flags.
4. **Incoherent motion at scale.** Droppy has dozens of unrelated spring and ease pairs across surfaces, then scales them all with a global speed multiplier. Speed scaling changes how a spring feels, not just how fast it finishes.
5. **Main-thread-bound animation.** Droppy's own README says unoptimized builds animate visibly worse, a sign that layout and diffing during a morph sit on the critical path.
6. **No tests.** Neither has tests for its state logic (Droppy states this; Alcove is closed).

## Lilt's answers

| Problem | Lilt's answer | Proof we owe |
| --- | --- | --- |
| Hidden state | One pure reducer, `IslandMachine`, maps `(state, event)` to `(state, effects)`. Timers are effects with tokens, so a stale timer cannot fire into a new state. Every transition is unit-tested, including rapid hover in/out and interruption mid-morph. | `swift test` covers the transition table and randomized event storms |
| Energy | Hover via a small sensor panel over the notch with an `NSTrackingArea`: no global mouse monitors. No polling: time-based text is derived from timestamps and only ticks while visible. The visualizer runs only while audio is audible and the island is on screen. | `lilt-probe rusage`: idle and mouse-elsewhere ≤ idle budget, compared with both apps |
| Extensibility | Built-in modules implement a small Swift protocol. Anyone else publishes **declarative** live activities (title, symbol, progress, countdown, accent, actions) over a local interface (`lilt` CLI, URL scheme). No foreign code in the process. | Driving the CLI shows the activity, arbitration and removal |
| Motion coherence | One motion system with a handful of named springs (silhouette morph, content, micro, fade). Interruptions retarget the same spring and keep velocity. User presets change spring character on purpose (response and bounce together), not just speed. Reduce Motion is honored. | Frame-by-frame captures with `lilt-probe`, compared with Alcove's and Droppy's |
| Main-thread jank | The silhouette is a lightweight `Animatable` shape whose size is precomputed per state. Heavy content is laid out before the morph starts and cross-faded, never resized during it. | Frame pacing in captures: no missed frames during morphs |
| Stability | Activity sizes are snapped to stable presets per layout, and updates that do not change layout never resize the shell. | Captures during rapid activity updates show no size jitter |
| Media access | Same proven mechanism: a tiny helper with a `com.apple.`-prefixed bundle ID streaming JSON lines, event-driven through MediaRemote notifications. | Test player fixture drives title, artwork and transport state |
| Tests | Logic lives in `LiltCore` (no AppKit), fully unit-tested; app glue stays thin. | CI-style `make check` |

## Open measurements

To finish once the Mac is unlocked:
- Alcove's idle, Now Playing and mouse-elsewhere energy.
- Desktop hover, expand and collapse capture timing for both apps.
- A clean WindowServer A/B for visualizers (no other animating windows).

The harness is ready: `tools/campaign.sh <label> <pid> hover-click-leave track-change volume-keys mouse-elsewhere`, plus `lilt-probe rusage`.
