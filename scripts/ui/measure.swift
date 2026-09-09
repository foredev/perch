import AppKit
import Foundation

// Scans one horizontal row of a captured window PNG and reports colour boundaries in
// window points, so pane widths are measured rather than assumed.
guard CommandLine.arguments.count >= 2,
      let image = NSImage(contentsOfFile: CommandLine.arguments[1]),
      let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    print("usage: measure.swift <window.png>"); exit(2)
}
let bitmap = NSBitmapImageRep(cgImage: cg)
// The capture is Retina: 2 pixels per window point.
let pixelsPerPoint = 2.0
let row = cg.height / 2

func luma(_ x: Int) -> Double {
    guard let c = bitmap.colorAt(x: x, y: row)?.usingColorSpace(.deviceRGB) else { return 0 }
    return 0.299 * Double(c.redComponent) + 0.587 * Double(c.greenComponent) + 0.114 * Double(c.blueComponent)
}

print("image \(cg.width)x\(cg.height) px -> \(Double(cg.width) / pixelsPerPoint) pt wide")
var previous = luma(0)
for x in 1..<cg.width {
    let current = luma(x)
    if abs(current - previous) > 0.010 {
        print(String(format: "  boundary at %.1f pt (luma %.3f -> %.3f)", Double(x) / pixelsPerPoint, previous, current))
    }
    previous = current
}
