import CoreGraphics
import Foundation

// Moves the pointer, waits for hover-revealed controls to appear, then clicks.
let args = CommandLine.arguments
guard args.count >= 3, let x = Double(args[1]), let y = Double(args[2]) else {
    FileHandle.standardError.write(Data("usage: click.swift <x> <y> [rightClick]\n".utf8)); exit(2)
}
let button: CGMouseButton = args.count > 3 && args[3] == "right" ? .right : .left
let down: CGEventType = button == .right ? .rightMouseDown : .leftMouseDown
let up: CGEventType = button == .right ? .rightMouseUp : .leftMouseUp

func post(_ type: CGEventType, _ point: CGPoint, _ b: CGMouseButton = .left) {
    CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: b)?
        .post(tap: .cghidEventTap)
}

let point = CGPoint(x: x, y: y)
post(.mouseMoved, point)
usleep(500_000)          // let SwiftUI reveal hover-only controls
post(down, point, button)
usleep(80_000)
post(up, point, button)
print("clicked \(x),\(y)")
