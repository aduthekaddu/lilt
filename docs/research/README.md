# Research: Alcove and Droppy

This folder records what we learned from taking apart Alcove 1.7.7 and Droppy 16.1.2-beta.1 on macOS 27.0.1 (Apple M5, 1470×956 pt built-in display, 60 Hz, hardware notch 179×32 pt). It informs Lilt's design. It is not a clone spec.

- [alcove.md](alcove.md): Alcove's architecture, features, motion and performance.
- [droppy.md](droppy.md): Droppy's architecture, features, motion and performance.
- [comparison.md](comparison.md): strengths, weaknesses and what Lilt does differently.
- [interaction-study.md](interaction-study.md): how both apps handle hover, pages and file drags, studied after real use of Lilt.

## Evidence labels

Every non-obvious claim carries one label.

| Label | Meaning |
| --- | --- |
| **V-static** | Read from the shipped binary or bundle (metadata, imports, disassembly, plists). |
| **V-dynamic** | Observed by running the app and measuring it. |
| **Reported** | Stated by the vendor: website, changelog, docs, or a file inside the bundle. |
| **Inferred** | Our reading of the evidence. Treat it as a hypothesis. |

## How the evidence was gathered

All tools live in `tools/`. Raw outputs are kept out of git under `research/raw/` because they contain third-party strings and screen captures.

| Question | Tool |
| --- | --- |
| Signing, entitlements, linked frameworks, assets | REA 6.7.0 (`inspect-signature`, `inspect-macho`, `trace-dylib-resolution`, `inspect-asset-catalog`, `inspect-native-dispatch-metadata`), via `tools/rea-static.sh` |
| Every Swift type, stored property, enum case and conformance | `tools/swiftmeta.py` (decodes `__swift5_*` reflection sections; REA's reader stops at a 64 MiB budget and skips generic records) |
| Spring and easing constants | `tools/anim-constants.py` (tracks constant registers into each SwiftUI animation call in an `llvm-objdump` disassembly) |
| Feature and settings inventory | English `Localizable.strings`, current `defaults export`, vendor sites |
| Motion timing on screen | `tools/probe` (`lilt-probe scenario`: ScreenCaptureKit at 60 fps, island outline per frame, synthesized input on a timeline), `tools/analyze-run.py` |
| CPU, wakeups, energy | `lilt-probe rusage` (`proc_pid_rusage` deltas; energy is Apple silicon's `ri_energy_nj`), `tools/ws-ab.sh` for WindowServer |
| Now Playing behaviour | `tools/fixtures/TestPlayer` (a deterministic Now Playing source) |

## Gaps

- The Mac auto-locked at about 03:15 local time during the first interactive run. Desktop hover, expand and collapse measurements for both apps are therefore incomplete; the lock screen was captured instead. These are marked as gaps where they matter.
- `top`'s IDLEW column does not move between samples on this macOS build, so wakeups come from `proc_pid_rusage` only.
- WindowServer's own counters are not readable without root; render-server cost is estimated from `top`'s CPU column in A/B runs, which is noisy.
- Licensing internals were seen in passing and are deliberately not recorded.
