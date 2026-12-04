import Foundation
import Testing
@testable import PerchCore

@Suite struct PayloadInputTests {
    @Test func textIsEncodedAsUTF8() throws {
        let input = PayloadInput(format: .text, text: "hello")

        #expect(try input.bytes() == Data("hello".utf8))
    }

    @Test func unicodeSurvivesTextEncoding() throws {
        let input = PayloadInput(format: .text, text: "snowman ☃ bird 🐦")

        #expect(try input.bytes() == Data("snowman ☃ bird 🐦".utf8))
    }

    @Test func emptyTextIsAValidEmptyPayload() throws {
        // Clearing a retained value needs a zero-byte payload, so empty is not an error.
        #expect(try PayloadInput(format: .text, text: "").bytes().isEmpty)
    }

    @Test func validJSONIsSentExactlyAsTyped() throws {
        let typed = #"{"soc": 78.4,   "mode":"charging"}"#
        let input = PayloadInput(format: .json, text: typed)

        // Not reformatted: whitespace and number spelling are the author's business, and
        // reformatting would send something other than what is on screen.
        #expect(try input.bytes() == Data(typed.utf8))
    }

    @Test func malformedJSONIsRejectedBeforeSending() {
        let input = PayloadInput(format: .json, text: #"{"soc": }"#)

        #expect(throws: PayloadInputError.self) { try input.bytes() }
    }

    @Test func jsonErrorDescribesTheProblem() {
        let input = PayloadInput(format: .json, text: #"{"soc": }"#)

        do {
            _ = try input.bytes()
            Issue.record("expected malformed JSON to throw")
        } catch let error as PayloadInputError {
            #expect(error.localizedDescription.localizedCaseInsensitiveContains("json"))
        } catch {
            Issue.record("unexpected error \(error)")
        }
    }

    @Test func hexAcceptsSpacesNewlinesAndPrefix() throws {
        let expected = Data([0x00, 0xFF, 0x10, 0x80])

        #expect(try PayloadInput(format: .hex, text: "00ff1080").bytes() == expected)
        #expect(try PayloadInput(format: .hex, text: "00 FF 10 80").bytes() == expected)
        #expect(try PayloadInput(format: .hex, text: "0x00 0xFF\n0x10 0x80").bytes() == expected)
        #expect(try PayloadInput(format: .hex, text: "00:ff:10:80").bytes() == expected)
    }

    @Test func hexRejectsAnOddNumberOfDigits() {
        #expect(throws: PayloadInputError.self) {
            try PayloadInput(format: .hex, text: "00f").bytes()
        }
    }

    @Test func hexRejectsNonHexCharacters() {
        #expect(throws: PayloadInputError.self) {
            try PayloadInput(format: .hex, text: "00zz").bytes()
        }
    }

    @Test func emptyHexIsAnEmptyPayload() throws {
        #expect(try PayloadInput(format: .hex, text: "  ").bytes().isEmpty)
    }

    @Test func base64RoundTrips() throws {
        let original = Data([0x01, 0x02, 0xFE, 0xFF])
        let input = PayloadInput(format: .base64, text: original.base64EncodedString())

        #expect(try input.bytes() == original)
    }

    @Test func base64IgnoresSurroundingWhitespace() throws {
        let input = PayloadInput(format: .base64, text: "  aGVsbG8=\n")

        #expect(try input.bytes() == Data("hello".utf8))
    }

    @Test func base64RejectsInvalidInput() {
        #expect(throws: PayloadInputError.self) {
            try PayloadInput(format: .base64, text: "not base64!!").bytes()
        }
    }

    @Test func fileInputReadsTheFile() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("PerchPayload-\(UUID().uuidString).bin")
        let contents = Data([0xDE, 0xAD, 0xBE, 0xEF])
        try contents.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        #expect(try PayloadInput(format: .file, text: url.path).bytes() == contents)
    }

    @Test func missingFileErrorNamesThePath() {
        let input = PayloadInput(format: .file, text: "/nonexistent/payload.bin")

        do {
            _ = try input.bytes()
            Issue.record("expected a missing file to throw")
        } catch let error as PayloadInputError {
            #expect(error.localizedDescription.contains("/nonexistent/payload.bin"))
        } catch {
            Issue.record("unexpected error \(error)")
        }
    }

    // Root reads a file whatever its mode, so this test means nothing there.
    @Test(.enabled(if: getuid() != 0, "chmod 000 does not stop root from reading"))
    func aFileWithoutReadPermissionAsksForChoose() throws {
        // A file with no read permission fails the way a typed path does in the sandbox,
        // and the fix in both cases is to pick the file with Choose….
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("PerchPayload-\(UUID().uuidString).bin")
        try Data([1, 2, 3]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)

        let input = PayloadInput(format: .file, text: url.path)

        #expect(throws: PayloadInputError.needsPermission(path: url.path)) {
            try input.bytes()
        }
        #expect(input.validationError == "Perch needs permission to read \(url.lastPathComponent). Use Choose… to pick the file.")
    }

    @Test func oversizedPayloadIsRejectedWithItsSize() {
        let input = PayloadInput(format: .text, text: String(repeating: "x", count: 70 << 20))

        do {
            _ = try input.bytes()
            Issue.record("expected an oversized payload to throw")
        } catch let error as PayloadInputError {
            // The message must say how big it was, or the user cannot judge what to cut.
            #expect(error.localizedDescription.contains("MB") || error.localizedDescription.contains("bytes"))
        } catch {
            Issue.record("unexpected error \(error)")
        }
    }

    @Test func byteCountIsAvailableWithoutThrowing() {
        #expect(PayloadInput(format: .text, text: "hello").estimatedByteCount == 5)
        #expect(PayloadInput(format: .hex, text: "00 ff").estimatedByteCount == 2)
        // An unparseable input has no size yet, which is not an error while typing.
        #expect(PayloadInput(format: .hex, text: "0").estimatedByteCount == nil)
    }
}
