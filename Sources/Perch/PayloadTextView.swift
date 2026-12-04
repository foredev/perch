import AppKit
import PerchCore
import SwiftUI

/// Read-only, selectable payload text, backed by NSTextView.
///
/// A SwiftUI Text with textSelection in a two-axis scroll view could not be selected
/// reliably, and a long single-line payload ran off the side with no way to see or copy
/// the rest. NSTextView gives drag selection, ⌘A, ⌘C and ⌘F, and wraps long lines.
struct PayloadTextView: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false

        guard let textView = scrollView.documentView as? NSTextView else { return scrollView }
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.drawsBackground = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.textContainerInset = NSSize(width: 6, height: 8)
        textView.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize(for: .small) + 1, weight: .regular)
        textView.textColor = .labelColor
        // Wrap at the view's width, breaking anywhere: hex and base64 have no spaces.
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineBreakMode = .byCharWrapping
        textView.string = text
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView,
              textView.string != text
        else { return }
        textView.string = text
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.scrollToBeginningOfDocument(nil)
    }
}

extension MessageDetail {
    /// The payload as someone would paste it: the bytes as received when they are text,
    /// unformatted, so JSON pastes exactly as it was sent; hex otherwise.
    var copyablePayload: String {
        if let text = String(data: rawPayload, encoding: .utf8) { return text }
        return rawPayload.map { String(format: "%02X", $0) }.joined()
    }
}

enum Pasteboard {
    static func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }
}
