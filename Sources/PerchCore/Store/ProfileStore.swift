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

/// Reads and writes broker profiles as one pretty-printed JSON file.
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

    public func load() throws -> [BrokerProfile] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw ProfileStoreError.unreadable(path: fileURL.path, underlying: error.localizedDescription)
        }
        do {
            return try JSONDecoder().decode([BrokerProfile].self, from: data)
        } catch {
            throw ProfileStoreError.unreadable(path: fileURL.path, underlying: "\(error)")
        }
    }

    /// Writes atomically: a partial write can never leave the user's profiles truncated.
    public func save(_ profiles: [BrokerProfile]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try encoder.encode(profiles)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            throw ProfileStoreError.unwritable(path: fileURL.path, underlying: error.localizedDescription)
        }
    }
}
