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
// Usage: swift scripts/icon/compose-icon.swift <source.png> <output.png> [size] [plate]
//   plate: dark (default) | light | none

let arguments = CommandLine.arguments
guard arguments.count > 2 else {
    print("usage: compose-icon.swift <source.png> <output.png> [size] [dark|light|none]")
    exit(2)
}
let sourcePath = arguments[1]
let outputPath = arguments[2]
let size = arguments.count > 3 ? Int(arguments[3]) ?? 1024 : 1024
let plateStyle = arguments.count > 4 ? arguments[4] : "dark"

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
// leave a pale halo. Fade any light pixel that touches a removed one.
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
    if luminance > 0.72 {
        // Proportional, so a nearly-white edge pixel goes nearly transparent.
        let alpha = max(0, min(1, (0.95 - luminance) / 0.23))
        faded[index + 3] = UInt8(Double(pixels[index + 3]) * alpha)
    }
}
pixels = faded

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
// The buffer is bottom-up relative to the crop rectangle measured in image coordinates.
let cropped = cleaned.cropping(to: CGRect(
    x: CGFloat(minX),
    y: CGFloat(height - 1 - maxY),
    width: CGFloat(maxX - minX + 1),
    height: CGFloat(maxY - minY + 1)
))!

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
let margin: CGFloat = 76
let available = plate.insetBy(dx: margin, dy: margin)
let artwork = CGSize(width: CGFloat(cropped.width), height: CGFloat(cropped.height))
let scale = min(available.width / artwork.width, available.height / artwork.height)
let drawn = CGSize(width: artwork.width * scale, height: artwork.height * scale)
let origin = CGPoint(
    x: plate.midX - drawn.width / 2,
    y: plate.midY - drawn.height / 2
)

canvas.interpolationQuality = .high
canvas.draw(cropped, in: CGRect(origin: origin, size: drawn))

// MARK: - Write it out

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
print("wrote \(outputPath) at \(size)px (artwork \(cropped.width)x\(cropped.height), plate \(plateStyle))")
