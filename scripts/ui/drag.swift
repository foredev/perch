import CoreGraphics
import Foundation

// Synthesises a divider drag: mouse down at (x, y), move by dx in steps, then release.
let args = CommandLine.arguments
guard args.count == 4,
      let x = Double(args[1]), let y = Double(args[2]), let dx = Double(args[3]) else {
    FileHandle.standardError.write(Data("usage: drag.swift <x> <y> <dx>\n".utf8))
    exit(2)
}

func post(_ type: CGEventType, _ point: CGPoint) {
    CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?
        .post(tap: .cghidEventTap)
    usleep(25_000)
}

post(.mouseMoved, CGPoint(x: x, y: y))
post(.leftMouseDown, CGPoint(x: x, y: y))
let steps = 12
for step in 1...steps {
    post(.leftMouseDragged, CGPoint(x: x + dx * Double(step) / Double(steps), y: y))
}
post(.leftMouseUp, CGPoint(x: x + dx, y: y))
print("dragged from \(x) by \(dx)")
