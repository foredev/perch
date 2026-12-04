# UI verification tools

Unit tests cover pane geometry, but two Milestone 1 bugs were invisible to them:
a divider that tracked the pointer at half speed, and a layout that never
survived relaunch. Both needed the real app, driven and then measured.

Requires Screen Recording and Accessibility permission for the terminal.

```bash
# Window id, origin and size in points
swift scripts/ui/perchwin.swift

# Measure pane boundaries from a window capture, in points
read ID WX WY WW WH <<< "$(swift scripts/ui/perchwin.swift)"
screencapture -x -o -l "$ID" /tmp/perch.png
swift scripts/ui/measure.swift /tmp/perch.png

# Synthesise a divider drag: <screen x> <screen y> <dx>
swift scripts/ui/drag.swift 664 508 130
```

```bash
# Read the running app's UI through the accessibility API — roles, titles, values
swift scripts/ui/ax.swift dump

# Press a button or menu item by exact title
swift scripts/ui/ax.swift press "Connect"
swift scripts/ui/ax.swift find "Disconnect"

# Click at a screen point, with a hover pause first for hover-revealed controls
swift scripts/ui/click.swift 664 508
```

Activate the app before dumping (`osascript -e 'tell application "Perch Dev" to activate'`
for a `make app` build, `"Perch"` for the App Store one): an unfocused window often
exposes only the menu bar, which reads like a broken UI.

Both tools find Perch Dev (`dev.fore.perch.dev`) first and the App Store Perch
(`dev.fore.perch`) otherwise. When both are open, choose one with
`PERCH_BUNDLE_ID=dev.fore.perch swift scripts/ui/ax.swift dump` or
`swift scripts/ui/perchwin.swift Perch`.

`ax.swift` is usually the better tool: it needs no coordinates, reads the UI as text,
and keeps working when the display is asleep. It also tells you what assistive
technology can reach — a control that does not appear in `dump` is a control the
keyboard cannot reach either, which is how the hover-only connect button in
Milestone 2 was found. It matches only actionable roles and exact titles, because a
loose match will happily "press" a heading and report success.

Measure before dragging. Pane positions move as soon as they are resized, and a
drag aimed at a remembered coordinate silently hits empty space — which is
exactly how the half-speed bug stayed hidden for several attempts.
