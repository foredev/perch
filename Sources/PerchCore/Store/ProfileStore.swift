import Foundation

public enum ProfileStoreError: Error, LocalizedError, Sendable {
    case unreadable(path: String, underlying: String)
    case unwritable(path: String, underlying: String)

    public var errorDescription: String? {
        switch self {
        case let .unreadable(path, underlying):
            "Could not read profiles from \(path): \(underlying)"
        case let .unwritable(path, underlying):
            "Could not write profiles to \(path): \(underlying)"
        }
    }
}

/// Reads and writes the connection library as one pretty-printed JSON file.
///
/// The directory is injected rather than hardcoded so tests write to a temporary
/// location. Secrets never reach this file; see `SecretStore`.
public struct ProfileStore: Sendable {
    public let directory: URL

    public init(directory: URL? = nil) {
        self.directory = directory ?? ProfileStore.defaultDirectory
    }

    public static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("Perch", isDirectory: true)
    }

    public var fileURL: URL {
        directory.appendingPathComponent("profiles.json", isDirectory: false)
    }

    public func loadLibrary() throws -> ConnectionLibrary {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return ConnectionLibrary() }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw ProfileStoreError.unreadable(path: fileURL.path, underlying: error.localizedDescription)
        }

        let decoder = JSONDecoder()
        do {
            return try decoder.decode(ConnectionLibrary.self, from: data)
        } catch let libraryError {
            // Before folders the file was a bare array of profiles. Read that shape too, so
            // an existing installation opens with its brokers intact; the next save writes
            // the newer one. Only if neither shape parses is the file really unreadable.
            if let profiles = try? decoder.decode([BrokerProfile].self, from: data) {
                return ConnectionLibrary(profiles: profiles)
            }
            throw ProfileStoreError.unreadable(path: fileURL.path, underlying: "\(libraryError)")
        }
    }

    /// Writes atomically: a partial write can never leave the user's profiles truncated.
    public func save(_ library: ConnectionLibrary) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try encoder.encode(library)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            throw ProfileStoreError.unwritable(path: fileURL.path, underlying: error.localizedDescription)
        }
    }

    public func load() throws -> [BrokerProfile] {
        try loadLibrary().profiles
    }

    /// Saves profiles with no folders. Kept for callers that have never cared about
    /// grouping; anything that does should go through the library.
    public func save(_ profiles: [BrokerProfile]) throws {
        try save(ConnectionLibrary(profiles: profiles))
    }
}
