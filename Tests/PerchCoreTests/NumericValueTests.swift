import Foundation
import Testing
@testable import PerchCore

@Suite struct NumericExtractionTests {
    private func value(_ text: String, path: String? = nil) -> Double? {
        NumericValue.extract(from: Data(text.utf8), path: path)
    }

    @Test func bareIntegerAndDecimalPayloadsAreNumeric() {
        #expect(value("42") == 42)
        #expect(value("78.4") == 78.4)
        #expect(value("0") == 0)
    }

    @Test func negativeAndExponentFormsWork() {
        #expect(value("-17.5") == -17.5)
        #expect(value("1.42e3") == 1420)
        #expect(value("-2E-2") == -0.02)
    }

    @Test func whitespaceAroundABareNumberIsTolerated() {
        // Devices pad payloads with newlines more often than anyone would like.
        #expect(value("  78.4\n") == 78.4)
    }

    @Test func nonNumericTextIsNotNumeric() {
        #expect(value("charging") == nil)
        #expect(value("78.4 kW") == nil)
        #expect(value("") == nil)
    }

    @Test func binaryPayloadIsNotNumeric() {
        #expect(NumericValue.extract(from: Data([0x00, 0xFF, 0xFE]), path: nil) == nil)
    }

    @Test func topLevelJSONFieldIsExtracted() {
        #expect(value(#"{"soc":78.4,"mode":"charging"}"#, path: "soc") == 78.4)
    }

    @Test func nestedPathIsExtracted() {
        let payload = #"{"nested":{"cells":[3.71,3.69,3.72]}}"#

        #expect(value(payload, path: "nested.cells.0") == 3.71)
        #expect(value(payload, path: "nested.cells.2") == 3.72)
    }

    @Test func missingPathYieldsNil() {
        #expect(value(#"{"soc":78.4}"#, path: "power") == nil)
        #expect(value(#"{"soc":78.4}"#, path: "soc.deeper") == nil)
        #expect(value(#"{"cells":[1,2]}"#, path: "cells.9") == nil)
    }

    @Test func booleanFieldsAreNotNumbers() {
        // JSONSerialization hands back booleans as NSNumber; plotting true as 1 would
        // invent a measurement.
        #expect(value(#"{"ok":true}"#, path: "ok") == nil)
        #expect(value(#"{"ok":false}"#, path: "ok") == nil)
    }

    @Test func aNumericStringIsNotANumber() {
        // "78.4" is text. Coercing it would silently turn a string field into a series.
        #expect(value(#"{"soc":"78.4"}"#, path: "soc") == nil)
    }

    @Test func nullIsNotANumber() {
        #expect(value(#"{"soc":null}"#, path: "soc") == nil)
    }

    @Test func aBarePayloadIgnoresAPath() {
        // A bare number has no fields; asking for one should not resurrect it.
        #expect(value("42", path: "soc") == nil)
        #expect(value("42", path: nil) == 42)
    }
}

@Suite struct NumericPathDiscoveryTests {
    private func paths(_ text: String) -> [String] {
        NumericValue.numericPaths(in: Data(text.utf8))
    }

    @Test func bareNumberOffersTheWholePayload() {
        // One unnamed series: the payload itself.
        #expect(paths("78.4") == [NumericValue.wholePayloadPath])
    }

    @Test func flatObjectOffersEachNumericField() {
        #expect(paths(#"{"soc":78.4,"w":1420,"mode":"charging"}"#) == ["soc", "w"])
    }

    @Test func nestedObjectsOfferDottedPaths() {
        #expect(paths(#"{"a":{"b":1,"c":{"d":2}}}"#) == ["a.b", "a.c.d"])
    }

    @Test func arraysOfferIndexedPaths() {
        #expect(paths(#"{"cells":[3.71,3.69]}"#) == ["cells.0", "cells.1"])
    }

    @Test func nonNumericFieldsAreNotOffered() {
        #expect(paths(#"{"mode":"charging","ok":true,"nothing":null}"#).isEmpty)
    }

    @Test func pathsAreSortedForAStablePicker() {
        // The picker must not reshuffle as payloads arrive.
        #expect(paths(#"{"zebra":1,"ant":2,"moose":3}"#) == ["ant", "moose", "zebra"])
    }

    @Test func shallowFieldsComeBeforeNestedOnes() {
        // Plain alphabetical order offered "cells.0" ahead of "soc", so the chart opened
        // on a battery cell instead of the state of charge. A top-level field is nearly
        // always the one wanted.
        let discovered = paths(#"{"soc":78.4,"w":1420,"cells":[3.71,3.69]}"#)

        #expect(discovered == ["soc", "w", "cells.0", "cells.1"])
    }

    @Test func withinADepthOrderIsAlphabetical() {
        #expect(paths(#"{"b":{"y":1,"x":2},"a":3}"#) == ["a", "b.x", "b.y"])
    }

    @Test func nonJSONPayloadOffersNothing() {
        #expect(paths("charging").isEmpty)
        #expect(paths("").isEmpty)
    }

    @Test func aPathologicalPayloadStopsAtTheDepthLimit() {
        // A deeply nested payload must not produce an unusable picker.
        var payload = "1"
        for _ in 0..<40 { payload = "{\"a\":\(payload)}" }

        let discovered = paths(payload)

        #expect(discovered.count <= 1)
        if let only = discovered.first {
            #expect(only.components(separatedBy: ".").count <= NumericValue.maximumDepth)
        }
    }

    @Test func aWidePayloadIsCappedInCount() {
        let fields = (0..<500).map { "\"f\($0)\":\($0)" }.joined(separator: ",")

        let discovered = paths("{\(fields)}")

        // Hundreds of entries would make the picker useless; a cap keeps it navigable.
        #expect(discovered.count <= NumericValue.maximumPaths)
    }
}
