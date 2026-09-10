import AppKit
import CoreGraphics
import Foundation

// Composes the app icon from supplied artwork (Resources/icon-source/perch-faceted.png).
//
// The artwork arrives on a white background, and it also uses white as a stroke *inside*
// the fish. Keying out every white pixel would punch holes in those strokes, so the
// background is removed by flooding inwards from the border: only white connected to the
// outside goes.
//
// Usage: swift scripts/icon/compose-icon.swift <source.png> <output.png> [size] [plate] [flip]
//   plate: dark (default) | light | none | mask (diagnostic: shows what was removed)
//   flip:  flip (mirror horizontally) | asis (default)
//   halo:   halo (pale outline behind the fish) | plain (default)
//   margin: points of clear plate around the fish (default 150)
//
// The halo exists because the artwork's outlines are dark teal and the water plate is
// dark blue-teal: on the dark plate the dorsal fin's crest vanished into the background
// and read as though the fin had been cut off flat.

let arguments = CommandLine.arguments
guard arguments.count > 2 else {
    print("usage: compose-icon.swift <source.png> <output.png> [size] [dark|light|none]")
    exit(2)
}
let sourcePath = arguments[1]
let outputPath = arguments[2]
let size = arguments.count > 3 ? Int(arguments[3]) ?? 1024 : 1024
let plateStyle = arguments.count > 4 ? arguments[4] : "dark"
let mirrored = arguments.count > 5 ? arguments[5] == "flip" : false
let wantsHalo = arguments.count > 6 ? arguments[6] == "halo" : false
// macOS applies its own mask over the icon, so artwork close to the plate's edge gets
// trimmed. This leaves room for that, and for the halo, which sits outside the fish.
let margin = arguments.count > 7 ? CGFloat(Double(arguments[7]) ?? 150) : 150

let side = 1024
let rgb = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor {
    CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}

// MARK: - Load the artwork into a buffer we can edit

guard let image = NSImage(contentsOfFile: sourcePath),
      let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
else {
    print("could not read \(sourcePath)")
    exit(1)
}

let width = source.width
let height = source.height
var pixels = [UInt8](repeating: 0, count: width * height * 4)

pixels.withUnsafeMutableBytes { buffer in
    let context = CGContext(
        data: buffer.baseAddress,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: rgb,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
}

// MARK: - Flood the background away from the border

/// A pixel counts as background while it is this close to white.
let whiteThreshold: UInt8 = 205

func isNearWhite(_ index: Int) -> Bool {
    pixels[index] >= whiteThreshold && pixels[index + 1] >= whiteThreshold && pixels[index + 2] >= whiteThreshold
}

var removed = [Bool](repeating: false, count: width * height)
var stack: [Int] = []
stack.reserveCapacity(width * height / 4)

for x in 0..<width {
    stack.append(x)                                   // top row
    stack.append((height - 1) * width + x)            // bottom row
}
for y in 0..<height {
    stack.append(y * width)                           // left column
    stack.append(y * width + width - 1)               // right column
}

while let pixel = stack.popLast() {
    guard !removed[pixel] else { continue }
    let index = pixel * 4
    guard isNearWhite(index) else { continue }
    removed[pixel] = true

    let x = pixel % width
    let y = pixel / width
    if x > 0 { stack.append(pixel - 1) }
    if x < width - 1 { stack.append(pixel + 1) }
    if y > 0 { stack.append(pixel - width) }
    if y < height - 1 { stack.append(pixel + width) }
}

for pixel in 0..<(width * height) where removed[pixel] {
    let index = pixel * 4
    pixels[index] = 0
    pixels[index + 1] = 0
    pixels[index + 2] = 0
    pixels[index + 3] = 0
}

// Anti-aliased edge pixels sit between white and paint, so they survive the flood and
// leave a pale halo. Fade the ones that are nearly white.
//
// The threshold has to stay very high: at 0.72 this ate the pale gold highlights along
// the dorsal fin, which are the fin's own colour rather than background bleed, and the
// spike tips came out shaved flat.
let haloLuminance = 0.90
var faded = pixels
for pixel in 0..<(width * height) where !removed[pixel] {
    let x = pixel % width
    let y = pixel / width
    var touchesBackground = false
    for (dx, dy) in [(-1, 0), (1, 0), (0, -1), (0, 1)] {
        let nx = x + dx
        let ny = y + dy
        guard nx >= 0, nx < width, ny >= 0, ny < height else { continue }
        if removed[ny * width + nx] { touchesBackground = true; break }
    }
    guard touchesBackground else { continue }
    let index = pixel * 4
    let luminance = (Double(pixels[index]) * 0.299 + Double(pixels[index + 1]) * 0.587 + Double(pixels[index + 2]) * 0.114) / 255
    if luminance > haloLuminance {
        // Proportional, so a nearly-white edge pixel goes nearly transparent.
        let alpha = max(0, min(1, (1.0 - luminance) / (1.0 - haloLuminance)))
        faded[index + 3] = UInt8(Double(pixels[index + 3]) * alpha)
    }
}
pixels = faded

// Diagnostic: white is kept, black is removed. Reading this is how the dorsal fin's
// missing crest was traced to the background flood rather than to the crop.
if plateStyle == "mask" {
    var mask = [UInt8](repeating: 0, count: width * height * 4)
    for pixel in 0..<(width * height) {
        let alpha = pixels[pixel * 4 + 3]
        mask[pixel * 4] = alpha
        mask[pixel * 4 + 1] = alpha
        mask[pixel * 4 + 2] = alpha
        mask[pixel * 4 + 3] = 255
    }
    let maskImage = mask.withUnsafeMutableBytes { buffer -> CGImage in
        CGContext(
            data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: rgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!.makeImage()!
    }
    let url = URL(fileURLWithPath: outputPath)
    let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, maskImage, nil)
    CGImageDestinationFinalize(destination)
    print("wrote alpha mask to \(outputPath)")
    exit(0)
}

// MARK: - Find what is left, so the fish can be centred rather than the canvas

var minX = width, minY = height, maxX = 0, maxY = 0
for y in 0..<height {
    for x in 0..<width where pixels[(y * width + x) * 4 + 3] > 24 {
        minX = min(minX, x); maxX = max(maxX, x)
        minY = min(minY, y); maxY = max(maxY, y)
    }
}
guard minX < maxX, minY < maxY else {
    print("nothing left after removing the background — check the threshold")
    exit(1)
}

let cleaned = pixels.withUnsafeMutableBytes { buffer -> CGImage in
    let context = CGContext(
        data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: width * 4, space: rgb,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    return context.makeImage()!
}
// Both the pixel scan above and CGImage.cropping(to:) measure y downwards from the top,
// so minY is used directly. Converting to bottom-up coordinates here shifted the crop
// window down the height of the empty margin and sliced the dorsal fin's crest off.
let contentBounds = CGRect(
    x: CGFloat(minX),
    y: CGFloat(minY),
    width: CGFloat(maxX - minX + 1),
    height: CGFloat(maxY - minY + 1)
)
let cropped = cleaned.cropping(to: contentBounds)!

// Self-check: the crop rectangle was computed as the content's bounding box, so the
// cropped image's own content must fill it. When the rectangle was built in bottom-up
// coordinates the window sat lower than the content, leaving empty rows at one end and
// slicing the dorsal fin's crest off at the other — this catches exactly that.
do {
    var probe = [UInt8](repeating: 0, count: cropped.width * cropped.height * 4)
    probe.withUnsafeMutableBytes { bytes in
        CGContext(
            data: bytes.baseAddress, width: cropped.width, height: cropped.height,
            bitsPerComponent: 8, bytesPerRow: cropped.width * 4, space: rgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!.draw(cropped, in: CGRect(x: 0, y: 0, width: cropped.width, height: cropped.height))
    }
    var top = cropped.height, bottom = 0, left = cropped.width, right = 0
    for y in 0..<cropped.height {
        for x in 0..<cropped.width where probe[(y * cropped.width + x) * 4 + 3] > 24 {
            top = min(top, y); bottom = max(bottom, y)
            left = min(left, x); right = max(right, x)
        }
    }
    let verticalFill = Double(bottom - top + 1) / Double(cropped.height)
    let horizontalFill = Double(right - left + 1) / Double(cropped.width)
    guard verticalFill > 0.98, horizontalFill > 0.98 else {
        print(String(format: "artwork is being clipped: content fills %.0f%% x %.0f%% of the crop",
                     horizontalFill * 100, verticalFill * 100))
        exit(1)
    }
    print(String(format: "self-check: crop matches content (%.0f%% x %.0f%%)",
                 horizontalFill * 100, verticalFill * 100))
}

// The halo is grown outwards from the fish, so cropping to the fish's exact bounding box
// slices it flat wherever the fish touches that box — which is all four sides, since the
// box is defined by the fish's extremities. Both layers are therefore cropped to a
// rectangle inflated by the halo's radius.
let haloRadius = 9
let bleed = CGFloat(haloRadius + 3)
let drawBounds = CGRect(
    x: max(0, contentBounds.minX - bleed),
    y: max(0, contentBounds.minY - bleed),
    width: min(CGFloat(width) - max(0, contentBounds.minX - bleed), contentBounds.width + bleed * 2),
    height: min(CGFloat(height) - max(0, contentBounds.minY - bleed), contentBounds.height + bleed * 2)
)
let bleedArtwork = cleaned.cropping(to: drawBounds)!

// MARK: - Draw the plate and place the fish on it

let canvas = CGContext(
    data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
    space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
)!

let inset: CGFloat = 84
let plate = CGRect(x: inset, y: inset, width: CGFloat(side) - inset * 2, height: CGFloat(side) - inset * 2)

if plateStyle != "none" {
    canvas.saveGState()
    canvas.addPath(CGPath(roundedRect: plate, cornerWidth: 200, cornerHeight: 200, transform: nil))
    canvas.clip()
    let colors: [CGColor] = plateStyle == "light"
        ? [color(252, 250, 244), color(228, 224, 212)]
        : [color(38, 104, 130), color(14, 44, 62)]
    let gradient = CGGradient(colorsSpace: rgb, colors: colors as CFArray, locations: [0, 1])!
    canvas.drawLinearGradient(
        gradient,
        start: CGPoint(x: 0, y: CGFloat(side)),
        end: CGPoint(x: CGFloat(side) * 0.9, y: 0),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
    canvas.restoreGState()
}

// Fit the fish inside the plate with a margin, preserving its aspect ratio.
let available = plate.insetBy(dx: margin, dy: margin)
let artwork = CGSize(width: CGFloat(bleedArtwork.width), height: CGFloat(bleedArtwork.height))
let scale = min(available.width / artwork.width, available.height / artwork.height)
let drawn = CGSize(width: artwork.width * scale, height: artwork.height * scale)
let origin = CGPoint(
    x: plate.midX - drawn.width / 2,
    y: plate.midY - drawn.height / 2
)

canvas.interpolationQuality = .high

/// Builds a pale silhouette, grown outwards from the artwork's alpha, to sit behind the
/// fish so its dark outlines separate from a dark plate.
func haloImage(radius: Int) -> CGImage {
    var alpha = [UInt8](repeating: 0, count: width * height)
    for pixel in 0..<(width * height) {
        alpha[pixel] = pixels[pixel * 4 + 3]
    }

    // Separable maximum filter: horizontal pass then vertical, which is the cheap way to
    // dilate and plenty for a soft edge.
    var horizontal = alpha
    for y in 0..<height {
        for x in 0..<width {
            var maximum: UInt8 = 0
            for offset in -radius...radius {
                let sx = x + offset
                guard sx >= 0, sx < width else { continue }
                maximum = max(maximum, alpha[y * width + sx])
            }
            horizontal[y * width + x] = maximum
        }
    }
    var dilated = horizontal
    for x in 0..<width {
        for y in 0..<height {
            var maximum: UInt8 = 0
            for offset in -radius...radius {
                let sy = y + offset
                guard sy >= 0, sy < height else { continue }
                maximum = max(maximum, horizontal[sy * width + x])
            }
            dilated[y * width + x] = maximum
        }
    }

    var halo = [UInt8](repeating: 0, count: width * height * 4)
    for pixel in 0..<(width * height) {
        let coverage = Double(dilated[pixel]) / 255 * 0.92
        halo[pixel * 4] = UInt8(246 * coverage)
        halo[pixel * 4 + 1] = UInt8(242 * coverage)
        halo[pixel * 4 + 2] = UInt8(230 * coverage)
        halo[pixel * 4 + 3] = UInt8(255 * coverage)
    }
    return halo.withUnsafeMutableBytes { buffer -> CGImage in
        CGContext(
            data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: rgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!.makeImage()!
    }
}

func place(_ image: CGImage, in rect: CGRect) {
    if mirrored {
        canvas.saveGState()
        canvas.translateBy(x: rect.origin.x * 2 + rect.width, y: 0)
        canvas.scaleBy(x: -1, y: 1)
        canvas.draw(image, in: rect)
        canvas.restoreGState()
    } else {
        canvas.draw(image, in: rect)
    }
}

if wantsHalo {
    // Same bounds as the artwork layer, so the two line up exactly and the outline keeps
    // an even width all the way round.
    let grown = haloImage(radius: haloRadius).cropping(to: drawBounds)!

    // Self-check: the halo must not reach the edge of its crop, or it is being sliced
    // flat there — which is exactly what produced straight edges on all four sides.
    var haloEdge = [UInt8](repeating: 0, count: grown.width * grown.height * 4)
    haloEdge.withUnsafeMutableBytes { bytes in
        CGContext(
            data: bytes.baseAddress, width: grown.width, height: grown.height,
            bitsPerComponent: 8, bytesPerRow: grown.width * 4, space: rgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!.draw(grown, in: CGRect(x: 0, y: 0, width: grown.width, height: grown.height))
    }
    func alpha(_ x: Int, _ y: Int) -> UInt8 { haloEdge[(y * grown.width + x) * 4 + 3] }
    var touching = 0
    for x in 0..<grown.width {
        if alpha(x, 0) > 8 { touching += 1 }
        if alpha(x, grown.height - 1) > 8 { touching += 1 }
    }
    for y in 0..<grown.height {
        if alpha(0, y) > 8 { touching += 1 }
        if alpha(grown.width - 1, y) > 8 { touching += 1 }
    }
    if touching > 0 {
        print("the outline is clipped: \(touching) pixels of it reach the edge of the crop")
        exit(1)
    }
    place(grown, in: CGRect(origin: origin, size: drawn))
}

place(bleedArtwork, in: CGRect(origin: origin, size: drawn))

guard let composed = canvas.makeImage() else { exit(1) }


let finalImage: CGImage
if size != side {
    let scaled = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
        space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    scaled.interpolationQuality = .high
    scaled.draw(composed, in: CGRect(x: 0, y: 0, width: size, height: size))
    finalImage = scaled.makeImage()!
} else {
    finalImage = composed
}

let url = URL(fileURLWithPath: outputPath)
guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { exit(1) }
CGImageDestinationAddImage(destination, finalImage, nil)
CGImageDestinationFinalize(destination)
print("wrote \(outputPath) at \(size)px (artwork \(cropped.width)x\(cropped.height), plate \(plateStyle)\(mirrored ? ", flipped" : "")\(wantsHalo ? ", halo" : ""))")
