# Testing

## On your Mac

Swift 6 from the Command Line Tools is enough.

| Command | What it does |
| --- | --- |
| `swift test --filter LiltCoreTests` | The rules: no window, no sound, less than a minute once built |
| `make test` | All tests. The app tests put windows on the screen, far outside every display and fully clear |
| `make check` | All tests, then a release build |
| `scripts/gallery.sh <folder>` | Draws the island in many states to PNG files |

## On GitHub

`.github/workflows/macos.yml` runs for every pull request and every push to `main`, on a clean Mac each time. Three jobs run side by side, and a fourth sums them up:

| Job | What it does |
| --- | --- |
| `core-and-release` | The LiltCore tests, then the release app: signature, both helpers, and a launch that stays up |
| `long-app-tests` | The open pages at every size, side by side, and the longest app suites |
| `other-app-tests` | Every test that no other job names |
| `build` | Passes only when the three above have passed. This is the check to look at |

The result belongs to the commit it ran for. The release app is kept as an artifact; nothing else is uploaded.

What that covers:

- **Toolchain:** the Xcode and Swift that GitHub's `macos-26` image has as its default. The Command Line Tools of macOS 27 are only tried on a developer's Mac.
- **Architecture:** Apple silicon. Lilt is not built for Intel.
- **macOS:** the tests run on macOS 26. The code is built for macOS 14 and later, but no test runs on 14, 15 or 27.

App tests run one after the other there, because many of them watch an animation and a hosted Mac has three cores. To find tests that got slow, look at the seconds in the log:

```sh
gh run view <run> --log | grep -E "passed after [0-9]{2,}\."
```

## What still needs a Mac with a person

A hosted Mac has no notch, no permissions and nobody at the mouse. Check these by hand, or with the drive scripts, before a release:

| What | How |
| --- | --- |
| Pointer, hover and trackpad on the real notch | `scripts/drive-pointer.sh`, `scripts/drive-island.sh` |
| Dragging files to the notch and the tray | `scripts/drive-shelf.sh`, `scripts/drive-tray.sh` |
| Settings window, next track, every feature once | `scripts/drive-settings.sh`, `scripts/drive-next-track.sh`, `scripts/drive-features.sh` |
| Volume and brightness keys | By hand, with the permission from [Permissions](../README.md#permissions) |
| Connected devices, without any | `swift scripts/fake-airpods.swift` connects AirPods that do not exist, for twenty seconds |
| AirPods, mice and keyboards that do exist | By hand: connect, run low, sleep and wake |
| Calendar, Terminal and iTerm | By hand: macOS asks for permission once |
| Real players, drives, batteries, several displays, sleep | By hand |
| Smoothness and energy | `tools/`, as in [performance.md](performance.md) |
| The tools' own tests | `cd tools/probe && swift test`, `python3 tools/tests/test_swiftmeta.py` |

The drive scripts move the real pointer and need the Accessibility and Screen Recording permissions for the terminal they run in. They use a test copy of Lilt, see [Build and run](../README.md#build-and-run). Build their helper apps first with `make fixtures`.
