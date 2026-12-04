import Foundation

/// How the compose panel's text is turned into payload bytes.
public enum PayloadInputFormat: String, Sendable, CaseIterable, Equatable {
    case text
    case json
    case hex
    case base64
    /// The text is a path; the file's contents are the payload.
    case file

    public var label: String {
        switch self {
        case .text: "Text"
        case .json: "JSON"
        case .hex: "Hex"
        case .base64: "Base64"
        case .file: "File"
        }
    }
}

public enum PayloadInputError: Error, LocalizedError, Sendable, Equatable {
    case invalidJSON(String)
    case oddHexDigitCount(Int)
    case invalidHexCharacter(Character)
    case invalidBase64
    case unreadableFile(path: String, reason: String)
    /// The sandbox refused a typed path. Only a file picked with Choose… is readable.
    case needsPermission(path: String)
    case tooLarge(bytes: Int, limit: Int)

    public var errorDescription: String? {
        switch self {
        case let .invalidJSON(reason):
            "Not valid JSON: \(reason)"
        case let .oddHexDigitCount(count):
            "Hex needs an even number of digits; found \(count)"
        case let .invalidHexCharacter(character):
            "'\(character)' is not a hex digit"
        case .invalidBase64:
            "Not valid base64"
        case let .unreadableFile(path, reason):
            "Could not read \(path): \(reason)"
        case let .needsPermission(path):
            "Perch needs permission to read \(FileReference(path: path).displayName). Use Choose… to pick the file."
        case let .tooLarge(bytes, limit):
            "Payload is \(bytes / (1 << 20)) MB; the limit is \(limit / (1 << 20)) MB"
        }
    }
}

/// The payload being composed, before it is bytes.
public struct PayloadInput: Sendable, Equatable {
    /// Refuses to build a payload larger than this. Brokers reject huge messages anyway,
    /// and a mistyped file path should not try to send a disk image.
    public static let sizeLimit = 64 << 20

    public var format: PayloadInputFormat
    public var text: String

    public init(format: PayloadInputFormat = .text, text: String = "") {
        self.format = format
        self.text = text
    }

    public func bytes() throws -> Data {
        let data = try rawBytes()
        guard data.count <= PayloadInput.sizeLimit else {
            throw PayloadInputError.tooLarge(bytes: data.count, limit: PayloadInput.sizeLimit)
        }
        return data
    }

    /// Size for display while typing. Nil when the input is not yet parseable, which is
    /// normal mid-edit and not an error.
    public var estimatedByteCount: Int? {
        try? rawBytes().count
    }

    /// Non-nil while the input cannot be sent, for inline validation.
    public var validationError: String? {
        do {
            _ = try bytes()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func rawBytes() throws -> Data {
        switch format {
        case .text:
            return Data(text.utf8)

        case .json:
            let data = Data(text.utf8)
            guard !data.isEmpty else { return data }
            do {
                _ = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
            } catch {
                throw PayloadInputError.invalidJSON((error as NSError).localizedDescription)
            }
            // Sent exactly as typed: reformatting would publish something other than what
            // is on screen.
            return data

        case .hex:
            return try Self.parseHex(text)

        case .base64:
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return Data() }
            guard let data = Data(base64Encoded: trimmed, options: [.ignoreUnknownCharacters]),
                  // ignoreUnknownCharacters would happily accept "not base64!!" as a few
                  // stray bytes, so require the input to be made of base64 characters.
                  trimmed.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "+" || $0 == "/" || $0 == "=" || $0.isWhitespace })
            else {
                throw PayloadInputError.invalidBase64
            }
            return data

        case .file:
            let path = text.trimmingCharacters(in: .whitespacesAndNewlines)
            do {
                return try Data(contentsOf: URL(fileURLWithPath: path))
            } catch {
                // In the sandbox a typed path is unreadable even when the file is there;
                // only a file picked with Choose… carries permission for this session.
                if FileAccessError.isPermissionDenied(error) {
                    throw PayloadInputError.needsPermission(path: path)
                }
                throw PayloadInputError.unreadableFile(path: path, reason: (error as NSError).localizedDescription)
            }
        }
    }

    /// Accepts spaces, newlines, colons and `0x` prefixes, because that is how hex is
    /// pasted from documentation and logs.
    static func parseHex(_ text: String) throws -> Data {
        var digits: [Character] = []
        var iterator = Array(text).makeIterator()
        var pending: Character?

        while let character = pending ?? iterator.next() {
            pending = nil
            if character.isWhitespace || character == ":" || character == "," || character == "-" {
                continue
            }
            if character == "0" {
                if let next = iterator.next() {
                    if next == "x" || next == "X" { continue }
                    digits.append(character)
                    pending = next
                    continue
                }
                digits.append(character)
                continue
            }
            guard character.isHexDigit else {
                throw PayloadInputError.invalidHexCharacter(character)
            }
            digits.append(character)
        }

        guard digits.count % 2 == 0 else {
            throw PayloadInputError.oddHexDigitCount(digits.count)
        }

        var bytes = [UInt8]()
        bytes.reserveCapacity(digits.count / 2)
        for index in stride(from: 0, to: digits.count, by: 2) {
            let pair = String(digits[index]) + String(digits[index + 1])
            guard let byte = UInt8(pair, radix: 16) else {
                throw PayloadInputError.invalidHexCharacter(digits[index])
            }
            bytes.append(byte)
        }
        return Data(bytes)
    }
}
