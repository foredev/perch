import PerchCore
import SwiftUI

/// The selected message: its payload, formatted, plus its MQTT 5 properties.
struct PayloadView: View {
    let detail: MessageDetail
    @State private var forcedFormat: PayloadFormat?

    private var shown: FormattedPayload {
        switch forcedFormat {
        case .none, .some(detail.payload.format):
            detail.payload
        case .some(.binary):
            FormattedPayload(
                format: .binary,
                text: PayloadFormatter.hexDump(detail.rawPayload.prefix(PayloadFormatter.defaultLimit)),
                isTruncated: detail.rawPayload.count > PayloadFormatter.defaultLimit,
                byteCount: detail.rawPayload.count
            )
        case .some(.text):
            FormattedPayload(
                format: .text,
                text: String(decoding: detail.rawPayload.prefix(PayloadFormatter.defaultLimit), as: UTF8.self),
                isTruncated: detail.rawPayload.count > PayloadFormatter.defaultLimit,
                byteCount: detail.rawPayload.count
            )
        case .some(.json), .some(.empty):
            detail.payload
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()

            if detail.payload.format == .empty {
                Placeholder(
                    icon: "square.dashed",
                    title: "Empty payload",
                    detail: "Zero bytes. A retained empty payload clears a retained value."
                )
            } else {
                // A ScrollView with both axes centres content smaller than the viewport.
                // maxWidth/maxHeight cannot fix it: inside a scroll view the proposal is
                // unbounded, so .infinity resolves to the text's own size. The viewport
                // dimensions have to come from outside, as a minimum on the content.
                GeometryReader { viewport in
                    ScrollView([.vertical, .horizontal]) {
                        Text(shown.text)
                            .font(.system(.callout, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(10)
                            .frame(
                                minWidth: viewport.size.width,
                                minHeight: viewport.size.height,
                                alignment: .topLeading
                            )
                    }
                }
            }

            if let error = detail.payload.parseError {
                Divider()
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(8)
            }

            if !detail.properties.isEmpty {
                Divider()
                propertiesList
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(detail.topic)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .lineLimit(2)
                Spacer(minLength: 4)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(detail.topic, forString: .string)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.plain)
                .help("Copy topic")
            }

            HStack(spacing: 8) {
                Text("QoS \(detail.qos.rawValue)")
                if detail.retained {
                    Label("Retained", systemImage: "pin.fill").foregroundStyle(.orange)
                }
                Text(ByteCountFormatStyle(style: .memory, allowedUnits: .all, spellsOutZero: false)
                    .format(Int64(detail.payload.byteCount)))
                if detail.payload.isTruncated {
                    Text("truncated").foregroundStyle(.orange)
                }
                Spacer()
                Picker("", selection: $forcedFormat) {
                    Text("Auto").tag(PayloadFormat?.none)
                    Text("Text").tag(PayloadFormat?.some(.text))
                    Text("Hex").tag(PayloadFormat?.some(.binary))
                }
                .pickerStyle(.segmented)
                .frame(width: 160)
                .help("Override how the payload is displayed")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(10)
    }

    private var propertiesList: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("MQTT 5 properties").font(.caption).foregroundStyle(.secondary)
            ForEach(Array(detail.properties.displayPairs.enumerated()), id: \.offset) { _, pair in
                HStack(alignment: .top, spacing: 6) {
                    Text(pair.name)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(width: 130, alignment: .leading)
                    Text(pair.value)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
    }
}

private extension NSPasteboard.PasteboardType {
    static let string = NSPasteboard.PasteboardType.string
}

private extension NSPasteboard {
    func setString(_ value: String, forString type: NSPasteboard.PasteboardType) {
        setString(value, forType: type)
    }
}
