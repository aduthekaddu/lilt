# Lilt

*A little motion. A lot of magic.*

Lilt turns the MacBook notch into a Dynamic Island. Music, timers, charging, volume and anything your scripts send appear live beside the notch, and the island opens into a full view when you hover or click. It is a native Swift app (AppKit and SwiftUI), it is open source, and at rest it uses no measurable energy: 0.003 mW and about one wakeup a minute.

## What it does

- **One shape, a few springs.** A single silhouette morphs between rest, live activity, peek, HUD and open, using a handful of named springs. You can interrupt any transition mid-flight and it keeps its momentum. What you see in the small island (artwork, bars, a timer's ring and time, an activity's symbol) travels into its place in the large one on the same spring as the shape; everything else fades lightly, so the island is never empty or smeared mid-change. A new track's cover turns over to the next one.
- **Three at once.** The first activity has the wings. The second is in a small round bubble on the right, the third in one on the left. Hover or click a bubble to open that one's page. The left bubble can be turned off in Settings > Island.
- **Two side by side.** Press `Command-D`, or the split button in the header, and the open island shows the two first activities next to each other with their controls. Click a name to go to its page. Settings > Island can make this the page the island opens on.
- **Tear it off.** Hold the music, a timer, an agent or a script's activity in the notch and pull. The notch stretches with your hand until the piece comes loose and floats over your windows, on every Space.
  - It keeps to edges and corners, stays there across restarts and never takes the keyboard. Throw it back at the notch, or drop it there, and it goes back in. Let go too soon and it never left.
  - Double-click or pinch for its three sizes: a small disc, a card, and a large one with the whole cover, a dial or all that an agent does. Resting the pointer on a disc opens its card for a moment.
  - An agent that asks opens its piece to the full size, and only there can you answer. To write to an agent, put it back in the notch.
  - Without dragging: `Command-T` in the open island lets its activity float, `Shift-Command-T` puts everything back. Both are in the menus of a right click too.
- **Screenshots and screen sharing.** In **Settings > Island**, choose what others see in pictures and calls. By default they see Lilt as it is. Choose **No Lilt** to hide the island, the tray and all floating pieces. **Lilt without private things** hides the whole island while it shows an agent, a clip or note, a calendar event, a script or question, the quick line, the open shelf or work on a file. It also hides the file tray and each private floating piece. Music, timers and their pieces stay visible. Both choices hide tooltips, menus and Quick Look, and leave Settings visible. Each Mac keeps its own choice. On macOS 27.3, `screencapture` and ScreenCaptureKit, which current apps use to record and share the screen, leave Lilt out. Programs that use the older CGDisplayStream or AVCaptureScreenInput, such as `ffmpeg`, still see it, so try your app once before you rely on it.
- **Hover, click, or pin open.** Rest the pointer on the notch to open it, or click. The island acknowledges the pointer at once and ignores brief exits. Pin the open island with the header pin button, `Command-P`, or `lilt pin` to keep it open while you work in other apps; press Escape or unpin to close it. Resting on the notch, or running `lilt open` or `lilt toggle`, leaves typing in the app in front.
- **It gives way.** Pull the closed island down with two fingers and it stretches with them, then opens. Let go too soon and it springs back. Push the open island up to close it.
- **Pages under your fingers.** Swipe sideways with two fingers over the open island to go to the next page, press `[` and `]` from the keyboard, or use the page buttons beside the notch. Swipe sideways on the closed music wings to skip tracks. On the agents' page, swipe up or down to go from agent to agent. You can turn both swipes off in Settings.
- **VoiceOver.** While VoiceOver is on, the island takes the keyboard however you open it, so the VoiceOver cursor can go into it. Closing it gives the keyboard back. Record a keyboard shortcut in Settings > Shortcuts to open and close the island from any app without the pointer.
- **Out of your way.** Choose a key in Settings > Island, and the closed notch hides while you hold it, so you can click what is under it. A second setting makes the island wait longer when the pointer was thrown to the top of the screen, on its way to a browser tab. Dragging a tab or a link past the notch opens nothing; dragging a file opens the shelf.
- **Now Playing.** Artwork and moving bars in the wings; a full player with hover-expanding scrubber and live timestamp preview, play, pause, skip, and click-artwork-to-open-app when open. A new track peeks briefly with its cover. Swipe up on a peek, or press its close button, to send it away; the music plays on. Right-click the island to never show the app that is playing, such as a browser. In Settings > Now Playing you can take it back, and choose how long a paused track stays. It stays longer while another tab of the same Chrome-like browser still plays.
- **Bars that follow the music** (opt-in, macOS 14.2). Set Settings > Now Playing > Visualizer to Live: the first bar jumps with the kick and the bass, the middle two with voices and guitars, the last with cymbals, in time with what you hear. In a silence they lie still, and on pause Lilt stops listening. macOS asks once whether Lilt may hear other apps, and shows its purple dot while it does.
- **Lyrics** (opt-in). The button beside the play controls opens a drawer with the words. A light runs through the line that is sung, in the time the singer takes for it, and word by word where the file has the words' own times. The other lines are out of focus and move up one after the other, three dots fill while nobody sings, and the colours of the cover drift behind it all. Scroll to read ahead, and click a line to go there. With Reduce Motion nothing moves, blurs or drifts. The words come from [lrclib.net](https://lrclib.net), and Lilt asks before it looks anything up there.
- **Coding agents.** See what Claude Code, Codex, OpenCode, Copilot CLI, Gemini CLI, Antigravity and Cursor do, and answer Claude Code, Codex and OpenCode from the notch.
  - Every tool call draws one bar beside the notch. The colour is the kind of work, the height is how much it did, and red is a call that failed.
  - The open page shows the last thing that happened: a change with its line numbers in the colours of an editor, a command with the end of its output, or the agent's words. Below it are the lines and files it changed and how far its to-do list is; press either one to see all of it. The page also names the model, and shows how full its memory is and what is left of your plan.
  - Press a changed file, or the arrow at the corner of a change, to open it in your editor: the one the agent runs in, or the one you have open. VS Code, Cursor, Windsurf, Zed and Xcode open it at the line. The same corner copies a command or the agent's answer.
  - **Talk to Claude Code and Codex from the notch.** Press the speech bubble, or open the page with your shortcut and just type. While the agent works, it hears you with its next step and does not stop. You can take your words back until then. When it asks to do something, your words are the no and what to do instead, or your own answer to its question. For half an hour after Claude's turn, your words start the next one.
  - **Comment on a line.** Press a line of a change and say what is wrong with it. The agent gets your words with the file, the line and its text.
  - Allow a command, allow it from now on, or deny it. Start a plan or send the agent back to it. Pick answers to its questions. The keys `1`, `2` and `3` press the buttons on an island you opened with a click or the shortcut. Lilt points out commands that are hard to take back, such as `rm -rf`, and offers no "Always" for them.
  - You see all of a request before you allow it, and what **Always** would cover. A short one has its buttons on the pop-up. A longer one opens on the page, where it scrolls. Lilt points out a change to a file outside the project's folder, also through a link, and writes out hidden characters. It leaves a request larger than 60 KB, or a question of more than four lines, to the agent's own window. A tool that only Claude's own window can allow, such as access to your apps for computer use, has **Deny** and a button that goes to that window.
  - With several agents, swipe up or down over the page, or click a face beside it, to see the next one. An agent that asks for something comes to the front by itself, but not in place of one whose question you are reading. A swipe up over the agent's name closes the island, and so does one anywhere on the page when only one agent runs.
  - **Hear a turn.** When a turn is over, press the play button beside its bars and it plays as a short piece for piano and strings, while Pip hops from bar to bar. Every call is one note: a taller bar sings higher, a long wait is a held breath, a failed call leans on the next one until something works, and a turn that ends well comes home. The piano is the agent and the strings are its helpers. An hour of work becomes about twenty seconds. The tune holds no names, words or files of the work. It plays only when you ask, stops when an agent asks you something, and your music waits until it is over. Settings > Island can also end every turn with its last bars in place of the chime, as long as no music plays.
  - One press goes to the agent's own window: the tab in Terminal and iTerm, the pane in tmux, the project's window in an editor. While a request waits, the arrow beside it hands the request over to that window, so you can answer there.
  - Connect an agent in Settings > AI Agents or with `lilt agent install`. See [Coding agents](#coding-agents).
- **Pip.** A music note with a face lives in the island. Pip follows the pointer, dances to your music, watches your agents work, swallows files you drop, sleeps when nothing happens and minds being poked too often. Pick one of six colours in Settings > Companion, or turn Pip off.
- **Sounds.** Short, quiet sounds go with the island as it opens, and tell you that a timer or an agent is done or that an agent asks. Lilt computes them, and the tunes of your agents too, so no audio files ship with it. Settings > Island turns them off. Put your own `.wav`, `.caf`, `.aiff`, `.m4a` or `.mp3` files into `~/Library/Application Support/Lilt/Sounds/` to replace them.
- **Timers, Focus Studio and Stay Awake.** Start quick timers (5, 10, 25 minutes), type your own with "+" (`45m`, `15 min tea`, `tea 1h30m`), start a 25-minute focus session with 5-minute breaks and a longer fourth one, or keep the display awake (Stay Awake, or `lilt awake [duration|indefinite|off]`). Two timers of the same length are numbered ("5 min", "5 min 2"), a click on a timer's name renames it, and Undo brings back a timer you stopped, for six seconds, with the end it had. Timers keep counting when Lilt quits, crashes or restarts.
- **A line for everything.** Click *Type anything* on Home, press `Command-K` in the open island, or give the line a shortcut of its own in Settings > Quick Line. The answer stands right after your words while you type, and `Return` takes it. Nothing leaves your Mac.
  - Work out sums (`18% of 240`, `1,299 - 15%`, `15% tip on 80`), convert units (`5 km in miles`, `72F in C`, `16px to rem`), compare clocks (`3pm in Tokyo`, `9am PT to IST`) and count days (`days until 25 dec`). Lilt reads 1,234.5 and 1.234,5 alike, and shows how it read the line.
  - Start a timer (`15m tea`, `ship v2 at 5pm`), a focus session (`focus 50 min`) or Stay Awake (`awake until 6pm`), pause or stop a timer by its name, add to your note (`note call the bank`), and open apps, files on the shelf and pages of the island.
  - Keep text under a short name (`snippet sig: Best, Ada`), then type the name to copy it. Settings > Quick Line also takes your own shell commands. One runs only when you press `Return` on its whole name, and never from pasted text. While it runs, the island and the line can stop it. What it writes can be copied when it is done, and is shown only if you turn that on for it.
  - `Tab` finishes a word and goes to the next meaning. `=` closes a sum and goes on from its answer. The up arrow brings back the last answers. `Option-Return` copies an answer with its unit. What the line did can be undone.
- **Clipboard history and notes.** What you copied stands in the open island as cards (`lilt clipboard`): a colour fills its card, a picture too, a link leads with its site. A click copies it again. Point at a card to pin it, delete it or add it to the queue, which "Copy next" then goes through in order. Search with Return to copy the first match. Notes, beside the history, is one page of text that is saved as you type, up to 50,000 characters. A clip longer than 200,000 characters is not kept. Concealed, transient and password-manager pasteboard items are skipped automatically, and local files use `0600` permissions.
- **Battery moments.** Plugged in, unplugged, low, critical, full and Low Power Mode each peek once.
- **Volume and brightness HUDs** in the island; optionally in place of the system's (needs Accessibility). Pressing past 100 % or 0 % stretches the bar.
- **Mixer.** A page with every app that plays (macOS 14.2). Turn one down, or mute it, and the others and the Mac's own volume stay as they are; each slider has the colour of its app, and a light in it moves with the sound. It lasts until the app quits. On top are the Mac's volume and the output, to switch to your headphones from there. When Lilt quits, every app is as loud again as it was.
- **Vitals.** A page that shows how busy the processor, the graphics, memory and the network are, each with its last minute, and the three apps that use the most. Click the CPU or Memory meter to rank the apps by it, and an app to go to it. Below are the watts the Mac draws, the battery's health and cycles, and the heat. Lilt measures once a second while you look at the page, and not at all otherwise. When the Mac gets so hot that macOS slows it down, the island says so.
- **Drives.** A USB stick or external disk peeks as it connects, with its free space and an Eject button; the island says when it is safe to remove, or why it could not be ejected.
- **Audio output.** Switching to AirPods, a display or speakers peeks with the device's name. The player has an output picker.
- **Upcoming events** (opt-in). Ten minutes before a meeting the island counts down to it in the calendar's colour, with a Join button for Zoom, Google Meet, Teams, Webex and FaceTime links.
- **A shelf for files and clipboard drops.** Drag files towards the notch or press `Command-V` in the open island. Lilt keeps copied images as PNGs, web links as `.webloc` files and formatted text as RTF. Plain notes keep their spacing and take their name from the first words.
  - **Remove Background.** Right-click a picture and its people, animals and things come off their background, as a new PNG beside the original. Drag it out of the island, copy it, or undo it.
  - **Copy Text or Code.** Right-click a picture or a PDF to copy the words in it, scans and tall screenshots included. A QR code with a web address shows the address and a button to open it, a Wi-Fi code has one that copies its password. For a part of the screen, press `Control-Shift-Command-4`, then right-click the picture in the clipboard history.
  - **Make Smaller.** Right-click a video or a sound to get a copy that is quick to send. Transform also has **Fit in 25 MB** and **Fit in 8 MB**, for mail and Discord, and **Save the Sound**. The notch shows how far it is.
  - **Any size by hand.** When a video is done, its progress bar turns into a slider. Drag it, read the size and the picture that is left, and let go: the copy is made again in that size. With the keyboard, `Tab` goes on to it after the buttons, left and right move it, and Return makes the copy. The sizes that mail and chats take, such as 10 or 25 MB, are easy to hit.
  - **Make a GIF** of a video, up to its first 15 seconds. It plays in the notch when it is done.
  - **Transform** has the rest: optimize images, convert PNG/JPEG, strip EXIF metadata, combine images or PDFs into one PDF, split a PDF into pages, zip or extract archives.
  - Everything is done on the Mac and offline. Originals are never changed. What takes long shows in the notch and can be stopped, which leaves nothing behind.
  - Command-click files to add or remove them from a selection. Shift-click to select a range. Drag a selected file to take the group, or drag **All** to take every available file. Click empty shelf space to clear the selection.
  - Open the island by click or shortcut. Use the arrows to focus a file, Space to preview it and Return to open it. Command-A selects all, Command-C copies files and Delete removes them from the shelf. Escape clears the selection first, then closes the island.
  - The shelf remembers files across launches and follows files you move or rename. Missing files stay dimmed until they return. Undo brings back removed files for six seconds. Originals stay where they are. Lilt deletes its own clipboard captures when Undo expires, so drag those out before removing them.
- **A tray anywhere.** Shake a file drag and a tray appears at the pointer: drop on Keep (the shelf), AirDrop, Mail, or one of the actions that fit the files, such as Cut Out and Copy Text for pictures, or Smaller and GIF for videos. If shaking is hard, choose a key in Settings > Island and hold it while you drag.
- **Live activities from anywhere.** Any script can show progress, a countdown or a status with the bundled `lilt` command. Lilt never loads their code, and it checks and rate-limits every request.
- **Questions and commands from scripts.** `lilt ask "Deploy?" --button Yes --button No` asks in the notch and hands the pressed button back to the script. `lilt run -- make test` shows a running command, then whether it worked and how long it took.
- **Your own arrangement.** Settings > Toolbox lists every part of Lilt. Turn off what you don't use: nothing of it runs until you turn it on again. Drag the pages into your order, hide the ones that need no button in the header, and choose the tools on Home. A preview of the open island follows along. On the island itself, hold a page's button for a moment and drag it to its new place.
- **Settings you can find.** Type in the search (`Command-F`) and go straight to a control, also by another word for it or with a slip of a letter. `Command-[` and `Command-]`, or the side buttons of a mouse, go back and forward. Settings > Backup lists what you changed, takes any of it back, and saves every setting in one readable file for another Mac.
- **Shortcuts for single pages.** In Settings > Shortcuts, give Now Playing, your agents, the shelf, the clipboard, your notes, Vitals and Stay Awake keys that work in every app. The same keys close the island again. When keys clash, Lilt says with what: another of its own, macOS or another app.
- **Settings that take effect at once.** Five kinds of motion (Gentle, Balanced, Snappy, Lively, Playful) with a preview you can click. Settings > General shows how much memory and CPU Lilt uses while the window is open.
- **Appearance.** A black or (on macOS 26 and later) Liquid Glass open island, optional activity-tinted ambient rim glow, an optional line along the closed island that shows how far a song or a timer has come, an accent that follows the artwork or a colour you pick, three open sizes, and keyboard shortcuts of your choice (no permission needed).

## Install

Needs macOS 14 or later on Apple silicon. The app is arm64 only. Lilt is designed for MacBooks with a notch. It was tested on macOS 27 on a MacBook Air with a notch.

Lilt ships as a zip on the repository's [GitHub Releases](https://github.com/aduthekaddu/lilt/releases) page. Open the zip to get `Lilt.app`, then move it to `/Applications`.

Lilt is signed with a certificate of its own and not notarized, because there is no paid Apple Developer account. macOS blocks Lilt the first time you open it.

Open System Settings > Privacy & Security. Find the message about Lilt. Click Open Anyway, then confirm.

Or run this in Terminal, then open Lilt normally:

```sh
xattr -dr com.apple.quarantine /Applications/Lilt.app
```

The first time Lilt opens, the island comes out and shows what to do in two or three short steps: rest the pointer on it, drop a file on it and, if you have set a keyboard shortcut, press it. Skip ends that at once, and it leaves by itself if you do nothing.

Opened from Downloads or the Desktop, or from the temporary folder where macOS runs a downloaded app that was never moved in Finder, Lilt asks once in the island to be moved to Applications. The link to the `lilt` command points at the place Lilt runs from, so it stops working when Lilt goes from there, and "Open Lilt at login" may too. Lilt never moves itself.

After launch Lilt lives in the menu bar. Right-click the island for Settings. Settings > Automation shows the line that links the `lilt` command onto your `PATH`.

To uninstall, disconnect your coding agents in Settings > AI Agents and turn off the Open Lilt at login switch in Settings > General. Quit Lilt from its menu bar item, then delete `Lilt.app`. If Lilt is still listed in System Settings > General > Login Items after `Lilt.app` is gone, remove it there. If you linked the command, remove `/usr/local/bin/lilt`.

Deleting the app leaves its files on your Mac, and with them what you copied and wrote. Once Lilt has quit, delete these too:

- `~/Library/Application Support/Lilt` holds the text of your clipboard history (`clipboard-history.json`), your note (`scratchpad.txt`), the snippets, commands and recent answers of the line (`quick-line.json`), your own sounds (`Sounds`) and copies of your agents' settings (`Backups`).
- `~/Library/Caches/dev.lilt.Lilt` holds the pictures of your clipboard history, what you pasted on the shelf, and lyrics. Take out what you want to keep first.
- `~/Library/Application Support/dev.lilt.Lilt` holds one empty lock file.
- The `dev.lilt.Lilt` defaults domain holds your settings, your timers and the list of files on the shelf. `defaults delete dev.lilt.Lilt` removes them.

There is no auto-update. Download the new zip from [Releases](https://github.com/aduthekaddu/lilt/releases). Quit Lilt and replace the old `Lilt.app`; settings and the shelf stay. Releases from 1.2.0-rc.5 on are all signed with the same certificate, so macOS should keep the permissions you gave Lilt.

Coming from 1.2.0-rc.4 or older, macOS treats the new version as a new app, one last time. If you use them, allow Accessibility again for the volume and brightness keys, and turn Upcoming events on again.

## Build and run

Needs macOS 14 or later and Swift 6 (the Command Line Tools are enough; Xcode is not required).

```sh
make check   # unit tests and a release build
make app     # build/Lilt.app, signed ad hoc or with LILT_SIGN_IDENTITY
make run     # build and open it
```

Lilt lives in the menu bar. Right-click the island for settings.

macOS ties a permission such as Accessibility to an app's signature, and an ad hoc signature changes with every build. To keep the permissions from build to build, set `LILT_SIGN_IDENTITY` to the name of a code signing certificate of yours, and `LILT_SIGN_KEYCHAIN` if it is in a keychain of its own. `make release` is for Lilt's own releases: it stops when the app is not signed with their certificate.

What the tests cover, on your Mac and on GitHub, and what needs a person: [docs/testing.md](docs/testing.md).

For the drive scripts, build a test copy with `LILT_BUNDLE_ID=dev.lilt.drive make app`. Pass its path before the output directory. The scripts read the bundle ID from the app and refuse the installed ID, `dev.lilt.Lilt`. Enable `LiltDebugInterface` in the test copy's domain for drives that need it.

### The `lilt` command

```sh
lilt activity start build --title "Building" --symbol hammer.fill --progress 0.3
lilt activity update build --title "Building" --symbol hammer.fill --progress 0.8 --subtitle "Linking"
lilt activity end build
lilt timer 25m Focus
lilt timer list              # id, time left, state and label; --json for scripts
lilt timer cancel timer.1
lilt open | close | toggle | pin [on|off] | clipboard | settings
lilt awake [duration|indefinite|off]
lilt capture-hide on         # hide all of Lilt's panels in pictures and calls
lilt capture-hide private    # hide panels that show private things
lilt capture-hide off        # show Lilt as it is
lilt ask "Deploy to production?" --button Deploy --button "Not now" --timeout 10m && ./deploy
lilt run -- make test
lilt agent install claude    # connect a coding agent; `all` connects every one on this Mac
lilt agent status            # which agents are connected
lilt agent restore claude    # put its settings file back as it was before
lilt doctor                  # what works and what does not: the island, Now Playing, permissions, agents
lilt hook --agent my-script  # report from your own script, as JSON on the standard input
lilt version
```

When Lilt shows no activity with that id (a typo, one that expired, or one you closed on the island), `lilt activity update` starts it and `lilt activity end` has nothing to do. Both say so on stderr and exit 0.

It ships inside the app at `Lilt.app/Contents/Helpers/lilt`; link it onto your `PATH` to use it from anywhere. An update replaces the whole activity, so repeat every option you want to keep. The command checks every option before sending. Ids and symbols have fixed character sets, and a symbol macOS does not have is replaced with a default and a warning. Progress runs from 0 to 1, and countdowns and expiries run from 1 second to 24 hours.

Lilt answers each request, so the exit status can be trusted. `lilt ask` and `lilt run` have statuses of their own, below; for the others:

| Status | Meaning |
| --- | --- |
| 0 | Lilt took the request. The island may still be hidden, for example behind a full-screen app. |
| 1 | Lilt is not running, or it refused the request. The reason is on stderr. |
| 2 | The command is wrong. Nothing was sent. |

If no answer comes within a second, because Lilt is busy or older than the command, the command exits 0: the request was sent, but nothing confirms it. `lilt timer list`, `lilt timer cancel`, `lilt doctor` and `lilt state` need the answer and fail without one. A command for a part that is off in Settings > Toolbox, such as `lilt timer` without the timers, is refused; with Scripts off Lilt does not listen to scripts at all, so `lilt activity` does nothing and `lilt ask` fails. Lilt shows up to 16 activities from scripts and 8 timers at once and refuses further ones until one ends. The command finds Lilt by its executable name, `Lilt`.

#### `lilt doctor`: what works and what does not

`lilt doctor` asks Lilt about each of its parts and prints one line for each. It exits with 1 when something that is turned on does not work, and `--json` prints the same for scripts.

```
Lilt 1.2.0 (3), process 4711
ok       island         Shown at the notch of Built-in Retina Display.
ok       now playing    The media helper answers.
failed   accessibility  Not granted, so macOS shows its own volume and brightness display. Allow Lilt in System Settings > Privacy & Security > Accessibility.
off      calendar       Upcoming events are turned off.
ok       agents         Listening. Connected: Claude Code.
```

#### `lilt ask`: a question with buttons

`lilt ask` shows a question in the notch, waits, and prints the label of the button that is pressed.

```sh
lilt ask "Deploy to production?" --button Yes --button No
lilt ask "Tests are done" --subtitle "All 214 passed" --symbol checkmark.circle.fill
case $(lilt ask "Which one?" --button Staging --button Production) in …
```

It takes one to three `--button` labels of up to 24 characters, and shows one button, OK, without any. With three buttons, labels longer than about 14 characters may be cut. `--subtitle`, `--symbol` and `--accent` work as for an activity. `--timeout` takes a duration from 1 second to 24 hours; without it the question waits as long as it takes.

| Status | Meaning |
| --- | --- |
| 0 | The first button was pressed. |
| 1 | Another button was pressed. |
| 2 | The command is wrong. Nothing was asked. |
| 3 | There is no answer: the question was closed, the time ran out, or Lilt quit, is not running or refused the question. The reason is on stderr. |

So `lilt ask … && ./deploy` runs the second command only after the first button.

The question stays below the notch until it is answered. Swipe up or press the x beside it to put it away: it stays in the wings, and its page has the same buttons. The x on that page closes it without an answer. In an island opened with a click or the keyboard shortcut, Tab and the arrow keys move between the buttons and Return or Space presses one. If the asking command is stopped, the question goes too. Up to 8 questions can wait at once; the next one shows when the one before it is answered or put away. While the island is hidden, for example behind a full-screen app, a question waits and shows afterwards.

This is a convenience, not a security check. Any program that runs as the same user can show such a question or send an answer, so do not guard anything with it that such a program must not do.

#### `lilt run`: a command and its result

`lilt run -- <command> [arguments]` shows a command while it runs, and then whether it worked and how long it took.

```sh
lilt run -- make test
lilt run --title "Nightly backup" --symbol externaldrive -- ./backup.sh /Volumes/Backup
```

The title is the command's name unless `--title` gives another. The command runs as if `lilt run --` were not there: same input and output, same terminal, same signals (Ctrl-C once stops it), and its own exit status, which a shell reports as 128 plus the number when a signal ended it. If it cannot be started, the status is 127 (not found) or 126 (anything else), and 2 if the `lilt` command itself is wrong. No shell reads the arguments, so for a pipe or `&&` write `lilt run -- sh -c 'make && make install'`. If Lilt is not running, the command runs all the same, with one warning on stderr.

#### `lilt state`

`lilt state` prints what the island shows as JSON. It is for developing Lilt and works only with Lilt's diagnostics turned on: run `defaults write dev.lilt.Lilt LiltDebugInterface -bool true`, then quit and reopen Lilt.

### Coding agents

Connect an agent on the page Settings > AI Agents, or in Terminal:

```sh
lilt agent install claude    # or codex, opencode, copilot, gemini, agy, cursor, all
lilt agent status
lilt agent install claude --dry-run   # shows the change and makes none
lilt agent restore claude    # puts the file back as it was
lilt agent uninstall claude
```

Connecting adds Lilt's hooks to the agent's own settings file and leaves every other line of it as it is. Settings shows you the change before it is made. Disconnecting takes the hooks out again. Start the agent again afterwards.

Before each change Lilt keeps a copy of the file in `~/Library/Application Support/Lilt/Backups`, which only you can read. **Undo** in Settings and `lilt agent restore` put it back. If you or the agent have changed the file since, Lilt first shows what you would lose. The clock beside an agent in Settings lists its copies: the first one, from before Lilt changed the file at all, the four newest, and the one that **Undo** puts back. Lilt leaves a file alone when it is read-only, is not plain JSON (with comments, for example) or changes while you look.

Two agents need one more step:

- **Codex** asks you to review new hooks the next time it starts. Lilt hears from Codex once you trust them.
- **OpenCode** 2 or later keeps a service running. If OpenCode is open, run `opencode reload` once.

| Agent | Shows its work | Takes your answers |
| --- | --- | --- |
| Claude Code, Codex, OpenCode | yes | yes |
| Copilot CLI, Gemini CLI, Antigravity, Cursor | yes | no, it asks in its own window |

An agent never depends on Lilt. If Lilt is not running, quits, or does not understand a request, the agent asks in its own window. An answer you give there takes the request off the island. A press in the first half second after new buttons appear does not count, so a double click cannot answer the next request.

The hooks talk to Lilt through a Unix socket in `~/Library/Application Support/Lilt`. Only your own user account can open it. Nothing leaves your Mac.

Claude Code tells how full its memory is, and what is left of your plan, only to its status line. "Show Claude's plan limits and memory" in Settings puts Lilt in front of your status line, which then looks the same as before.

Your own script can take part. Send one line of JSON for each event:

```sh
echo '{"event": "pretooluse", "tool_name": "Bash", "tool_input": {"command": "make"}}' | lilt hook --agent "My script"
```

The event is one of `prompt`, `pretooluse`, `posttooluse`, `notification`, `stop`, `error` and `sessionend`. Add `session_id` if several run at once.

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

Where Lilt is not ahead yet: Alcove reacts to a track change a little faster, and its music visualizer costs WindowServer less (Lilt +2.3 points of WindowServer CPU when its bars ran at 15 fps, Alcove +1.5, Droppy +2.4; at today's 24 fps Lilt was not measured). Full method and numbers: [docs/performance.md](docs/performance.md).

## How it is built

- `Sources/LiltCore`: the island as data. A pure reducer turns events (pointer, clicks, activities, HUDs, timers) into state and effects; timers are effects with tokens, so a stale timer can never fire into a new state. Layout and springs are pure functions. Everything here is unit-tested, including randomized event storms.
- `Sources/Lilt`: the AppKit and SwiftUI shell. One fixed, non-activating panel per island; the window server's per-pixel hit testing passes clicks through clear pixels, and a tracking area on the island's own pixels replaces global mouse-move monitors. File drags are followed through global monitors on the left button only, so moving the pointer never wakes Lilt.
- `Sources/LiltMediaBridge`: reads Now Playing through MediaRemote. macOS only answers callers whose bundle ID starts with `com.apple.`, so the bridge is a separate helper with such an ID, streaming JSON lines to the app.
- `Sources/lilt-cli`: the `lilt` command.

Design notes: [docs/architecture.md](docs/architecture.md). Research on Alcove and Droppy, with evidence labels: [docs/research/](docs/research/README.md).

## Permissions

Lilt sends nothing over the network unless you allow lyrics. Then it sends a song's title, artist, album and length to lrclib.net, only while the lyrics drawer is open, and keeps the answer on your Mac. Settings > Now Playing turns it off again.

Lilt asks for none at launch. Upcoming events asks for calendar access when you turn it on. "Replace the system volume and brightness HUD" asks for Accessibility when you turn it on; macOS 27 calls that Device Control and Data Access, and macOS 27.3 System & App Protection Override. The button that goes to a coding agent's tab asks once for permission to control Terminal or iTerm. Without it, Lilt brings the app in front and you pick the tab. Live bars, and turning an app down in the mixer, need "System Audio Recording Only" (under Screen & System Audio Recording), and macOS asks when you first use one of them. Lilt reads the sound in memory to draw and to play it, and keeps nothing. Muting an app needs no permission. No other feature needs Accessibility, Screen Recording, Calendar or Bluetooth, and nothing in Lilt uses the microphone; drives and audio output come from system notifications that need no permission. Without the replacement, the volume and brightness HUDs observe changes rather than intercepting keys, so the system's own HUD appears as well. With it, Lilt answers those keys itself and only its HUD appears; Lilt asks macOS to prompt for the permission and never changes the setting itself.

## Known issues

- Holding a dragged file at the very top edge of the screen makes macOS open Mission Control within half a second, and it stays open after the drop. The drop zone now opens while a drag is still about 140 pt from it, so files can be dropped there before they reach the edge; only a drag held at the edge itself, or one made with "Open the shelf when a drag comes near the notch" turned off, still opens Mission Control. Preventing it outright needs an event tap and the Accessibility permission.

## Roadmap

- Focus and Bluetooth device activities.
- Lock Screen presence.
- Multiple displays: an island on each.

## License

Lilt is open source under the [Apache License, Version 2.0](LICENSE).
