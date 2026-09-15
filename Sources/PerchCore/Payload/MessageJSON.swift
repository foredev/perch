import Foundation

/// One message as a JSON object, for the clipboard.
///
/// The fields are the stream table's columns in the order they appear there, so a copied
/// row reads like the row it came from. Everything is copied in full: the inspector
/// truncates a huge payload for display, but a clipboard that silently dropped bytes
/// would be worse than useless in a bug report.
public enum MessageJSON {
    public static func encode(_ detail: MessageDetail) -> String {
        let indent = "  "
        var lines = [
            "\(indent)\"time\": \(quoted(timestamp(detail.timestamp))),",
            "\(indent)\"topic\": \(quoted(detail.topic)),",
            "\(indent)\"qos\": \(detail.qos.rawValue),",
            "\(indent)\"retained\": \(detail.retained),",
            "\(indent)\"size\": \(detail.rawPayload.count),",
        ]

        switch payload(detail.rawPayload) {
        case .nested(let json):
            lines.append("\(indent)\"payload\": \(reindent(json, under: indent))")
        case .string(let text):
            lines.append("\(indent)\"payload\": \(quoted(text))")
        case .base64(let text):
            lines.append("\(indent)\"payload\": \(quoted(text)),")
            lines.append("\(indent)\"payloadEncoding\": \"base64\"")
        }

        return "{\n" + lines.joined(separator: "\n") + "\n}"
    }

    private enum Payload {
        /// Valid JSON, embedded as itself rather than as an escaped string.
        case nested(String)
        case string(String)
        case base64(String)
    }

    private static func payload(_ bytes: Data) -> Payload {
        guard !bytes.isEmpty else { return .string("") }
        guard let text = String(data: bytes, encoding: .utf8) else {
            return .base64(bytes.base64EncodedString())
        }
        // Nesting is only safe for something that parses. Anything else — a bare number,
        // a truncated object — goes in as a string, which is always valid.
        guard let first = text.first(where: { !$0.isWhitespace }), first == "{" || first == "[",
              (try? JSONSerialization.jsonObject(with: bytes)) != nil
        else {
            return .string(text)
        }
        return .nested(JSONPrettyPrinter.prettyPrint(text))
    }

    /// Pushes every line but the first across, so the nested payload sits under its key.
    private static func reindent(_ json: String, under indent: String) -> String {
        json.split(separator: "\n", omittingEmptySubsequences: false)
            .enumerated()
            .map { $0.offset == 0 ? String($0.element) : indent + $0.element }
            .joined(separator: "\n")
    }

    /// Local time with an offset: the same clock the table shows, still unambiguous.
    private static func timestamp(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: .current)
            .year().month().day()
            .dateSeparator(.dash)
            .dateTimeSeparator(.standard)
            .time(includingFractionalSeconds: true)
            .timeZone(separator: .colon))
    }

    private static func quoted(_ text: String) -> String {
        // JSONSerialization escapes strings exactly as JSON requires; a hand-rolled
        // escaper would miss a control character sooner or later.
        guard let data = try? JSONSerialization.data(withJSONObject: [text]),
              let array = String(data: data, encoding: .utf8)
        else {
            return "\"\""
        }
        return String(array.dropFirst().dropLast())
    }
}
