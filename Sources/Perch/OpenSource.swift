import AppKit
import SwiftUI

/// Where Perch lives online. Perch is open source, and the app says so: in the About
/// window, the Help menu, a GitHub button under the sidebar and the empty start screen.
enum PerchLinks {
    static let repository = URL(string: "https://github.com/foredev/perch")!
    static let newIssue = URL(string: "https://github.com/foredev/perch/issues/new/choose")!
    static let license = URL(string: "https://github.com/foredev/perch/blob/main/LICENSE")!
    static let fore = URL(string: "https://fore.dev")!
}

/// The name this build shows for itself: "Perch" for the App Store build, "Perch Dev" for
/// `make app` (build-app.sh rewrites the bundle's name), and "Perch" when run unbundled.
enum AppName {
    static let display: String = {
        let info = Bundle.main.infoDictionary
        let name = (info?["CFBundleDisplayName"] as? String) ?? (info?["CFBundleName"] as? String)
        guard let name, !name.isEmpty else { return "Perch" }
        return name
    }()

    static let aboutTitle = "About " + display
}

/// Window identifiers for openWindow.
enum PerchWindow {
    static let about = "about"
    static let acknowledgements = "acknowledgements"
}

// MARK: - GitHub mark

/// The GitHub mark from Octicons (MIT, credited in the acknowledgements). SF Symbols has
/// no GitHub logo, and NSImage draws SVG natively, so the mark ships as its path data.
enum GitHubMark {
    private static let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" viewBox="0 0 16 16"><path d="M6.766 11.328c-2.063-.25-3.516-1.734-3.516-3.656 0-.781.281-1.625.75-2.188-.203-.515-.172-1.609.063-2.062.625-.078 1.468.25 1.968.703.594-.187 1.219-.281 1.985-.281.765 0 1.39.094 1.953.265.484-.437 1.344-.765 1.969-.687.218.422.25 1.515.046 2.047.5.593.766 1.39.766 2.203 0 1.922-1.453 3.375-3.547 3.64.531.344.89 1.094.89 1.954v1.625c0 .468.391.734.86.547C13.781 14.359 16 11.53 16 8.03 16 3.61 12.406 0 7.984 0 3.563 0 0 3.61 0 8.031a7.88 7.88 0 0 0 5.172 7.422c.422.156.828-.125.828-.547v-1.25c-.219.094-.5.156-.75.156-1.031 0-1.64-.562-2.078-1.609-.172-.422-.36-.672-.719-.719-.187-.015-.25-.093-.25-.187 0-.188.313-.328.625-.328.453 0 .844.281 1.25.86.313.452.64.655 1.031.655s.641-.14 1-.5c.266-.265.47-.5.657-.656"/></svg>
        """

    /// A template image, so it takes the surrounding text colour in light and dark mode.
    static let image: NSImage = {
        let image = NSImage(data: Data(svg.utf8)) ?? NSImage()
        image.isTemplate = true
        return image
    }()
}

/// The GitHub mark at a given size, tinted like text.
struct GitHubMarkImage: View {
    var size: CGFloat = 14

    var body: some View {
        Image(nsImage: GitHubMark.image)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// The small GitHub button under the sidebar.
struct GitHubButton: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button {
            openURL(PerchLinks.repository)
        } label: {
            GitHubMarkImage()
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Perch on GitHub")
        .help("Perch is free and open source. View the code, report an issue or contribute on GitHub.")
    }
}

/// One line for the start screen: Perch is open source, with a link to the repository.
struct OpenSourceNote: View {
    var body: some View {
        Link(destination: PerchLinks.repository) {
            HStack(spacing: 5) {
                GitHubMarkImage(size: 12)
                Text("Perch is free and open source. View it on GitHub.")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .help(PerchLinks.repository.absoluteString)
    }
}

// MARK: - About

struct AboutView: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.openWindow) private var openWindow

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String
        let build = info?["CFBundleVersion"] as? String
        switch (short, build) {
        case let (short?, build?): return "Version \(short) (\(build))"
        case let (short?, nil): return "Version \(short)"
        default: return "Development build"
        }
    }

    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
                .accessibilityHidden(true)

            VStack(spacing: 3) {
                Text(AppName.display).font(.title.weight(.semibold))
                Text(version)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            Text("A native macOS MQTT client.")
                .font(.body)

            VStack(spacing: 4) {
                Text("Free and open source under the")
                Link("Apache License 2.0", destination: PerchLinks.license)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)

            HStack(spacing: 10) {
                Button {
                    openURL(PerchLinks.repository)
                } label: {
                    Label { Text("View on GitHub") } icon: { GitHubMarkImage() }
                }
                .help(PerchLinks.repository.absoluteString)

                Button("Acknowledgements") {
                    openWindow(id: PerchWindow.acknowledgements)
                }
                .help("Licenses of the open source software Perch includes")
            }
            .controlSize(.large)
            .padding(.top, 2)

            Link("Made by Fore", destination: PerchLinks.fore)
                .font(.caption)
                .foregroundStyle(.tertiary)
                .padding(.top, 4)
        }
        .padding(.horizontal, 36)
        .padding(.top, 28)
        .padding(.bottom, 22)
        .frame(width: 360)
    }
}

// MARK: - Acknowledgements

enum Acknowledgements {
    /// Resources/Acknowledgements.txt, copied into the bundle by build-app.sh and
    /// generated by scripts/acknowledgements.sh. `swift run` has no bundle to read from.
    static let text: String = {
        if let url = Bundle.main.url(forResource: "Acknowledgements", withExtension: "txt"),
           let text = try? String(contentsOf: url, encoding: .utf8) {
            return text
        }
        return """
            The acknowledgements are only included in the app bundle (make app).

            Perch is free and open source software, released under the Apache License 2.0.
            The licenses of everything it includes are in Resources/Acknowledgements.txt at
            \(PerchLinks.repository.absoluteString)
            """
    }()
}

struct AcknowledgementsView: View {
    var body: some View {
        PayloadTextView(text: Acknowledgements.text)
            .frame(minWidth: 520, minHeight: 360)
    }
}

// MARK: - Menu commands

/// Buttons that open windows, for the menu bar: openWindow is only available inside a
/// View, not in the App's commands builder.
struct OpenWindowButton: View {
    @Environment(\.openWindow) private var openWindow
    let title: String
    let id: String

    var body: some View {
        Button(title) { openWindow(id: id) }
    }
}

struct HelpCommands: Commands {
    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            OpenWindowButton(title: AppName.aboutTitle, id: PerchWindow.about)
        }
        // Replaces the default "Perch Help", which only says help is not available.
        CommandGroup(replacing: .help) {
            Button("Perch on GitHub") { NSWorkspace.shared.open(PerchLinks.repository) }
            Button("Report an Issue…") { NSWorkspace.shared.open(PerchLinks.newIssue) }
            Divider()
            OpenWindowButton(title: "Acknowledgements", id: PerchWindow.acknowledgements)
        }
    }
}
