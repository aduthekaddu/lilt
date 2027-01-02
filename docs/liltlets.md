# Liltlets

A Liltlet is a small program with a page of its own in the open island. It can be written in any language. It sends Lilt a card as JSON, Lilt draws it, and a press on the card goes back to the program.

Two come with Lilt, both off at first: **World Clock** shows the time in other cities and the best hour to reach all of them, and **Connection** shows each second how quickly the internet answers. Turn them on in Settings > Liltlets.

## Make one

```sh
lilt plugin new tea-time                     # or: --language python
lilt plugin check tea-time                   # runs it as Lilt would, and prints its card or what is wrong
lilt plugin add tea-time                     # puts it in Lilt; then switch it on in Settings
```

That makes a folder with two files: `liltlet.json`, which describes the Liltlet, and the program. The one that `new` writes counts glasses of water and works as it is.

To share one, share its folder. Somebody else drops the folder on Settings > Liltlets. Their Lilt shows what it may do and asks before it runs.

## How it runs

Lilt starts the program when its page comes on screen. It writes one line of JSON to the program's standard input for each event and reads cards, one on each line, from its standard output. What the program writes to its standard error is shown if it crashes.

| Lilt sends | When |
| --- | --- |
| `{"event":"open"}` | The page is on screen. Always the first line, and again each time the page comes back while the program still runs. |
| `{"event":"press","id":"…"}` | A button or a row with this `id` was pressed. |
| `{"event":"submit","id":"…","text":"…"}` | Something was typed into the input with this `id` and sent with Return. |
| `{"event":"close"}` | The page is closed. |

| The program answers | Meaning |
| --- | --- |
| `{"card":{…}}` | The whole card, in place of the one before it. Send one whenever something changes. |
| `{"refuse":"No such city"}` | What was typed last is wrong. The words, up to 60 letters, show in the input, and the typed text stays. |

Three seconds after `close`, or when its input ends, the program is told to stop (`SIGTERM`), and two seconds later it is made to. A program that writes its card and ends is fine too: its card stays, and Lilt starts it again for the next press.

Write each card as one line and flush it. In Python, `print(json.dumps(…), flush=True)`.

## liltlet.json

```json
{
    "lilt": 1,
    "id": "tea-time",
    "name": "Tea Time",
    "description": "Counts your cups",
    "author": "Ada",
    "version": "1.0",
    "symbol": "cup.and.saucer.fill",
    "accent": "#FFB36B",
    "run": ["tea-time", "--cups"],
    "access": { "internet": false, "folders": ["~/Notes"], "stays": false }
}
```

| Name | |
| --- | --- |
| `lilt` | The version of this format. `1`. |
| `id` | 1 to 40 small letters, digits and hyphens. |
| `name`, `description` | Up to 30 and 120 letters. A name that would pass for a part of Lilt or macOS is refused. |
| `author`, `version` | Optional. |
| `symbol` | An [SF Symbol](https://developer.apple.com/sf-symbols/). Optional, as is `accent`, a colour such as `#FFB36B`. |
| `run` | The program, in this folder, alone or with its arguments. Its first line can name what runs it, as in `#!/usr/bin/env python3`. |
| `access.internet` | It may use the internet, and may have links on its card. |
| `access.folders` | Up to five folders in the home folder that it may read, and not change. None that is hidden or in `~/Library`. |
| `access.stays` | It may go on after its page is closed while its card has `live`, and then shows on the closed island. |

Ask for as little as you can: everything in `access` is shown before somebody turns it on.

## The card

```json
{"card": {
    "title": "Three cups today", "subtitle": "The last one at 2:30", "value": "3",
    "body": [
        {"type": "gauges", "gauges": [{"label": "Caffeine", "value": 0.7, "text": "180 mg", "warns": true}]},
        {"type": "rows", "rows": [{"title": "Green", "value": "1", "symbol": "leaf.fill"}]},
        {"type": "buttons", "buttons": [{"title": "Add a cup", "id": "add", "style": "prominent"}]}
    ]
}}
```

`title` is needed. `subtitle`, `value` (the one large figure, up to 12 letters), `symbol` and `accent` are optional, and the last two take the place of the manifest's. `body` is a list of up to eight blocks. Two blocks that follow each other and have `"half": true` stand side by side.

| `type` | |
| --- | --- |
| `rows` | `rows`, 1 to 8: `title`, and optionally `detail`, `value` at the right, `symbol`, `accent`, `on` (true or false puts a mark in front, as in a list of things to do), a press (see below), and `action`, a button with a `symbol` that shows while the pointer is on the row. |
| `gauges` | `gauges`, 1 to 4 rings: `label`, `value` from 0 to 1, and optionally `text`, `accent` and `warns`, which turns a full one warm. |
| `chart` | `values`, 2 to 240 numbers as a line. Optionally `low` and `high` (the bottom and the top), `label`, `text` at the right, `marks` below (up to 7 words, spread from left to right), `marker` (0 to 1, a dot on the line) and `accent`. With `"moves": true` the values are the last ones measured, one more on each card, and the line flows to the left. |
| `buttons` | `buttons`, 1 to 4: `title`, a press, and optionally `symbol` and `style`: `normal`, `prominent` or `destructive`. |
| `input` | `id`, `placeholder`, and optionally `text`, what stands in it at first. |
| `text` | `lines`, 1 to 8. |

**A press** is one of `"id": "…"`, which is sent to the program, `"link": "https://…"`, which Lilt opens in the browser, and `"copy": "…"`, which Lilt copies. Lilt opens and copies only when somebody presses.

**On the closed island.** With `"stays": true` in the manifest a card can have `"live": {"symbol": "…", "text": "3m", "progress": 0.4}`. As long as the last card has it, the program goes on when its page is closed. `text` has up to 7 letters, and `progress` is a ring.

**How tall.** The island is as tall as the card, and a card may take up to 288 points: 42 for the heading, 12 above each block, and then 24 for a row, 32 for gauges, 26 for buttons, 28 for an input, 17 for a line of text, and 44 for a chart with 16 more for its label and 14 for its marks. Text at the very end takes 4 less. `lilt plugin check` says how tall yours is. Words that do not fit end in "…".

A name that Lilt does not know is passed over, and `lilt plugin check` tells you about it. A value that it cannot read is a mistake: the page says where it is, as in `card.body[0].rows[1].title: is missing`.

## What it can and cannot do

macOS keeps the program, and everything it starts, in a sandbox that refuses what is not named here.

- It can run tools that are installed: what came with macOS, and what is in `/usr/local` and `/opt/homebrew`. What those tools keep in `var`, such as a database, it cannot read.
- It can read its own folder, and not change it. It can write in one folder alone, `$LILT_DATA`, which is also its `$HOME`. A file there may have up to 50 MB.
- It cannot read your files, the clipboard, passwords or the screen, and it cannot start, control or ask anything of other apps or of a server on this Mac. It has none of the permissions you gave Lilt.
- Without `internet` it reaches nobody. With it, it also reaches other devices in the same network, and uses IPv4 alone.
- What it puts on a card is data. Lilt draws it in its own way, without letters that are invisible or turn the line around, and marks the page as a Liltlet's with a puzzle piece where there is room for one.

Lilt also keeps it from being a burden.

- It runs only while its page is on screen, apart from one that `stays`.
- A program gets a minute of processor time at each start, or ten minutes if it `stays`, and comes after the apps you use. It can have a few hundred others at work at most, and they end with it.
- Lilt reads at most 12 cards a second after the first 30. Who writes faster waits. Who goes on so for 8 seconds is stopped.
- No card within 8 seconds, or no answer to a press within 10, and it is stopped. After three failures in a row it starts only when you press Try Again.

Whatever goes wrong, only its own page says so. Everything else goes on as before.

The switch in Settings holds for the files as they were when you turned it on. If one of them changes, the Liltlet is off until you look at it again. Only `.git` and `.DS_Store` do not count, and the program cannot read them.

Two limits to know of: nothing bounds how much memory it uses or how many files it keeps, and one with both `internet` and `folders` can send away what it reads. Lilt says so before you turn it on.

## What it is told

| Variable | |
| --- | --- |
| `LILT_DATA` | The folder for its files. It stays between starts, and goes to the Trash with the Liltlet. |
| `LILT_LOCALE` | The language and region, such as `en_IN`. The sandbox hides the setting itself. |
| `LILT_HOURS` | `12` or `24`. |
| `LILT` | The version of this format. |
| `TZ`, `PATH`, `TMPDIR` | As usual. Nothing else of your environment gets through, such as a key in your shell's. |

## In Swift

The package's library `LiltletKit` has the card as types and does the reading and writing. The two that come with Lilt are made with it, in [`Liltlets/`](../Liltlets).

```swift
import LiltletKit

var cups = 0

Liltlet.run { event in
    if event == .press("add") { cups += 1 }
    Liltlet.show(LiltletCard(title: "\(cups) cups", body: [.buttons([LiltletButton("Add a cup", id: "add", style: .prominent)])]))
}
```

```swift
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TeaTime",
    platforms: [.macOS(.v14)],
    dependencies: [.package(url: "https://github.com/aduthekaddu/lilt", branch: "main")],
    targets: [.executableTarget(name: "tea-time", dependencies: [.product(name: "LiltletKit", package: "lilt")])]
)
```

Build it with `swift build -c release` and put `.build/release/tea-time` in a folder with its `liltlet.json`. The folder that you give to Lilt has the program and not its source: it may have up to 400 files and 20 MB, and no links.
