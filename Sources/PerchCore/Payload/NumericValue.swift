import Foundation

/// Pulls numbers out of payloads, so a topic's values can be plotted.
///
/// Deliberately strict: booleans, nulls and numeric-looking strings are not numbers.
/// `{"soc":"78.4"}` is a text field, and coercing it would invent a measurement that the
/// device never reported.
public enum NumericValue {
    /// Path meaning "the payload is itself the number".
    public static let wholePayloadPath = "(payload)"
    /// How deep a path may go when discovering plottable fields.
    public static let maximumDepth = 6
    /// How many paths to offer. Hundreds would make a picker useless.
    public static let maximumPaths = 64

    /// `path` is nil or `wholePayloadPath` for a bare numeric payload, otherwise a dotted
    /// path such as `nested.cells.0`.
    public static func extract(from payload: Data, path: String?) -> Double? {
        guard !payload.isEmpty else { return nil }

        if path == nil || path == wholePayloadPath {
            return bareNumber(in: payload)
        }
        guard let path, let object = jsonObject(in: payload) else { return nil }
        return number(at: path.split(separator: ".").map(String.init), in: object)
    }

    /// The paths in this payload worth offering in a picker, sorted for stability.
    public static func numericPaths(in payload: Data) -> [String] {
        guard !payload.isEmpty else { return [] }
        if bareNumber(in: payload) != nil { return [wholePayloadPath] }
        guard let object = jsonObject(in: payload) else { return [] }

        var found: [String] = []
        collectPaths(in: object, prefix: [], depth: 0, into: &found)
        // Shallow before deep, then alphabetical: a top-level field is nearly always the
        // one wanted, and plain alphabetical order offered "cells.0" ahead of "soc".
        let ordered = found.sorted { left, right in
            let leftDepth = left.components(separatedBy: ".").count
            let rightDepth = right.components(separatedBy: ".").count
            return leftDepth == rightDepth ? left < right : leftDepth < rightDepth
        }
        return Array(ordered.prefix(maximumPaths))
    }

    // MARK: - Internals

    private static func bareNumber(in payload: Data) -> Double? {
        guard let text = String(data: payload, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // Double(_:) accepts "inf", "nan" and hex floats; require digits so a word payload
        // like "nan" is not plotted as a value.
        guard trimmed.contains(where: \.isNumber) else { return nil }
        guard let value = Double(trimmed), value.isFinite else { return nil }
        return value
    }

    private static func jsonObject(in payload: Data) -> Any? {
        try? JSONSerialization.jsonObject(with: payload, options: [])
    }

    private static func number(at path: [String], in object: Any) -> Double? {
        guard let first = path.first else { return asNumber(object) }

        if let dictionary = object as? [String: Any], let next = dictionary[first] {
            return number(at: Array(path.dropFirst()), in: next)
        }
        if let array = object as? [Any], let index = Int(first), array.indices.contains(index) {
            return number(at: Array(path.dropFirst()), in: array[index])
        }
        return nil
    }

    /// Rejects anything that is not a plain finite number.
    private static func asNumber(_ object: Any) -> Double? {
        // JSONSerialization represents booleans as NSNumber, so they must be excluded
        // explicitly or `true` would plot as 1.
        if let number = object as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
            let value = number.doubleValue
            return value.isFinite ? value : nil
        }
        return nil
    }

    private static func collectPaths(in object: Any, prefix: [String], depth: Int, into found: inout [String]) {
        guard depth < maximumDepth, found.count < maximumPaths else { return }

        if let dictionary = object as? [String: Any] {
            for key in dictionary.keys.sorted() {
                guard let value = dictionary[key] else { continue }
                collectPaths(in: value, prefix: prefix + [key], depth: depth + 1, into: &found)
            }
            return
        }
        if let array = object as? [Any] {
            for (index, value) in array.enumerated() {
                collectPaths(in: value, prefix: prefix + [String(index)], depth: depth + 1, into: &found)
            }
            return
        }
        if asNumber(object) != nil, !prefix.isEmpty {
            found.append(prefix.joined(separator: "."))
        }
    }
}
