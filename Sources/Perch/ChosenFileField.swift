import PerchCore
import SwiftUI

/// A file chosen with an open panel: its name, the full path beneath, Choose… and a
/// remove button.
///
/// Shown, never typed. Under the App Sandbox a typed path cannot be opened; only a file
/// picked in the open panel comes with permission to read it.
struct ChosenFileField: View {
    let title: String
    /// The chosen file's path, or nil or empty for none.
    let path: String?
    /// Tooltip for the remove button, e.g. "Remove the client key".
    let removeHelp: String
    let choose: () -> Void
    let remove: () -> Void

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                if let path, !path.isEmpty {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(FileReference(path: path).displayName)
                            .font(.system(.callout, design: .monospaced))
                        Text(path)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(path)

                    Button("Choose…", action: choose)
                    Button(action: remove) {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help(removeHelp)
                } else {
                    Text("None").foregroundStyle(.tertiary)
                    Button("Choose…", action: choose)
                }
            }
        }
    }
}
