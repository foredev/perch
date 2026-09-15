import Foundation

/// One thing the connections sidebar can show, drag or drop: a folder or a broker profile.
public enum SidebarItem: Hashable, Sendable, Codable {
    case folder(UUID)
    case profile(UUID)

    public var id: UUID {
        switch self {
        case let .folder(id), let .profile(id): id
        }
    }

    public var isFolder: Bool {
        if case .folder = self { return true }
        return false
    }
}

/// The contents of the connections sidebar: optional folders, and the profiles in them.
///
/// Two invariants hold after every mutation, enforced by `normalize()` rather than trusted:
///
/// - **Nothing is ever orphaned.** A profile whose `folderID` names no folder, or a folder
///   whose `parentID` does, moves to the root instead of vanishing. A hand-edited or
///   half-migrated file therefore still shows every broker it contains — losing a broker
///   because a folder reference went stale would be far worse than losing the grouping.
/// - **The arrays are in display order.** `normalize()` rewrites both into the order the
///   sidebar draws them: depth first, folders before profiles within each container. That
///   makes sibling order plain array order, so "insert before this sibling" is an array
///   insert, and it makes the saved JSON read top to bottom like the sidebar.
public struct ConnectionLibrary: Sendable, Equatable, Codable {
    public private(set) var folders: [Folder]
    public private(set) var profiles: [BrokerProfile]

    public init(folders: [Folder] = [], profiles: [BrokerProfile] = []) {
        self.folders = folders
        self.profiles = profiles
        normalize()
    }

    public var isEmpty: Bool { folders.isEmpty && profiles.isEmpty }

    // MARK: - Reading

    public func folder(_ id: UUID) -> Folder? {
        folders.first { $0.id == id }
    }

    public func profile(_ id: UUID) -> BrokerProfile? {
        profiles.first { $0.id == id }
    }

    /// Folders directly inside `parent`, in display order. `nil` means the root.
    public func folders(in parent: UUID?) -> [Folder] {
        folders.filter { $0.parentID == parent }
    }

    /// Profiles directly inside `folder`, in display order. `nil` means the root.
    public func profiles(in folder: UUID?) -> [BrokerProfile] {
        profiles.filter { $0.folderID == folder }
    }

    /// Every profile at or beneath a folder, so a collapsed folder can still say what is
    /// inside it.
    public func profileIDs(under folder: UUID?) -> [UUID] {
        var result = profiles(in: folder).map(\.id)
        for child in folders(in: folder) {
            result += profileIDs(under: child.id)
        }
        return result
    }

    public func isDescendant(_ id: UUID, of ancestor: UUID) -> Bool {
        var seen: Set<UUID> = [id]
        var current = folder(id)?.parentID
        while let parent = current {
            if parent == ancestor { return true }
            guard seen.insert(parent).inserted else { return false }
            current = folder(parent)?.parentID
        }
        return false
    }

    /// A folder's full name for menus and tooltips, e.g. `Production / EU`.
    public func displayPath(of folderID: UUID) -> String {
        var names: [String] = []
        var seen: Set<UUID> = []
        var current: UUID? = folderID
        while let id = current, seen.insert(id).inserted, let folder = folder(id) {
            names.append(folder.name)
            current = folder.parentID
        }
        return names.reversed().joined(separator: " / ")
    }

    // MARK: - Profiles

    /// Adds a profile, or replaces one already there. A profile keeps its position in its
    /// folder across an edit: saving a name change should not move the row.
    public mutating func upsert(_ profile: BrokerProfile) {
        var incoming = profile
        if let folderID = incoming.folderID, folder(folderID) == nil {
            incoming.folderID = nil
        }
        if let index = profiles.firstIndex(where: { $0.id == incoming.id }) {
            profiles[index] = incoming
        } else {
            profiles.append(incoming)
        }
        normalize()
    }

    public mutating func removeProfile(_ id: UUID) {
        profiles.removeAll { $0.id == id }
        normalize()
    }

    // MARK: - Folders

    @discardableResult
    public mutating func addFolder(named name: String = Folder.untitled, in parent: UUID? = nil) -> Folder {
        let folder = Folder(name: name, parentID: parent.flatMap { self.folder($0) != nil ? $0 : nil })
        folders.append(folder)
        normalize()
        return folder
    }

    public mutating func renameFolder(_ id: UUID, to name: String) {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[index].name = Folder.sanitize(name)
    }

    /// Removes the folder only. Everything inside moves up to the folder's own parent.
    ///
    /// A folder is a label: deleting a label must never delete the brokers wearing it, and
    /// the contents have to land somewhere the user can still see them.
    public mutating func removeFolder(_ id: UUID) {
        guard let removed = folder(id) else { return }
        let inherited = removed.parentID
        for index in folders.indices where folders[index].parentID == id {
            folders[index].parentID = inherited
        }
        for index in profiles.indices where profiles[index].folderID == id {
            profiles[index].folderID = inherited
        }
        folders.removeAll { $0.id == id }
        normalize()
    }

    public mutating func setFolder(_ id: UUID, expanded: Bool) {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[index].isExpanded = expanded
    }

    // MARK: - Moving

    /// Moves an item into `parent`, positioned before `sibling` or last if there is none.
    ///
    /// Returns false for a move that cannot be made — an unknown item or folder, or a
    /// folder into itself or its own subtree, which would build a cycle no traversal can
    /// escape. Folders always sort before profiles inside a container, so a `sibling` of
    /// the other kind means "into this container, at the end" rather than an exact slot.
    @discardableResult
    public mutating func move(_ item: SidebarItem, into parent: UUID?, before sibling: SidebarItem? = nil) -> Bool {
        if let parent, folder(parent) == nil { return false }

        switch item {
        case let .folder(id):
            guard let index = folders.firstIndex(where: { $0.id == id }) else { return false }
            if let parent, parent == id || isDescendant(parent, of: id) { return false }

            var moved = folders.remove(at: index)
            moved.parentID = parent
            var destination = folders.count
            if case let .folder(siblingID)? = sibling,
               let position = folders.firstIndex(where: { $0.id == siblingID && $0.parentID == parent }) {
                destination = position
            }
            folders.insert(moved, at: destination)

        case let .profile(id):
            guard let index = profiles.firstIndex(where: { $0.id == id }) else { return false }

            var moved = profiles.remove(at: index)
            moved.folderID = parent
            var destination = profiles.count
            if case let .profile(siblingID)? = sibling,
               let position = profiles.firstIndex(where: { $0.id == siblingID && $0.folderID == parent }) {
                destination = position
            }
            profiles.insert(moved, at: destination)
        }

        normalize()
        return true
    }

    // MARK: - Invariants

    private mutating func normalize() {
        dropDuplicateFolders()

        let known = Set(folders.map(\.id))
        for index in folders.indices {
            if let parent = folders[index].parentID, !known.contains(parent) {
                folders[index].parentID = nil
            }
        }
        breakCycles()
        for index in profiles.indices {
            if let folderID = profiles[index].folderID, !known.contains(folderID) {
                profiles[index].folderID = nil
            }
        }

        var orderedFolders: [Folder] = []
        var orderedProfiles: [BrokerProfile] = []
        appendTree(of: nil, into: &orderedFolders, and: &orderedProfiles)
        folders = orderedFolders
        profiles = orderedProfiles
    }

    /// Only a hand-edited file can produce these, but a duplicate id makes every lookup
    /// ambiguous and every move act on the wrong row.
    private mutating func dropDuplicateFolders() {
        var seen: Set<UUID> = []
        folders.removeAll { !seen.insert($0.id).inserted }
    }

    /// A folder that is its own ancestor is unreachable from the root, so its contents
    /// would be invisible and unrecoverable. Cutting it loose puts them back on screen.
    private mutating func breakCycles() {
        for index in folders.indices {
            var seen: Set<UUID> = [folders[index].id]
            var current = folders[index].parentID
            while let parent = current {
                guard seen.insert(parent).inserted else {
                    folders[index].parentID = nil
                    break
                }
                current = folders.first { $0.id == parent }?.parentID
            }
        }
    }

    private func appendTree(
        of parent: UUID?,
        into orderedFolders: inout [Folder],
        and orderedProfiles: inout [BrokerProfile]
    ) {
        for child in folders(in: parent) {
            orderedFolders.append(child)
            appendTree(of: child.id, into: &orderedFolders, and: &orderedProfiles)
        }
        orderedProfiles.append(contentsOf: profiles(in: parent))
    }
}

// Decoding tolerates either key being absent, so `{}` and a file written before one of them
// existed both load as an empty library rather than as an error.
extension ConnectionLibrary {
    private enum CodingKeys: String, CodingKey {
        case folders, profiles
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            folders: try container.decodeIfPresent([Folder].self, forKey: .folders) ?? [],
            profiles: try container.decodeIfPresent([BrokerProfile].self, forKey: .profiles) ?? []
        )
    }
}
