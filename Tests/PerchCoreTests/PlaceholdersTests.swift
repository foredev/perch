import Foundation
import Testing
@testable import PerchCore

@Suite struct PlaceholderNameTests {
    @Test func namesAreFoundInOrderOfFirstAppearance() {
        let names = Placeholders.names(in: ["devices/{device}/{action}", #"{"to":"{device}","n":{count}}"#])

        #expect(names == ["device", "action", "count"])
    }

    @Test func letterDigitUnderscoreAndDashAreAllowedInANameAndNothingElse() {
        #expect(Placeholders.names(in: "{a_b-1}") == ["a_b-1"])
        #expect(Placeholders.names(in: "{a b}").isEmpty)
        #expect(Placeholders.names(in: "{a.b}").isEmpty)
        #expect(Placeholders.names(in: "{}").isEmpty)
        #expect(Placeholders.names(in: "{ä}").isEmpty)
    }

    @Test func jsonIsNeverReadAsAPlaceholder() {
        // The point of the narrow name syntax: braces around quotes, colons and spaces are
        // JSON, not slots.
        #expect(Placeholders.names(in: #"{"a":1}"#).isEmpty)
        #expect(Placeholders.names(in: #"{"nested":{"b":[1,2]}}"#).isEmpty)
        #expect(Placeholders.names(in: "{ }").isEmpty)
        #expect(Placeholders.names(in: "[{},{}]").isEmpty)
    }

    @Test func aPlaceholderInsideJSONIsFound() {
        #expect(Placeholders.names(in: #"{"device":"{device}","level":{level}}"#) == ["device", "level"])
    }

    @Test func aStrayOpeningBraceDoesNotHideTheNextPlaceholder() {
        #expect(Placeholders.names(in: "{{name}}") == ["name"])
        #expect(Placeholders.names(in: "{ {name}") == ["name"])
    }
}

@Suite struct PlaceholderResolveTests {
    @Test func filledPlaceholdersAreReplaced() {
        let resolved = Placeholders.resolve("devices/{device}/cmd/{device}", values: ["device": "unit-7"])

        #expect(resolved == "devices/unit-7/cmd/unit-7")
    }

    @Test func missingAndEmptyValuesStayVisible() {
        let resolved = Placeholders.resolve("{a}/{b}/{c}", values: ["a": "1", "b": ""])

        #expect(resolved == "1/{b}/{c}")
    }

    @Test func jsonAroundPlaceholdersIsLeftAlone() {
        let resolved = Placeholders.resolve(#"{"level":{level},"on":true}"#, values: ["level": "3"])

        #expect(resolved == #"{"level":3,"on":true}"#)
    }

    @Test func textWithoutPlaceholdersIsUnchanged() {
        #expect(Placeholders.resolve("plain/topic", values: ["x": "y"]) == "plain/topic")
    }
}

@Suite struct PlaceholderMatchTests {
    private let template = "a/b/{device}/control"

    @Test func theExactTopicMatches() {
        #expect(Placeholders.match(template: template, topic: "a/b/X/control") == ["device": "X"])
    }

    @Test func theDeviceNodeItselfMatches() {
        // Selecting a device in the tree: the topic ends once the device is known.
        #expect(Placeholders.match(template: template, topic: "a/b/X") == ["device": "X"])
    }

    @Test func aSiblingMessageMatches() {
        #expect(Placeholders.match(template: template, topic: "a/b/X/log") == ["device": "X"])
    }

    @Test func aDescendantMatches() {
        #expect(Placeholders.match(template: template, topic: "a/b/X/control/ack") == ["device": "X"])
    }

    @Test func aLiteralMismatchBeforeCaptureFails() {
        #expect(Placeholders.match(template: template, topic: "a/c/X") == nil)
        #expect(Placeholders.match(template: template, topic: "z/b/X/control") == nil)
    }

    @Test func runningOutBeforeEveryPlaceholderIsCapturedFails() {
        #expect(Placeholders.match(template: template, topic: "a/b") == nil)
        #expect(Placeholders.match(template: "site/{site}/{device}/cmd", topic: "site/north") == nil)
    }

    @Test func aMismatchBetweenPlaceholdersFails() {
        let template = "site/{site}/devices/{device}"

        #expect(Placeholders.match(template: template, topic: "site/north/devices/X") == ["site": "north", "device": "X"])
        #expect(Placeholders.match(template: template, topic: "site/north/sensors/X") == nil)
    }

    @Test func theSameNameMustCaptureTheSameValue() {
        #expect(Placeholders.match(template: "{id}/x/{id}", topic: "7/x/7") == ["id": "7"])
        #expect(Placeholders.match(template: "{id}/x/{id}", topic: "7/x/8") == nil)
    }

    @Test func anEmptyLevelDoesNotFillAPlaceholder() {
        #expect(Placeholders.match(template: "a/{device}/cmd", topic: "a//cmd") == nil)
    }

    @Test func aPlaceholderCanShareALevelWithText() {
        #expect(Placeholders.match(template: "devices/unit-{n}/cmd", topic: "devices/unit-7/status") == ["n": "7"])
        #expect(Placeholders.match(template: "devices/unit-{n}/cmd", topic: "devices/pump-7/status") == nil)
        #expect(Placeholders.match(template: "{site}.{room}/cmd", topic: "north.kitchen") == ["site": "north", "room": "kitchen"])
    }

    @Test func aTemplateWithoutPlaceholdersMatchesOnlyItself() {
        #expect(Placeholders.match(template: "a/b", topic: "a/b") == [:])
        #expect(Placeholders.match(template: "a/b", topic: "a") == nil)
        #expect(Placeholders.match(template: "a/b", topic: "a/c") == nil)
    }

    @Test func aTemplateCanStartWithAPlaceholder() {
        #expect(Placeholders.match(template: "{device}/set", topic: "lamp/state") == ["device": "lamp"])
    }
}

@Suite struct SiblingFilterTests {
    @Test func aTopicWidensToItsParent() {
        #expect(TopicFilter.siblings(of: "devices/unit-7/cmd") == "devices/unit-7/#")
    }

    @Test func aSingleLevelTopicStaysAsItIs() {
        #expect(TopicFilter.siblings(of: "status") == "status")
    }

    @Test func theFilterCoversTheTopicAndItsSiblings() {
        let filter = TopicFilter(TopicFilter.siblings(of: "devices/unit-7/cmd"))

        #expect(filter.matches("devices/unit-7/cmd"))
        #expect(filter.matches("devices/unit-7/ack"))
        #expect(!filter.matches("devices/unit-8/ack"))
    }
}
