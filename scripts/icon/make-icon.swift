import AppKit
import CoreGraphics
import Foundation

// Draws Perch's icon: a European perch (abborre) in profile — spiny dorsal fin,
// vertical bars, forked tail. Generated rather than hand-drawn so the artwork can be
// changed by editing geometry and re-running, and reviewed as a diff.
//
// Usage: swift scripts/icon/make-icon.swift <output.png> [size]

let arguments = CommandLine.arguments
let outputPath = arguments.count > 1 ? arguments[1] : "icon.png"
let size = arguments.count > 2 ? Int(arguments[2]) ?? 1024 : 1024

let side = CGFloat(1024)
let context = CGContext(
    data: nil,
    width: Int(side),
    height: Int(side),
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
)!

func color(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor {
    CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}

// MARK: - Background: a squircle of deep water

let inset: CGFloat = 84
let plate = CGRect(x: inset, y: inset, width: side - inset * 2, height: side - inset * 2)
let squircle = CGPath(roundedRect: plate, cornerWidth: 200, cornerHeight: 200, transform: nil)

context.saveGState()
context.addPath(squircle)
context.clip()
let water = CGGradient(
    colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
    colors: [color(38, 104, 130), color(14, 44, 62)] as CFArray,
    locations: [0, 1]
)!
context.drawLinearGradient(
    water,
    start: CGPoint(x: 0, y: side),
    end: CGPoint(x: side * 0.9, y: 0),
    // Without these the area past the end point is left transparent, which punched a
    // notch out of the bottom-right corner.
    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
)
context.restoreGState()

// MARK: - Fish geometry
//
// One outline for the body; fins and tail are separate so they can sit behind it.

func bodyPath() -> CGPath {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 176, y: 505))                                       // snout
    path.addCurve(to: CGPoint(x: 386, y: 646),                                   // forehead into the nape hump
                  control1: CGPoint(x: 236, y: 576),
                  control2: CGPoint(x: 300, y: 640))
    path.addCurve(to: CGPoint(x: 700, y: 566),                                   // back, tapering to the wrist
                  control1: CGPoint(x: 500, y: 656),
                  control2: CGPoint(x: 622, y: 620))
    path.addCurve(to: CGPoint(x: 700, y: 452),                                   // tail wrist
                  control1: CGPoint(x: 726, y: 536),
                  control2: CGPoint(x: 726, y: 486))
    path.addCurve(to: CGPoint(x: 386, y: 388),                                   // belly
                  control1: CGPoint(x: 620, y: 402),
                  control2: CGPoint(x: 500, y: 378))
    path.addCurve(to: CGPoint(x: 176, y: 505),                                    // chin back to the snout
                  control1: CGPoint(x: 296, y: 396),
                  control2: CGPoint(x: 232, y: 442))
    path.closeSubpath()
    return path
}

/// The spiny first dorsal: the perch's signature. Attached along the back rather than
/// floating above it, so the silhouette reads as one animal.
func spinyDorsalPath() -> CGPath {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 372, y: 636))
    let spines: [(tip: CGPoint, base: CGFloat)] = [
        (CGPoint(x: 404, y: 742), 430),
        (CGPoint(x: 452, y: 770), 478),
        (CGPoint(x: 500, y: 776), 526),
        (CGPoint(x: 548, y: 760), 572),
        (CGPoint(x: 592, y: 726), 614),
    ]
    // The valleys stay high so the membrane between the rays shows: dropping them to the
    // body turned one serrated fin into a row of separate floating spikes.
    for (index, spine) in spines.enumerated() {
        path.addLine(to: spine.tip)
        let valley = 700 - CGFloat(index) * 6
        path.addLine(to: CGPoint(x: spine.base, y: valley))
    }
    path.addLine(to: CGPoint(x: 626, y: 606))
    path.closeSubpath()
    return path
}

/// The soft second dorsal, low and rounded, between the spines and the tail.
func softDorsalPath() -> CGPath {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 636, y: 604))
    path.addCurve(to: CGPoint(x: 706, y: 660), control1: CGPoint(x: 664, y: 648), control2: CGPoint(x: 684, y: 660))
    path.addCurve(to: CGPoint(x: 702, y: 566), control1: CGPoint(x: 722, y: 630), control2: CGPoint(x: 712, y: 596))
    path.closeSubpath()
    return path
}

func tailPath() -> CGPath {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 690, y: 566))
    path.addLine(to: CGPoint(x: 828, y: 630))                                    // upper lobe
    path.addCurve(to: CGPoint(x: 828, y: 390),                                   // the fork
                  control1: CGPoint(x: 762, y: 550),
                  control2: CGPoint(x: 762, y: 470))
    path.addLine(to: CGPoint(x: 690, y: 452))                                    // lower lobe
    path.closeSubpath()
    return path
}

func pectoralFinPath() -> CGPath {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 386, y: 486))
    path.addCurve(to: CGPoint(x: 452, y: 408), control1: CGPoint(x: 408, y: 442), control2: CGPoint(x: 430, y: 418))
    path.addCurve(to: CGPoint(x: 460, y: 494), control1: CGPoint(x: 466, y: 436), control2: CGPoint(x: 468, y: 466))
    path.closeSubpath()
    return path
}

func pelvicFinPath() -> CGPath {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 404, y: 396))
    path.addCurve(to: CGPoint(x: 452, y: 330), control1: CGPoint(x: 418, y: 358), control2: CGPoint(x: 434, y: 338))
    path.addCurve(to: CGPoint(x: 474, y: 398), control1: CGPoint(x: 470, y: 348), control2: CGPoint(x: 476, y: 372))
    path.closeSubpath()
    return path
}

func analFinPath() -> CGPath {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 556, y: 386))
    path.addCurve(to: CGPoint(x: 628, y: 322), control1: CGPoint(x: 582, y: 348), control2: CGPoint(x: 606, y: 328))
    path.addCurve(to: CGPoint(x: 644, y: 400), control1: CGPoint(x: 646, y: 344), control2: CGPoint(x: 648, y: 372))
    path.closeSubpath()
    return path
}

// MARK: - Scale the fish up inside the plate
//
// At 32 px the first version lost its shape: the fish filled only about two thirds of
// the plate, so the stripes and fin were too small to survive the downscale. Everything
// below is drawn inside this transform, strokes included.

context.saveGState()
context.translateBy(x: 512, y: 500)
context.scaleBy(x: 1.1, y: 1.1)
context.translateBy(x: -512, y: -512)

// MARK: - Draw the fins behind the body

// Fins are filled and outlined with the same dark line as the body, so the whole fish
// reads as one drawing rather than a body with shapes pasted behind it. Drawn before the
// body, so their bases disappear under it.
context.setLineWidth(14)
context.setLineJoin(.round)
context.setStrokeColor(color(28, 44, 40))
for fin in [tailPath(), analFinPath(), pelvicFinPath(), softDorsalPath()] {
    context.setFillColor(color(206, 92, 58))
    context.addPath(fin)
    context.fillPath()
    context.addPath(fin)
    context.strokePath()
}
context.setFillColor(color(198, 148, 62))                                         // olive-gold spines
context.addPath(spinyDorsalPath())
context.fillPath()
context.addPath(spinyDorsalPath())
context.strokePath()

// MARK: - Body

context.saveGState()
context.addPath(bodyPath())
context.clip()
let flank = CGGradient(
    colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
    colors: [color(96, 104, 56), color(232, 202, 126)] as CFArray,
    locations: [0, 1]
)!
context.drawLinearGradient(
    flank,
    start: CGPoint(x: 440, y: 660),
    end: CGPoint(x: 440, y: 380),
    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
)

// The vertical bars, clipped to the body: six of them, tapering towards the tail.
context.setFillColor(color(52, 68, 48, 0.8))
let bars: [(x: CGFloat, width: CGFloat)] = [(374, 56), (462, 60), (548, 56), (628, 46), (694, 34)]
for bar in bars {
    context.addRect(CGRect(x: bar.x, y: 300, width: bar.width, height: 460))
}
context.fillPath()
context.restoreGState()

// MARK: - Body outline, eye, gill

context.setStrokeColor(color(28, 44, 40))
context.setLineWidth(14)
context.addPath(bodyPath())
context.strokePath()

context.setFillColor(color(250, 246, 232))                                        // eye white
context.addEllipse(in: CGRect(x: 258, y: 512, width: 58, height: 58))
context.fillPath()
context.setFillColor(color(24, 34, 34))                                           // pupil
context.addEllipse(in: CGRect(x: 272, y: 524, width: 32, height: 32))
context.fillPath()

context.setStrokeColor(color(28, 44, 40, 0.85))                                   // mouth
context.setLineWidth(13)
context.setLineCap(.round)
context.move(to: CGPoint(x: 182, y: 494))
context.addCurve(to: CGPoint(x: 268, y: 452), control1: CGPoint(x: 212, y: 462), control2: CGPoint(x: 240, y: 448))
context.strokePath()

context.setStrokeColor(color(28, 44, 40, 0.75))                                   // gill cover
context.setLineWidth(12)
context.move(to: CGPoint(x: 348, y: 616))
context.addCurve(to: CGPoint(x: 342, y: 404), control1: CGPoint(x: 306, y: 540), control2: CGPoint(x: 308, y: 452))
context.strokePath()

// MARK: - Fill pectoral fin over the body

// Outlined like the others, or it reads as a stray wedge on the flank.
context.setFillColor(color(214, 96, 62))
context.addPath(pectoralFinPath())
context.fillPath()
context.setStrokeColor(color(28, 44, 40))
context.setLineWidth(13)
context.addPath(pectoralFinPath())
context.strokePath()

context.restoreGState()

// MARK: - Write the file

guard let image = context.makeImage() else { exit(1) }
let finalImage: CGImage
if size != Int(side) {
    let scaled = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    scaled.interpolationQuality = .high
    scaled.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
    finalImage = scaled.makeImage()!
} else {
    finalImage = image
}

let url = URL(fileURLWithPath: outputPath)
guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { exit(1) }
CGImageDestinationAddImage(destination, finalImage, nil)
CGImageDestinationFinalize(destination)
print("wrote \(outputPath) at \(size)px")
