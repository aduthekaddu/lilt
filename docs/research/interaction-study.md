# How Alcove and Droppy handle the pointer, pages and drags

A second pass after using Lilt for real turned up three problems: the island opened when the pointer only passed by, horizontal two-finger swipes between pages felt bad, and holding a dragged file at the notch opened Mission Control. This note records how the two reference apps deal with the same things.

Evidence labels follow the [README](README.md): **V-static** is from the app bundle (Swift type metadata, strings, defaults keys), **V-dynamic** is from driving the running app, **Reported** is from the vendor's docs.

## Opening on hover

- **Alcove does not open on hover by default.** Hover acknowledges the pointer with a 16 × 6 pt grow about 60 ms after it arrives, and a click opens the island. **V-dynamic** (measured in the first pass).
- **Droppy's hover-to-open is optional.** "Auto-expand" with an "Expand delay" lives under Settings, General, Expanded notch, and can apply to the built-in display, external displays, or both. **Reported.** The test Mac has it off (`autoExpandShelf = 0`). **V-static** (defaults).
- **Droppy keeps the notch click-through at rest.** At the notch, the accessibility hit test reports the frontmost app's menu bar, not Droppy, so Droppy must notice clicks and hovers through global monitors. That is consistent with the 3 to 5 mW it spends while the pointer moves anywhere on screen. **V-dynamic.**
- Droppy's types include `hoverIntentTask`, `hoverStartDelay`, `HoverMinimumVisibleDuration` and `HoverReleaseHoldDuration`: it debounces hover in both directions. **V-static.**

What Lilt takes from this: hover acknowledges at once, opening needs the pointer to arrive and then rest, and an island that grows under a still pointer (a peek, a HUD) does not count as hover.

## Moving between pages

- **Droppy shows page buttons.** The open notch has Home, Tray and Widgets pages. Their buttons sit in a small pill below the notch. A two-finger swipe moves between pages only as the fallback when the buttons are hidden. **Reported**, and the pill is visible when the notch opens. **V-dynamic.**
- Droppy remembers the last page (`ExpandedSurfacePageMemory`). **V-static.**
- Its floating player's two-finger gestures follow the fingers and settle when released, rather than firing at a threshold. **Reported.**
- Alcove uses vertical swipes to open and close, and horizontal swipes to skip tracks. **V-static** (strings).

What Lilt takes from this: visible page buttons, vertical swipes kept for open and close, and page memory. At first it had no horizontal paging. Now two fingers move the pages, which follow them and settle when released ([Sliding between pages](../architecture.md#sliding-between-pages)).

## Dragging files

- **Shake to summon a tray at the pointer.** Start a drag anywhere, shake it, and Droppy's floating tray appears centred on the pointer about 0.1 s later. It fades in as "Drop files here" and settles into a 2 × 2 grid of drop targets: Drop, Transform, Droppy Cloud and AirDrop. **V-dynamic.** Shake sensitivity, an instant-appear mode, a hold-key alternative, auto-hide and multiple trays are settings. **Reported.**
- How the detection works: `DragMonitor` watches mouse drags with global and local event monitors, recognises a new drag session by the drag pasteboard's change count, checks that the payload is something it can hold, and counts direction reversals inside a short time window to decide that the user shook. It summons at most one tray per drag. **V-static** (field names: `dragStartChangeCount`, `dragHasSupportedPayload`, `directionChanges`, `jiggleTimeWindow`, `basketSummonedForCurrentDrag`).
- The floating tray reuses one parked panel instead of creating a window per summon, glides into place, grows upward near the bottom of the screen, auto-hides, and can bring back a tray closed by mistake (`FloatingBasketWindowController`, `LastClosedBasketRecoveryStore`). **V-static.**
- **Droppy guards against Mission Control during drags.** `MissionControlDragGuard` installs an event tap and pins the pointer position the system sees while a drag is over the notch, so the "drag to the top edge" gesture never fires. It needs the Accessibility permission. **V-static.** Lilt reproduced the problem without such a guard: a file held at the top edge for about 0.4 s opened Mission Control, and it stayed open after the drop. **V-dynamic.**

What Lilt takes from this: a shake-summoned tray at the pointer, built on mouse-drag monitors that cost nothing until a button is held, and a drop zone that opens before the drag reaches the top edge.
