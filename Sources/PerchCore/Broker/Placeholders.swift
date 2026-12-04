import Foundation

/// `{name}` slots in a topic, payload or response topic, so one command serves every
/// device instead of being saved once per device.
///
/// A name is letters, digits, `_` and `-` only. That is what keeps JSON safe: in
/// `{"a":1}` the braces enclose a quote and a colon, so they are never read as a slot.
public enum Placeholders {
    /// One `{name}` found in a text, with the range it occupies.
    struct Occurrence {
        let name: String
        let range: Range<String.Index>
    }

    /// Unique names in order of first appearance across all the texts.
    public static func names(in texts: [String]) -> [String] {
        var seen = Set<String>()
        var names: [String] = []
        for text in texts {
            for occurrence in occurrences(in: text) where seen.insert(occurrence.name).inserted {
                names.append(occurrence.name)
            }
        }
        return names
    }

    public static func names(in text: String) -> [String] {
        names(in: [text])
    }

    public static func contains(_ text: String) -> Bool {
        !occurrences(in: text).isEmpty
    }

    /// Replaces every slot that has a non-empty value. Slots without one stay as typed,
    /// so the preview shows exactly what is still missing.
    public static func resolve(_ text: String, values: [String: String]) -> String {
        let found = occurrences(in: text)
        guard !found.isEmpty else { return text }
        var result = ""
        var cursor = text.startIndex
        for occurrence in found {
            result += text[cursor..<occurrence.range.lowerBound]
            if let value = values[occurrence.name], !value.isEmpty {
                result += value
            } else {
                result += text[occurrence.range]
            }
            cursor = occurrence.range.upperBound
        }
        result += text[cursor...]
        return result
    }

    /// Reads placeholder values out of a concrete topic, or nil when the template does
    /// not describe it.
    ///
    /// Deliberately looser than an exact match. Once every slot is captured, the rest of
    /// the topic only has to stay out of the way: `devices/{device}/cmd` matches
    /// `devices/unit-7` (the device's node in the tree) and `devices/unit-7/log` (a
    /// sibling message) alike, because either one says which device is meant. Before
    /// that, every literal level must agree, so `devices/{device}/cmd` never matches
    /// `sensors/unit-7`.
    ///
    /// A template without placeholders has nothing to capture, so it matches only the
    /// identical topic.
    public static func match(template: String, topic: String) -> [String: String]? {
        let templateLevels = template.split(separator: "/", omittingEmptySubsequences: false)
        let topicLevels = topic.split(separator: "/", omittingEmptySubsequences: false)
        let required = Set(names(in: template))
        guard !required.isEmpty else { return template == topic ? [:] : nil }

        var values: [String: String] = [:]
        for (index, templateLevel) in templateLevels.enumerated() {
            let allCaptured = values.count == required.count
            guard index < topicLevels.count else { break }
            let level = String(templateLevel)
            let concrete = String(topicLevels[index])

            guard let captured = matchLevel(level, concrete) else {
                if allCaptured { break }
                return nil
            }
            for (name, value) in captured {
                // The same name twice must mean the same thing both times.
                if let existing = values[name], existing != value { return nil }
                values[name] = value
            }
        }
        return values.count == required.count ? values : nil
    }

    // MARK: - Internals

    /// Captures for one level, or nil when the level does not fit. A level of pure text
    /// must be equal; one with slots may mix them with text, as in `unit-{n}`.
    private static func matchLevel(_ level: String, _ concrete: String) -> [String: String]? {
        let found = occurrences(in: level)
        guard !found.isEmpty else { return level == concrete ? [:] : nil }
        // An empty level carries no value, and a slot filled with nothing is unfilled.
        guard !concrete.isEmpty else { return nil }

        if found.count == 1, found[0].range == level.startIndex..<level.endIndex {
            return [found[0].name: concrete]
        }

        // Text around the slots: escape it and let each slot take what lies between.
        var pattern = "^"
        var cursor = level.startIndex
        for occurrence in found {
            pattern += NSRegularExpression.escapedPattern(for: String(level[cursor..<occurrence.range.lowerBound]))
            pattern += "(.+?)"
            cursor = occurrence.range.upperBound
        }
        pattern += NSRegularExpression.escapedPattern(for: String(level[cursor...])) + "$"

        guard let expression = try? NSRegularExpression(pattern: pattern),
              let result = expression.firstMatch(
                  in: concrete,
                  range: NSRange(concrete.startIndex..., in: concrete)
              )
        else { return nil }

        var captured: [String: String] = [:]
        for (index, occurrence) in found.enumerated() {
            guard let range = Range(result.range(at: index + 1), in: concrete) else { return nil }
            let value = String(concrete[range])
            if let existing = captured[occurrence.name], existing != value { return nil }
            captured[occurrence.name] = value
        }
        return captured
    }

    /// A hand-written scan rather than a regex: this runs on every keystroke in the
    /// composer and on every command when a context menu opens.
    static func occurrences(in text: String) -> [Occurrence] {
        guard text.contains("{") else { return [] }
        var found: [Occurrence] = []
        var index = text.startIndex
        while let open = text[index...].firstIndex(of: "{") {
            var cursor = text.index(after: open)
            while cursor < text.endIndex, isNameCharacter(text[cursor]) {
                cursor = text.index(after: cursor)
            }
            if cursor < text.endIndex, text[cursor] == "}", cursor > text.index(after: open) {
                let close = text.index(after: cursor)
                found.append(Occurrence(name: String(text[text.index(after: open)..<cursor]), range: open..<close))
                index = close
            } else {
                // Resume right after the brace, so `{{name}` still finds `{name}`.
                index = text.index(after: open)
            }
        }
        return found
    }

    private static func isNameCharacter(_ character: Character) -> Bool {
        guard character.isASCII else { return false }
        return character.isLetter || character.isNumber || character == "_" || character == "-"
    }
}
