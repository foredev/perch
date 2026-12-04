import PerchCore
import SwiftUI

/// Publishing from outside the composer: the topic tree, the message stream and the
/// command list. RootView provides it, so they all open the same panel, share one
/// retained-message confirmation, and report a failed send the same way.
///
/// Every send names its broker explicitly rather than using whichever is selected: a
/// menu opened on one broker must not publish to another if the selection moves.
struct PublishActions {
    /// Shows the publish panel. Callers change the broker's draft first.
    let open: () -> Void
    /// Sends a command with the values a topic supplied, confirming first if retained.
    let sendCommand: (CommandMatch, UUID) -> Void
    /// Sends a received message again: same topic, payload and QoS, never retained.
    let resend: (MessageDetail, UUID) -> Void
}

extension EnvironmentValues {
    @Entry var publishActions: PublishActions?
}

/// What the retained-message confirmation says. Shared by the composer and the command
/// menus, so the warning reads the same wherever a retained send starts.
enum RetainedConfirmation {
    static let title = "Publish as a retained message?"

    static func message(topic: String, isEmpty: Bool) -> String {
        isEmpty
            ? "An empty retained payload clears the retained value on \(topic)."
            : "The broker will keep this on \(topic) and send it to every future subscriber."
    }
}
