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

Measure before dragging. Pane positions move as soon as they are resized, and a
drag aimed at a remembered coordinate silently hits empty space — which is
exactly how the half-speed bug stayed hidden for several attempts.
