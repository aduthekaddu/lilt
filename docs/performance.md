# Performance

All numbers come from one Mac (Apple M5, macOS 27.0.1, built-in 60 Hz display with a 179 × 32 pt notch) on the night of 21 October 2026, using the tools in `tools/`.

- **Energy and CPU:** `lilt-probe rusage` takes `proc_pid_rusage` deltas per second. Energy is Apple silicon's per-process energy counter (`ri_energy_nj`); wakeups are package-idle and interrupt wakeups.
- **WindowServer:** its counters are not readable without root, so its cost is the mean of `top`'s CPU column across paused-versus-playing A/B rounds (`tools/ws-ab.sh`). A control run with no notch app showed no difference (+0.2, −0.0, +0.1 points).
- **Motion:** `lilt-probe scenario` drives real pointer input and records the island's outline at 60 fps with ScreenCaptureKit. `tools/analyze-run.py` fits a spring to each motion; `tools/pacing.py` counts dropped frames during fast motion. Continuously animating content shows a ~4 % capture-jitter floor.

Raw data stays out of git, under `research/raw/<app>/`.

## At rest

| | CPU | Energy | Idle wakeups | Interrupt wakeups | Footprint |
| --- | --- | --- | --- | --- | --- |
| **Lilt** (3 × 60 s) | 0.001 % | 0.003 mW (0.009, 0.000, 0.000 per minute) | 0.01/s | 0.01/s | 17.4 MB + 4.6 MB media helper |
| Alcove 1.7.7 | 0.035–0.062 % | 0.023–0.059 mW | 0.25–0.33/s | ~1.1/s | 47 MB + 4 MB helper |
| Droppy 16.1.2-beta.1 | 0.22–0.38 % | 0.6–2.2 mW | ~0/s | ~2.3/s | 90 MB + 4 MB helper |

## Moving the mouse elsewhere for 30 s

| | CPU | Energy | Idle wakeups | Interrupt wakeups |
| --- | --- | --- | --- | --- |
| **Lilt** | 0.002–0.003 % | 0.002–0.005 mW | 0.03–0.07/s | 0.07–0.20/s |
| Alcove | 0.038 % | 0.040 mW | 0.20/s | 1.1/s |
| Droppy | 2.7–3.9 % | 3.1–5.0 mW | 30–53/s | 55–101/s |

Lilt hears the pointer only through a tracking area on the island's own pixels, so pointer movement anywhere else never reaches it. Its debug counters confirm no pointer events arrived during the run.

## While music plays (silent test track)

| | App process | WindowServer (A/B) | Island repaint |
| --- | --- | --- | --- |
| **Lilt**, bars moved by the app, at 15 fps then (default) | 0.31 % CPU, 0.37 mW | +2.1 to +2.5 points (mean +2.3) | ~17 frames/s |
| Lilt, bars in the render server ("Smooth") | 0.000 % | +4.6 to +8.5 points (mean ~6) | 60 frames/s |
| Lilt, bars still | 0 | 0 | none |
| Alcove | 0.34 % CPU, 0.29 mW | +0.6 to +2.3 points (mean +1.5) | 60 frames/s |
| Droppy | 0.36 % CPU, 0.66 mW | +1.6 to +3.2 points (mean +2.4) | 60 frames/s |

- Render-server animation costs Lilt's process nothing but costs WindowServer the most.
- Removing the content mask, the blur, or the shadow; making the backing opaque; layer-backing the host view; or shrinking the window did not change this (each ±1 point).
- Updating four small layers from a 15 fps display link was the cheapest moving option measured, so it is the default. Since 1.2 that link asks for 24 fps (`FramePace.bars`, 15 to 30). Its cost at 24 fps has not been measured, so expect it to be above the row in the table. In Low Power Mode the bars stand still.
- Alcove's WindowServer cost is still lower per update, and why is an open question.

### Live bars

Live bars ask for 30 steps a second and leave out those that would move no bar by half a pixel. Counted with the app's own `SoundBars` on an 18-second test song, at the size the bars have beside the notch:

| The music | Steps drawn in a second |
| --- | --- |
| The whole band | 30 |
| A voice alone | 28 |
| One held chord | 15 |
| Silence | 0, and the display link is gone |
| For comparison, the bars that move by themselves | 24 |

So with a full band they draw a quarter more often than the default bars, and cost WindowServer that much more.

Measured on 2 January 2027 on one of GitHub's Macs (a virtual machine with macOS 26.7 and no graphics chip, so only the differences mean something), a release build, one set of bars of 18 by 14 pt in a window of its own, over 9 s of that song:

| | App process | WindowServer | coreaudiod |
| --- | --- | --- | --- |
| Bars still, music playing | 0.06 % | 0.06 s | 0.13 s |
| Bars that move by themselves | 1.18 % | 0.66 s | none played |
| **Live bars** | 1.10 % | 0.81 s | 0.23 s |

To hear the music costs the app nothing that shows beside the drawing, and `coreaudiod` about a hundredth of a core. The bars and the tap were both gone 0.25 s after the pause. On a real screen this is still to be measured.

## Behind the lock screen, while an agent works

An agent at work has a slow pulse beside the notch, drawn about six times a second. Measured on 31 December 2026 on the same Mac (macOS 27.3) with `lilt-probe rusage` over 10 s, both apps at the same time:

| | CPU | Energy | Idle wakeups |
| --- | --- | --- | --- |
| Lilt 1.2.0-rc.2 | 0.458 % | 0.368 mW | 6.70/s |
| **Lilt**, clocks stop when nobody can see them | 0.018 % | 0.015 mW | 0.40/s |

The bars and the pulse now stop whenever macOS says that the island's window cannot be seen (`SeenView`). On screen, the pulse costs 0.24 % CPU and 0.18 mW.

## While lyrics are open

Measured on 1 January 2027 on the same Mac (macOS 27.3) in a release build, with `proc_pid_rusage` over 4 to 12 s for each row. The island was in a window beyond the edge of the screen, in a process that runs the application's own loop. These are the figures of the app process alone. Five runs, and two of the first version:

| | CPU | Energy | First version, in SwiftUI |
| --- | --- | --- | --- |
| Song plays, drawer closed | 0.3–0.4 % | 0.4 mW | the same |
| Lines with one time each, a new one every 3 s | 1.4–1.6 % | 3.7–4.1 mW | 22 %, 38–49 mW |
| Lines with a time for each word | 0.8–1.0 % | 1.3–1.7 mW | 19 %, 28–33 mW |
| A pause, with the three dots | 0.3–0.4 % | 0.3–0.5 mW | 10 %, 11–12 mW |
| Scrolling at 60 steps a second | 3.4–4.1 % | 4.6–6.2 mW | 20 %, 34–51 mW |
| Song paused | 0.02 % | 0.02 mW | 0.05–0.08 % |

The footprint grows from 26 MB to 44–53 MB while the drawer is open: the words of a song are kept as pictures.

A window in a plain test process is no place to measure this. Without the application's loop SwiftUI does not wait for the display, and draws again as soon as it is done. The same scenes then took 50 to 100 times the energy.

## Memory

| | Footprint |
| --- | --- |
| Just started | 19–21 MB |
| Open, glass surface | 96–121 MB, of which 54–66 MB are the glass, in graphics memory |
| 8 s after closing | 36 MB; the system has taken the glass back |
| After Settings was open once | 54–57 MB |

- Ten minutes after the island closed, and when the Mac goes to sleep, Lilt lets go of covers, file icons and thumbnails that nothing on screen needs (`IdleTrim`). By their limits these are at most about 5 MB.
- What Settings leaves behind is not data: 18.5 MB of the allocator's 36 MB were in use. `malloc_zone_pressure_relief` gave none of it back, so Lilt does not call it.

## Frame rate

Page and agent glides ask for 120 frames a second and allow 60 (`FramePace`). In Low Power Mode the system decides. The effect on a 120 Hz display is not measured: this Mac's display has 60 Hz.

## Motion on screen

Springs are fitted to the island's width; ζ is the damping ratio.

| | Open | Close | Click to first motion | Track change to peek | Dropped frames in fast motion |
| --- | --- | --- | --- | --- | --- |
| **Lilt** | 0.39–0.40 s, ζ 0.74–0.76; 2.6–3.5 % overshoot; 98 % at ~217 ms | 0.30–0.33 s, ζ 0.98–1.04; no overshoot | 47–67 ms | 148–174 ms | 5.0 % |
| Alcove | 0.62–0.71 s, ζ 0.60; 8–9 %; 98 % at 267–300 ms | 0.33–0.40 s, ζ 1.0–1.14 | 52–56 ms | 132 ms | 3.2 % |
| Droppy | 0.69–0.75 s, ζ 0.60; 8–9 %; 98 % at ~320 ms | 0.47–0.67 s, ζ 0.88–1.0 | 56–83 ms | 986 ms | 10.5 % |

Interruptions keep momentum. Closing Lilt 70 ms into an open lets the shape coast forward 4 % and turn back with velocity passing smoothly through zero: +1080, +480, −780, −1080 px/s on successive frames.
