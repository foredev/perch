import CoreGraphics
import Foundation

// Prints the Perch window's origin and size in points, or nothing if it is not open.
// Matches Perch Dev (`make app`) and Perch (the App Store build, or the unbundled
// `make run`); pass an app name to look for only that one.
let names: Set<String> = CommandLine.arguments.count > 1 ? [CommandLine.arguments[1]] : ["Perch Dev", "Perch"]
let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
for w in info where names.contains(w[kCGWindowOwnerName as String] as? String ?? "")
    && (w[kCGWindowLayer as String] as? Int) == 0 {
    let b = w[kCGWindowBounds as String] as? [String: CGFloat] ?? [:]
    let id = w[kCGWindowNumber as String] as? Int ?? 0
    print("\(id) \(b["X"] ?? 0) \(b["Y"] ?? 0) \(b["Width"] ?? 0) \(b["Height"] ?? 0)")
}
