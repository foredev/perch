import PerchCore
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// Private to Perch. Sidebar drags never leave the app, and the item providers are
    /// registered `.ownProcess`, so nothing outside this process can read one.
    static let perchSidebarItem = UTType(exportedAs: "dev.fore.Perch.sidebar-item")
}

/// Where a drop would put the dragged item, relative to the row under the pointer.
///
/// Reordering and re-parenting share one pointer, so the row is split into bands: the
/// middle of a folder means *inside it*, the edges of any row mean *beside it*. A profile
/// row has no inside, so it splits in two.
enum DropPlacement: Equatable, Sendable {
    case before(SidebarItem)
    case after(SidebarItem)
    case into(UUID)
    /// The strip under the last row: the way out of a folder when the root has no row to
    /// aim at, which happens as soon as every broker has been filed.
    case root

    static func resolve(in row: SidebarRow, at y: CGFloat, height: CGFloat) -> DropPlacement {
        guard height > 0 else { return row.isFolder ? .into(row.item.id) : .after(row.item) }
        let fraction = min(max(y / height, 0), 1)

        guard row.isFolder else {
            return fraction < 0.5 ? .before(row.item) : .after(row.item)
        }
        // A wide middle band: dropping *into* is the common intent on a folder, and the
        // edges only have to be reachable, not easy to hit by accident.
        if fraction < 0.25 { return .before(row.item) }
        if fraction > 0.75 { return .after(row.item) }
        return .into(row.item.id)
    }

    /// The row this placement draws on, so a row can tell whether the indicator is its own.
    var target: SidebarItem? {
        switch self {
        case let .before(item), let .after(item): item
        case let .into(id): .folder(id)
        case .root: nil
        }
    }
}

/// Turns a placement into the move the library understands.
///
/// The one subtlety is `.after` an open folder. On screen the next row is that folder's
/// first child, so dropping there means "first thing inside", not "next to the folder" —
/// aiming at the gap the eye sees should put the item where the eye expects.
func destination(
    for placement: DropPlacement,
    dragging item: SidebarItem,
    in outline: ConnectionOutline
) -> (parent: UUID?, before: SidebarItem?)? {
    switch placement {
    case .root:
        return (nil, nil)

    case let .into(folderID):
        return (folderID, nil)

    case let .before(target):
        guard target != item else { return nil }
        return (outline.parent(of: target), target)

    case let .after(target):
        guard target != item else { return nil }
        if case let .folder(folderID) = target,
           outline.library.folder(folderID)?.isExpanded == true {
            return (folderID, outline.firstChild(of: folderID, matching: item))
        }
        return (outline.parent(of: target), outline.sibling(after: target))
    }
}

/// The drag payload. A wrapper rather than a `Transferable` conformance on `SidebarItem`
/// itself, so PerchCore stays free of UI protocols.
struct SidebarDragItem: Codable, Transferable {
    let item: SidebarItem

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .perchSidebarItem)
    }
}

/// Reads the pointer's position as well as the payload, which `dropDestination` does not
/// offer: without the position there is no way to tell reordering from re-parenting.
struct SidebarDropDelegate: DropDelegate {
    let placement: (CGPoint) -> DropPlacement
    @Binding var indicator: DropPlacement?
    /// The payload arrives on a background callback, so the action has to be safe to send
    /// there and isolated back to the main actor to touch the model.
    let perform: @MainActor @Sendable (SidebarItem, DropPlacement) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.perchSidebarItem])
    }

    func dropEntered(info: DropInfo) {
        indicator = placement(info.location)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        indicator = placement(info.location)
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        // Only clear an indicator this row put there. Leaving a row fires after entering
        // the next one, so clearing unconditionally would blank the neighbour's line.
        guard let current = indicator, current.target == placement(info.location).target else { return }
        indicator = nil
    }

    func performDrop(info: DropInfo) -> Bool {
        let placement = placement(info.location)
        indicator = nil
        guard let provider = info.itemProviders(for: [.perchSidebarItem]).first else { return false }
        // Bound out of the struct so the callback captures the action, not `self`.
        let action = perform
        provider.loadDataRepresentation(forTypeIdentifier: UTType.perchSidebarItem.identifier) { data, _ in
            guard let data,
                  let payload = try? JSONDecoder().decode(SidebarDragItem.self, from: data)
            else { return }
            Task { @MainActor in action(payload.item, placement) }
        }
        return true
    }
}

extension View {
    /// Makes a row draggable.
    ///
    /// `draggable`, not `onDrag`. Measured against the running app: with `onDrag` on a
    /// sidebar row, the first click selects and every click after it is swallowed by the
    /// drag gesture, so the selection sticks on whichever broker was chosen first.
    func sidebarDraggable(_ item: SidebarItem, label: String) -> some View {
        draggable(SidebarDragItem(item: item)) {
            // The default preview is the whole row, which in a narrow sidebar drags a
            // near-invisible sliver of text around.
            Label(label, systemImage: item.isFolder ? "folder" : "point.3.connected.trianglepath.dotted")
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
        }
    }
}

/// A 2pt accent line at a row's edge, indented to the depth the item would land at, so the
/// line says which container it is going into as well as where.
struct InsertionLine: View {
    let depth: Int

    var body: some View {
        Rectangle()
            .fill(Color.accentColor)
            .frame(height: 2)
            .padding(.leading, CGFloat(depth) * 12)
    }
}
