import Foundation

/// A file the user chose, as Perch remembers it.
///
/// The path is kept for display and as a fallback. The bookmark is what makes the file
/// readable again under the App Sandbox: a path alone grants nothing there, but a
/// security-scoped bookmark created from an `NSOpenPanel` choice carries the user's
/// permission across launches.
public struct FileReference: Sendable, Equatable {
    public var path: String
    public var bookmark: Data?

    public init(path: String, bookmark: Data? = nil) {
        self.path = path
        self.bookmark = bookmark
    }

    /// The file name alone, for messages: the full path is long and says little more.
    public var displayName: String {
        let name = (path as NSString).lastPathComponent
        return name.isEmpty ? path : name
    }

    /// True when there is a path but nothing that would let a sandboxed app open it, so
    /// the editor can ask for the file to be chosen again.
    public var needsBookmark: Bool {
        !path.isEmpty && bookmark == nil
    }

    /// A reference for a file the user just picked, carrying a bookmark when one can be
    /// made.
    public static func chosen(_ url: URL) -> FileReference {
        FileReference(path: url.path, bookmark: securityScopedBookmark(for: url))
    }

    /// Creates a security-scoped bookmark for a URL the user picked, or `nil` if the
    /// system refuses. Never throws: a missing bookmark degrades to the plain path, which
    /// still works outside the sandbox, and the editor flags it for choosing again.
    public static func securityScopedBookmark(for url: URL) -> Data? {
        try? url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    }
}

/// Why a file could not be read, sorted into the cases a person can act on differently.
public enum FileAccessError: Error, LocalizedError, Sendable, Equatable {
    /// The sandbox (or file permissions) refused. Choosing the file again fixes it.
    case permissionDenied(path: String)
    /// Nothing exists at the path any more.
    case notFound(path: String)
    /// Anything else, such as an I/O error.
    case unreadable(path: String, reason: String)

    public var errorDescription: String? {
        switch self {
        case let .permissionDenied(path):
            "Perch needs permission to read \(FileReference(path: path).displayName)"
        case let .notFound(path):
            "No file at \(path)"
        case let .unreadable(path, reason):
            "Could not read \(path): \(reason)"
        }
    }

    /// Sorts an error from Foundation into one of the cases above.
    ///
    /// Classification uses domains and codes, never message text, which is localised.
    /// Foundation often wraps the POSIX error as an underlying error, so that is checked
    /// too.
    public static func classify(_ error: any Error, path: String) -> FileAccessError {
        if let error = error as? FileAccessError { return error }
        if isPermissionDenied(error) { return .permissionDenied(path: path) }
        if isNotFound(error) { return .notFound(path: path) }
        return .unreadable(path: path, reason: (error as NSError).localizedDescription)
    }

    /// True for the errors the sandbox produces when the app has no right to a file.
    public static func isPermissionDenied(_ error: any Error) -> Bool {
        if case .permissionDenied = error as? FileAccessError { return true }
        return matches(error as NSError) { error in
            switch error.domain {
            case NSCocoaErrorDomain:
                error.code == NSFileReadNoPermissionError
            case NSPOSIXErrorDomain:
                error.code == Int(EPERM) || error.code == Int(EACCES)
            default:
                false
            }
        }
    }

    static func isNotFound(_ error: any Error) -> Bool {
        if case .notFound = error as? FileAccessError { return true }
        return matches(error as NSError) { error in
            switch error.domain {
            case NSCocoaErrorDomain:
                error.code == NSFileReadNoSuchFileError || error.code == NSFileNoSuchFileError
            case NSPOSIXErrorDomain:
                error.code == Int(ENOENT)
            default:
                false
            }
        }
    }

    private static func matches(_ error: NSError, _ predicate: (NSError) -> Bool) -> Bool {
        if predicate(error) { return true }
        guard let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError else { return false }
        return matches(underlying, predicate)
    }
}

/// Reads the bytes of a remembered file. A protocol so tests can stand in for the
/// sandbox, which cannot be switched on inside `swift test`.
public protocol FileReading: Sendable {
    /// Throws `FileAccessError`.
    func contents(of reference: FileReference) throws -> Data
}

/// Reads through the security-scoped bookmark when there is one, and the plain path
/// otherwise.
///
/// The path fallback keeps unsandboxed builds, `swift run` and profiles saved before
/// bookmarks existed working. In the sandbox the same fallback fails with a permission
/// error, which is exactly the signal that the file must be chosen again.
///
/// A stale bookmark that still resolves is used as is rather than refreshed: refreshing
/// would mean writing the profile back from the connection path. Stale bookmarks keep
/// resolving while the file stays reachable, and choosing the file again renews it.
public struct SecurityScopedFileReader: FileReading {
    public init() {}

    public func contents(of reference: FileReference) throws -> Data {
        if let bookmark = reference.bookmark, let url = Self.resolve(bookmark) {
            let didStart = url.startAccessingSecurityScopedResource()
            defer { if didStart { url.stopAccessingSecurityScopedResource() } }
            do {
                return try Data(contentsOf: url)
            } catch {
                throw FileAccessError.classify(error, path: reference.path)
            }
        }

        // No bookmark, or one that no longer resolves (the file moved to a volume that is
        // gone, or the bookmark came from another machine). Try the path: outside the
        // sandbox it still works, and inside it the permission error says what to do.
        do {
            return try Data(contentsOf: URL(fileURLWithPath: reference.path))
        } catch {
            throw FileAccessError.classify(error, path: reference.path)
        }
    }

    private static func resolve(_ bookmark: Data) -> URL? {
        var isStale = false
        return try? URL(
            resolvingBookmarkData: bookmark,
            options: [.withSecurityScope],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
    }
}
