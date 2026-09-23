import Foundation

/// A named group of connections in the sidebar.
///
/// Folders are optional and purely organizational: nothing in `BrokerConnection` knows they
/// exist, and a profile with no `folderID` sits at the root, which is where every profile
/// lived before folders and where they stay unless moved.
public struct Folder: Codable, Sendable, Identifiable, Equatable {
    public static let untitled = "New Folder"

    public var id: UUID
    public var name: String
    /// `nil` for a root-level folder.
    public var parentID: UUID?
    /// Disclosure state, persisted with the folder so one left open stays open across
    /// launches. It lives here rather than in `LayoutState` because it describes the
    /// folder, not the window: the same folder is open in whichever window shows it.
    public var isExpanded: Bool

    public init(
        id: UUID = UUID(),
        name: String = Folder.untitled,
        parentID: UUID? = nil,
        isExpanded: Bool = true
    ) {
        self.id = id
        self.name = Folder.sanitize(name)
        self.parentID = parentID
        self.isExpanded = isExpanded
    }

    /// A folder is a label, and a blank label draws an invisible row that cannot be aimed
    /// at, renamed or dropped onto. Empty names become the placeholder instead.
    public static func sanitize(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? untitled : trimmed
    }
}

// Hand-written decoding for the same reason BrokerProfile has it: a hand-edited
// profiles.json missing a newer field should still load.
extension Folder {
    private enum CodingKeys: String, CodingKey {
        case id, name, parentID, isExpanded
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try container.decode(UUID.self, forKey: .id),
            name: try container.decodeIfPresent(String.self, forKey: .name) ?? Folder.untitled,
            parentID: try container.decodeIfPresent(UUID.self, forKey: .parentID),
            isExpanded: try container.decodeIfPresent(Bool.self, forKey: .isExpanded) ?? true
        )
    }
}
