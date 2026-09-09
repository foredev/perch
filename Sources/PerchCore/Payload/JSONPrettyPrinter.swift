import Foundation

/// Re-indents JSON without reinterpreting it.
///
/// `JSONSerialization` round-trips numbers through `Double` and cannot preserve key order,
/// so `{"soc":78.4}` comes back as `78.400000000000006` and a device's fields get sorted
/// into an order it never sent. For a tool whose job is showing what was published, both
/// are wrong. This scanner copies every token verbatim and only changes whitespace.
///
/// Validity is still established by `JSONSerialization` before this runs, so malformed
/// input is reported as a parse error rather than silently re-indented.
enum JSONPrettyPrinter {
    static func prettyPrint(_ text: String, indent: String = "  ") -> String {
        var output = ""
        output.reserveCapacity(text.count + text.count / 4)

        var depth = 0
        var insideString = false
        var isEscaped = false
        // Tracks whether the container just opened is still empty, so `{}` and `[]` stay
        // on one line instead of becoming three.
        var pendingOpen = false

        func newline(_ level: Int) {
            output.append("\n")
            output.append(String(repeating: indent, count: level))
        }

        for character in text {
            if insideString {
                output.append(character)
                if isEscaped {
                    isEscaped = false
                } else if character == "\\" {
                    isEscaped = true
                } else if character == "\"" {
                    insideString = false
                }
                continue
            }

            switch character {
            case "\"":
                if pendingOpen {
                    newline(depth)
                    pendingOpen = false
                }
                insideString = true
                output.append(character)

            case "{", "[":
                if pendingOpen {
                    newline(depth)
                }
                output.append(character)
                depth += 1
                pendingOpen = true

            case "}", "]":
                depth -= 1
                if pendingOpen {
                    // Empty container: leave it compact.
                    pendingOpen = false
                } else {
                    newline(depth)
                }
                output.append(character)

            case ",":
                output.append(character)
                newline(depth)

            case ":":
                output.append(character)
                output.append(" ")

            case " ", "\t", "\n", "\r":
                // Drop the source's own whitespace; indentation is ours to decide.
                break

            default:
                if pendingOpen {
                    newline(depth)
                    pendingOpen = false
                }
                output.append(character)
            }
        }

        return output
    }
}
