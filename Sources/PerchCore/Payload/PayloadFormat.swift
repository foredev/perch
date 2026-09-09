import Foundation

/// How a payload is best displayed.
public enum PayloadFormat: String, Sendable, Equatable, CaseIterable {
    case json
    case text
    case binary
    /// Zero bytes. Its own case because an empty retained payload is how a retained value
    /// is cleared — meaningful, not a failure.
    case empty

    public var label: String {
        switch self {
        case .json: "JSON"
        case .text: "Text"
        case .binary: "Hex"
        case .empty: "Empty"
        }
    }
}

/// A payload prepared for display.
public struct FormattedPayload: Sendable, Equatable {
    public let format: PayloadFormat
    /// Text to show: pretty-printed JSON, the raw text, or a hex dump.
    public let text: String
    /// Present when the payload looked like JSON but would not parse. The raw text is
    /// still in `text`.
    public let parseError: String?
    public let isTruncated: Bool
    /// Size of the original payload, regardless of truncation.
    public let byteCount: Int

    public init(
        format: PayloadFormat,
        text: String,
        parseError: String? = nil,
        isTruncated: Bool = false,
        byteCount: Int
    ) {
        self.format = format
        self.text = text
        self.parseError = parseError
        self.isTruncated = isTruncated
        self.byteCount = byteCount
    }

    /// One short line for a table cell.
    public var preview: String {
        let collapsed = text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
        let squeezed = collapsed.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        return squeezed.count > 200 ? String(squeezed.prefix(199)) + "…" : squeezed
    }
}
