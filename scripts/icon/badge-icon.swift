import AppKit
import CoreGraphics
import Foundation

// Stamps a "DEV" badge on an icon PNG, so Perch Dev (dev.fore.perch.dev) can be told
// apart from the App Store Perch at a glance in the Dock, Finder and the app switcher.
//
// Usage: swift scripts/icon/badge-icon.swift <input.png> <output.png>
//
// The badge is an orange capsule with bold white "DEV" in the lower right corner, sized
// relative to the image so it reads the same at every size. Below 32 px the text is a
// smudge, so a 16 px icon gets the capsule alone, which still marks the build.

let arguments = CommandLine.arguments
guard arguments.count == 3 else {
    print("usage: badge-icon.swift <input.png> <output.png>")
    exit(2)
}
let inputPath = arguments[1]
let outputPath = arguments[2]

guard let image = NSImage(contentsOfFile: inputPath),
      let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
else {
    print("could not read \(inputPath)")
    exit(1)
}

let width = source.width
let height = source.height
let side = CGFloat(min(width, height))
let rgb = CGColorSpace(name: CGColorSpace.sRGB)!

guard let canvas = CGContext(
    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
    space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else { exit(1) }
canvas.interpolationQuality = .high
canvas.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))

// Proportions of the icon side. The icon's plate is inset 84/1024 from each edge, so the
// capsule sits on the plate's lower right corner and hangs slightly past it, the way
// macOS draws its own badges.
// Small sizes get a larger capsule, so the letters keep enough pixels to read.
let showsText = side >= 32
let small = side <= 64
let capsuleWidth = side * (!showsText ? 0.42 : small ? 0.64 : 0.50)
let capsuleHeight = side * (!showsText ? 0.30 : small ? 0.31 : 0.24)
let edge = side * (small ? 0.02 : 0.04)
let capsule = CGRect(
    x: CGFloat(width) - edge - capsuleWidth,
    y: edge,
    width: capsuleWidth,
    height: capsuleHeight
)
let radius = capsuleHeight / 2

// A dark rim keeps the capsule apart from both the dark plate and a light Dock.
let rim = max(1, side * 0.012)
canvas.saveGState()
canvas.setShadow(offset: CGSize(width: 0, height: -side * 0.006), blur: side * 0.02,
                 color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.45))
canvas.addPath(CGPath(roundedRect: capsule, cornerWidth: radius, cornerHeight: radius, transform: nil))
canvas.setFillColor(CGColor(srgbRed: 0.10, green: 0.07, blue: 0.03, alpha: 1))
canvas.fillPath()
canvas.restoreGState()

let fill = capsule.insetBy(dx: rim, dy: rim)
let fillRadius = fill.height / 2
canvas.saveGState()
canvas.addPath(CGPath(roundedRect: fill, cornerWidth: fillRadius, cornerHeight: fillRadius, transform: nil))
canvas.clip()
let gradient = CGGradient(
    colorsSpace: rgb,
    colors: [
        CGColor(srgbRed: 1.00, green: 0.62, blue: 0.16, alpha: 1),
        CGColor(srgbRed: 0.93, green: 0.40, blue: 0.05, alpha: 1),
    ] as CFArray,
    locations: [0, 1]
)!
canvas.drawLinearGradient(gradient, start: CGPoint(x: 0, y: fill.maxY), end: CGPoint(x: 0, y: fill.minY), options: [])
canvas.restoreGState()

if showsText {
    // Draw the text through AppKit, flipped to match the bitmap's bottom-up coordinates.
    let graphics = NSGraphicsContext(cgContext: canvas, flipped: false)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphics

    // Shrink the font until "DEV" fits inside the capsule with room at the ends.
    var fontSize = fill.height * 0.72
    var attributed = NSAttributedString()
    var textSize = CGSize.zero
    let maxTextWidth = fill.width - fill.height * 0.55
    repeat {
        let font = NSFont.systemFont(ofSize: fontSize, weight: .heavy)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        attributed = NSAttributedString(string: "DEV", attributes: [
            .font: font,
            .foregroundColor: NSColor.white,
            .kern: fontSize * 0.04,
            .paragraphStyle: paragraph,
        ])
        textSize = attributed.size()
        fontSize *= 0.95
    } while textSize.width > maxTextWidth && fontSize > 4

    let font = attributed.attribute(.font, at: 0, effectiveRange: nil) as! NSFont
    // Centre on the cap height rather than the line box, which carries descender space
    // that "DEV" does not use and would push the text visibly high.
    let baseline = fill.midY - font.capHeight / 2
    let origin = CGPoint(x: fill.midX - textSize.width / 2, y: baseline + font.descender)
    attributed.draw(at: origin)

    NSGraphicsContext.restoreGraphicsState()
}

guard let badged = canvas.makeImage() else { exit(1) }
let url = URL(fileURLWithPath: outputPath)
guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
    print("could not write \(outputPath)")
    exit(1)
}
CGImageDestinationAddImage(destination, badged, nil)
guard CGImageDestinationFinalize(destination) else {
    print("could not write \(outputPath)")
    exit(1)
}
print("wrote \(outputPath) at \(width)x\(height)px\(showsText ? "" : " (capsule only)")")
