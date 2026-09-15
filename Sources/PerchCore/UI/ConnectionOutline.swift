import Foundation

/// One visible row of the connections sidebar.
public struct SidebarRow: Sendable, Identifiable, Equatable {
    public let item: SidebarItem
    /// Indentation level. Nesting is unlimited, so this is drawn rather than structural.
    public let depth: Int
    public let name: String
    /// Folders only.
    public let isExpanded: Bool
    /// Folders only: folders plus profiles directly inside.
    public let childCount: Int
    /// Folders only: profiles at or beneath this folder, so a collapsed one can still
    /// account for what it is hiding.
    public let descendantProfileCount: Int
    /// Profile rows only.
    public let profile: BrokerProfile?

    public var id: SidebarItem { item }
    public var isFolder: Bool { item.isFolder }
    public var isEmptyFolder: Bool { isFolder && childCount == 0 }
}

/// Flattens a `ConnectionLibrary` into the rows the sidebar draws.
///
/// Flat rows with drawn indentation, the same shape as `TopicOutline`, rather than nested
/// disclosure groups. Two reasons: the nesting has no depth limit, so a nested view type
/// would have to be erased to compile at all; and dragging is the point here, and a uniform
/// list of equal-sized rows makes every drop target the same simple piece of geometry.
public struct ConnectionOutline: Sendable {
    public let library: ConnectionLibrary

    public init(library: ConnectionLibrary) {
        self.library = library
    }

    /// Only what the expansion state makes visible: a collapsed folder costs one row.
    public var rows: [SidebarRow] {
        var rows: [SidebarRow] = []
        append(childrenOf: nil, depth: 0, into: &rows)
        return rows
    }

    private func append(childrenOf parent: UUID?, depth: Int, into rows: inout [SidebarRow]) {
        for folder in library.folders(in: parent) {
            rows.append(SidebarRow(
                item: .folder(folder.id),
                depth: depth,
                name: folder.name,
                isExpanded: folder.isExpanded,
                childCount: library.folders(in: folder.id).count + library.profiles(in: folder.id).count,
                descendantProfileCount: library.profileIDs(under: folder.id).count,
                profile: nil
            ))
            guard folder.isExpanded else { continue }
            append(childrenOf: folder.id, depth: depth + 1, into: &rows)
        }

        // Folders before profiles within a container, so the groups never interleave and
        // the eye finds the structure before the leaves.
        for profile in library.profiles(in: parent) {
            rows.append(SidebarRow(
                item: .profile(profile.id),
                depth: depth,
                name: profile.name,
                isExpanded: false,
                childCount: 0,
                descendantProfileCount: 1,
                profile: profile
            ))
        }
    }

    /// The sibling that follows `item` in its own container, if any.
    ///
    /// Dropping *after* a row means inserting before whatever comes next, and "next" is
    /// the next sibling of the same kind rather than the next row on screen — the row
    /// below an expanded folder is its first child, not its neighbour.
    public func sibling(after item: SidebarItem) -> SidebarItem? {
        switch item {
        case let .folder(id):
            guard let folder = library.folder(id) else { return nil }
            let siblings = library.folders(in: folder.parentID)
            guard let index = siblings.firstIndex(where: { $0.id == id }), index + 1 < siblings.count else {
                return nil
            }
            return .folder(siblings[index + 1].id)
        case let .profile(id):
            guard let profile = library.profile(id) else { return nil }
            let siblings = library.profiles(in: profile.folderID)
            guard let index = siblings.firstIndex(where: { $0.id == id }), index + 1 < siblings.count else {
                return nil
            }
            return .profile(siblings[index + 1].id)
        }
    }

    /// The container an item currently lives in.
    public func parent(of item: SidebarItem) -> UUID? {
        switch item {
        case let .folder(id): library.folder(id)?.parentID
        case let .profile(id): library.profile(id)?.folderID
        }
    }

    /// The first child of a folder matching `kind`, used to drop something at the front of
    /// a folder rather than the end.
    public func firstChild(of folderID: UUID, matching kind: SidebarItem) -> SidebarItem? {
        if kind.isFolder {
            return library.folders(in: folderID).first.map { .folder($0.id) }
        }
        return library.profiles(in: folderID).first.map { .profile($0.id) }
    }
}
