import Foundation

/// Turns payload bytes into something readable.
///
/// JSON first, because that is what device fleets publish; plain text next; a hex dump for
/// anything that is not valid UTF-8, since replacement characters hide what the bytes
/// actually were.
public enum PayloadFormatter {
    /// Payloads larger than this are truncated for display. One 50 MB message must not
    /// stall a frame.
    public static let defaultLimit = 1 << 20

    public static func format(_ payload: Data, limit: Int = PayloadFormatter.defaultLimit) -> FormattedPayload {
        guard !payload.isEmpty else {
            return FormattedPayload(format: .empty, text: "", byteCount: 0)
        }

        let byteCount = payload.count
        let isTruncated = byteCount > limit
        let displayBytes = isTruncated ? payload.prefix(limit) : payload

        guard let text = decodeUTF8(displayBytes, wasTruncated: isTruncated) else {
            return FormattedPayload(
                format: .binary,
                text: hexDump(displayBytes) + (isTruncated ? "\n… truncated at \(limit) of \(byteCount) bytes" : ""),
                isTruncated: isTruncated,
                byteCount: byteCount
            )
        }

        // A truncated payload is a fragment: pretty-printing it would claim a validity it
        // does not have, so show the raw prefix instead.
        if !isTruncated, looksLikeJSON(text) {
            let outcome = prettyPrintJSON(Data(displayBytes))
            if let pretty = outcome.pretty {
                return FormattedPayload(format: .json, text: pretty, byteCount: byteCount)
            }
            return FormattedPayload(
                format: .text,
                text: text,
                parseError: outcome.error,
                byteCount: byteCount
            )
        }

        return FormattedPayload(
            format: .text,
            text: text + (isTruncated ? "\n… truncated at \(limit) of \(byteCount) bytes" : ""),
            isTruncated: isTruncated,
            byteCount: byteCount
        )
    }

    /// Only objects and arrays count. Bare numbers and quoted strings are technically
    /// valid JSON, but telemetry publishes them constantly and wrapping them in a
    /// formatter adds nothing.
    private static func looksLikeJSON(_ text: String) -> Bool {
        guard let first = text.first(where: { !$0.isWhitespace }) else { return false }
        return first == "{" || first == "["
    }

    /// Keys are sorted: JSONSerialization cannot preserve source order, and a stable
    /// order beats an arbitrary one when comparing two messages by eye.
    private static func prettyPrintJSON(_ data: Data) -> (pretty: String?, error: String?) {
        do {
            let object = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
            let pretty = try JSONSerialization.data(
                withJSONObject: object,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            )
            return (String(decoding: pretty, as: UTF8.self), nil)
        } catch {
            return (nil, (error as NSError).localizedDescription)
        }
    }

    /// Decodes strictly: a failure means the payload is not text, which is information.
    ///
    /// Only a payload we truncated ourselves may have its tail shaved to repair a cut
    /// multi-byte character. Shaving unconditionally misreads binary as text — dropping
    /// three bytes from `00 FF FE 80` leaves a lone NUL, which is valid UTF-8.
    private static func decodeUTF8(_ bytes: some DataProtocol, wasTruncated: Bool) -> String? {
        let data = Data(bytes)
        if let exact = String(data: data, encoding: .utf8) { return exact }
        guard wasTruncated else { return nil }
        for shave in 1...3 where data.count > shave {
            if let text = String(data: data.dropLast(shave), encoding: .utf8) { return text }
        }
        return nil
    }

    /// Classic offset / hex / ASCII dump, 16 bytes per line.
    static func hexDump(_ bytes: some DataProtocol) -> String {
        let data = Array(Data(bytes))
        var lines: [String] = []
        lines.reserveCapacity(data.count / 16 + 1)

        for offset in stride(from: 0, to: data.count, by: 16) {
            let slice = data[offset..<min(offset + 16, data.count)]
            let hex = slice.map { String(format: "%02X", $0) }
            let padded = (hex + Array(repeating: "  ", count: 16 - hex.count))
            let left = padded[0..<8].joined(separator: " ")
            let right = padded[8..<16].joined(separator: " ")
            let ascii = slice.map { byte in
                (0x20...0x7E).contains(byte) ? String(UnicodeScalar(byte)) : "."
            }.joined()
            lines.append(String(format: "%08X  %@  %@  |%@|", offset, left, right, ascii))
        }
        return lines.joined(separator: "\n")
    }
}
