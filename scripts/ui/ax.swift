import AppKit
import ApplicationServices
import Foundation

// Reads and drives Perch's UI through the accessibility API: no coordinates, no pixels,
// works with the display asleep.

func attribute<T>(_ element: AXUIElement, _ name: String, as type: T.Type) -> T? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
    return value as? T
}

func children(_ element: AXUIElement) -> [AXUIElement] {
    attribute(element, kAXChildrenAttribute, as: [AXUIElement].self) ?? []
}

func describe(_ element: AXUIElement) -> String {
    let role = attribute(element, kAXRoleAttribute, as: String.self) ?? "?"
    let parts = [
        attribute(element, kAXTitleAttribute, as: String.self),
        attribute(element, kAXValueAttribute, as: String.self),
        attribute(element, kAXDescriptionAttribute, as: String.self),
    ].compactMap { $0 }.filter { !$0.isEmpty }
    return parts.isEmpty ? role : "\(role): \(parts.joined(separator: " | "))"
}

guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "dev.fore.Perch" }) else {
    print("Perch is not running"); exit(1)
}
let root = AXUIElementCreateApplication(app.processIdentifier)

let command = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "dump"
let needle = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : ""

func walk(_ element: AXUIElement, depth: Int, visit: (AXUIElement, Int) -> Bool) {
    guard depth < 30 else { return }
    if visit(element, depth) { return }
    for child in children(element) { walk(child, depth: depth + 1, visit: visit) }
}

switch command {
case "dump":
    walk(root, depth: 0) { element, depth in
        let text = describe(element)
        if text != "AXGroup" && text != "AXUnknown" {
            print(String(repeating: "  ", count: depth) + text)
        }
        return false
    }
case "press", "find":
    // Only actionable controls, and only an exact title match: a loose contains-match
    // happily "presses" a heading or a label and reports success.
    var target: AXUIElement?
    walk(root, depth: 0) { element, _ in
        guard target == nil else { return true }
        let role = attribute(element, kAXRoleAttribute, as: String.self) ?? ""
        guard role == kAXButtonRole || role == kAXMenuItemRole || role == kAXCheckBoxRole else { return false }
        let title = attribute(element, kAXTitleAttribute, as: String.self)
            ?? attribute(element, kAXDescriptionAttribute, as: String.self) ?? ""
        guard title.compare(needle, options: .caseInsensitive) == .orderedSame else { return false }
        target = element
        return true
    }
    guard let target else { print("no actionable element titled '\(needle)'"); exit(1) }
    if command == "press" {
        let result = AXUIElementPerformAction(target, kAXPressAction as CFString)
        print("pressed [\(describe(target))] -> \(result == .success ? "ok" : "failed(\(result.rawValue))")")
    } else {
        print("found [\(describe(target))]")
    }
case "selectrow":
    // Selects the nth row of the first table that has rows, so a selection can be made
    // without guessing pixel coordinates.
    let wanted = Int(needle) ?? 0
    var done = false
    walk(root, depth: 0) { element, _ in
        guard !done else { return true }
        let role = attribute(element, kAXRoleAttribute, as: String.self) ?? ""
        guard role == kAXTableRole || role == kAXOutlineRole else { return false }
        let rows = attribute(element, kAXRowsAttribute, as: [AXUIElement].self) ?? []
        guard rows.count > wanted else { return false }
        let target = rows[wanted]
        AXUIElementSetAttributeValue(element, kAXSelectedRowsAttribute as CFString, [target] as CFArray)
        print("selected row \(wanted) of \(rows.count)")
        done = true
        return true
    }
    if !done { print("no table with that many rows"); exit(1) }
case "setfield":
    // Types a value into the nth text field: ax.swift setfield "<index>|<value>"
    let parts = needle.split(separator: "|", maxSplits: 1).map(String.init)
    let wanted = Int(parts.first ?? "0") ?? 0
    let value = parts.count > 1 ? parts[1] : ""
    var fields: [AXUIElement] = []
    walk(root, depth: 0) { element, _ in
        if (attribute(element, kAXRoleAttribute, as: String.self) ?? "") == kAXTextFieldRole {
            fields.append(element)
        }
        return false
    }
    guard fields.count > wanted else { print("only \(fields.count) text fields"); exit(1) }
    let result = AXUIElementSetAttributeValue(fields[wanted], kAXValueAttribute as CFString, value as CFString)
    print("set field \(wanted) to '\(value)' -> \(result == .success ? "ok" : "failed(\(result.rawValue))")")
default:
    print("usage: ax.swift dump | find <text> | press <text> | selectrow <n> | setfield <n>|<value>"); exit(2)
}
