import Foundation
import Testing
@testable import PerchCore

@Suite struct PayloadFormatterTests {
    private func format(_ text: String) -> FormattedPayload {
        PayloadFormatter.format(Data(text.utf8))
    }

    @Test func objectIsDetectedAsJSON() {
        let result = format(#"{"soc":78.4,"mode":"charging"}"#)

        #expect(result.format == .json)
        #expect(result.parseError == nil)
    }

    @Test func arrayIsDetectedAsJSON() {
        #expect(format("[1,2,3]").format == .json)
    }

    @Test func bareNumberIsTreatedAsText() {
        // Telemetry publishes bare numbers constantly; calling them JSON would wrap a
        // plain value in a formatter that adds nothing.
        #expect(format("42").format == .text)
        #expect(format("78.4").format == .text)
    }

    @Test func bareWordIsText() {
        #expect(format("charging").format == .text)
    }

    @Test func jsonIsPrettyPrintedWithIndentation() {
        let result = format(#"{"a":{"b":1}}"#)

        #expect(result.text.contains("\n"))
        #expect(result.text.contains("  "))
        #expect(result.text.contains("\"b\""))
    }

    @Test func invalidJSONFallsBackToTextAndKeepsEveryByte() {
        let raw = #"{"soc":78.4,"#
        let result = format(raw)

        #expect(result.format == .text)
        // The raw text must survive: a parse failure is not a reason to hide the payload.
        #expect(result.text == raw)
    }

    @Test func invalidJSONReportsTheParseError() {
        let result = format(#"{"soc":}"#)

        #expect(result.parseError != nil)
        #expect(result.parseError?.isEmpty == false)
    }

    @Test func emptyPayloadIsItsOwnFormat() {
        let result = PayloadFormatter.format(Data())

        // An empty retained payload is how retained values are cleared: meaningful, not an error.
        #expect(result.format == .empty)
        #expect(result.text.isEmpty)
    }

    @Test func nonUTF8BytesBecomeAHexDump() {
        let result = PayloadFormatter.format(Data([0x00, 0xFF, 0xFE, 0x80]))

        #expect(result.format == .binary)
        // Never replacement characters: they hide what the bytes actually were.
        #expect(!result.text.contains("\u{FFFD}"))
    }

    @Test func hexDumpShowsOffsetsBytesAndASCII() {
        let payload = Data([0x48, 0x69, 0x00, 0xFF] + Array(repeating: UInt8(0x41), count: 20))
        let result = PayloadFormatter.format(payload)

        #expect(result.format == .binary)
        #expect(result.text.contains("00000000"))
        #expect(result.text.localizedCaseInsensitiveContains("48 69"))
        // Printable bytes appear in the ASCII gutter, unprintable ones as dots.
        #expect(result.text.contains("Hi.."))
    }

    @Test func crlfAndTabsSurviveTextDisplay() {
        let result = format("line1\r\nline2\tend")

        #expect(result.format == .text)
        #expect(result.text.contains("\r\n"))
        #expect(result.text.contains("\t"))
    }

    @Test func oversizedPayloadIsTruncatedWithAMarker() {
        let payload = Data(repeating: 0x41, count: 2 << 20)

        let result = PayloadFormatter.format(payload)

        #expect(result.isTruncated)
        #expect(result.text.count < 2 << 20)
        #expect(result.text.localizedCaseInsensitiveContains("truncated"))
        #expect(result.byteCount == 2 << 20)
    }

    @Test func truncationDoesNotSplitAMultiByteCharacter() {
        // A payload of 3-byte characters, cut at a limit that lands mid-character.
        let single = "☃"
        let payload = Data(String(repeating: single, count: 100).utf8)

        let result = PayloadFormatter.format(payload, limit: 50)

        #expect(result.isTruncated)
        // Cutting mid-character would produce a replacement character.
        #expect(!result.text.contains("\u{FFFD}"))
    }

    @Test func aTruncatedJSONPayloadIsNotClaimedToBeValidJSON() {
        let payload = Data(("[" + String(repeating: "1,", count: 900_000) + "1]").utf8)

        let result = PayloadFormatter.format(payload, limit: 4_096)

        #expect(result.isTruncated)
        // Pretty-printing a fragment would be a lie; show the raw prefix instead.
        #expect(result.format != .json)
    }

    @Test func hugeSingleLinePayloadFormatsQuickly() {
        let payload = Data(String(repeating: "x", count: 5 << 20).utf8)

        let start = ContinuousClock.now
        let result = PayloadFormatter.format(payload)
        let seconds = Double((ContinuousClock.now - start) / .seconds(1))

        #expect(result.isTruncated)
        // One 5 MB message must not stall a frame.
        #expect(seconds < 0.25, "formatting took \(seconds)s")
    }

    @Test func numbersArePrintedExactlyAsPublished() {
        // JSONSerialization round-trips numbers through Double: 78.4 comes back as
        // 78.400000000000006, inventing precision the payload never had. A tool for
        // inspecting messages must show what was actually sent.
        let result = format(#"{"soc":78.4}"#)

        #expect(result.format == .json)
        #expect(result.text.contains("78.4"))
        #expect(!result.text.contains("78.400000000000006"))
    }

    @Test func largeIntegersKeepEveryDigit() {
        let result = format(#"{"id":12345678901234567890}"#)

        #expect(result.text.contains("12345678901234567890"))
    }

    @Test func exponentNotationIsLeftAlone() {
        let result = format(#"{"w":1.42e3}"#)

        #expect(result.text.contains("1.42e3"))
    }

    @Test func keyOrderIsPreserved() {
        // Sorting keys reorders a device's payload into something it never sent, which
        // makes two messages harder to compare, not easier.
        let result = format(#"{"zebra":1,"ant":2,"moose":3}"#)

        let zebra = try! #require(result.text.range(of: "zebra"))
        let ant = try! #require(result.text.range(of: "ant"))
        #expect(zebra.lowerBound < ant.lowerBound)
    }

    @Test func stringEscapesAndUnicodeSurvive() {
        let raw = "{\"path\":\"a\\/b\",\"emoji\":\"\u{1F426}\",\"quote\":\"say \\\"hi\\\"\",\"tab\":\"x\\ty\"}"
        let result = PayloadFormatter.format(Data(raw.utf8))

        #expect(result.format == .json)
        #expect(result.text.contains("\u{1F426}"))
        // Escapes must survive verbatim: re-encoding them changes what was published.
        #expect(result.text.contains("\\\"hi\\\""))
        #expect(result.text.contains("\\t"))
    }

    @Test func nestedStructureIsIndentedByDepth() {
        let result = format(#"{"a":{"b":[1,{"c":2}]}}"#)

        #expect(result.text.contains("\n  \"a\""))
        #expect(result.text.contains("\n    \"b\""))
        #expect(result.format == .json)
    }

    @Test func bracesInsideStringsDoNotAffectIndentation() {
        let result = format(#"{"text":"{not a brace}","n":1}"#)

        #expect(result.format == .json)
        // A naive character scanner would indent on the brace inside the string.
        #expect(result.text.contains(#""{not a brace}""#))
        #expect(result.text.contains("\n  \"n\""))
    }

    @Test func emptyObjectsAndArraysStayCompact() {
        let result = format(#"{"a":{},"b":[]}"#)

        #expect(result.text.contains("{}"))
        #expect(result.text.contains("[]"))
    }

    @Test func previewIsSingleLineAndShort() {
        let result = format("{\n  \"a\": 1,\n  \"b\": 2\n}")

        let preview = result.preview
        #expect(!preview.contains("\n"))
        #expect(preview.count <= 200)
    }

    @Test func previewOfBinaryIsHexNotGarbage() {
        let preview = PayloadFormatter.format(Data([0x00, 0xFF, 0x10])).preview

        #expect(!preview.contains("\u{FFFD}"))
        #expect(preview.localizedCaseInsensitiveContains("00"))
    }
}
