import Foundation
import Testing
@testable import PerchCore

@Suite struct ConnectionOutlineTests {
    private func profile(_ name: String, in folder: UUID? = nil) -> BrokerProfile {
        BrokerProfile(name: name, folderID: folder, host: "localhost")
    }

    @Test func aLibraryWithNoFoldersIsAFlatListOfBrokers() {
        var library = ConnectionLibrary()
        library.upsert(profile("a"))
        library.upsert(profile("b"))

        let rows = ConnectionOutline(library: library).rows

        #expect(rows.map(\.name) == ["a", "b"])
        #expect(rows.allSatisfy { $0.depth == 0 })
        #expect(rows.allSatisfy { !$0.isFolder })
    }

    @Test func aCollapsedFolderCostsOneRow() {
        var library = ConnectionLibrary()
        let folder = library.addFolder(named: "Production")
        for name in ["fra", "ams", "iad"] { library.upsert(profile(name, in: folder.id)) }
        library.setFolder(folder.id, expanded: false)

        let rows = ConnectionOutline(library: library).rows

        #expect(rows.map(\.name) == ["Production"])
        #expect(rows.first?.descendantProfileCount == 3)
    }

    @Test func anExpandedFolderShowsItsContentsIndented() {
        var library = ConnectionLibrary()
        let production = library.addFolder(named: "Production")
        let eu = library.addFolder(named: "EU", in: production.id)
        library.upsert(profile("fra", in: eu.id))
        library.upsert(profile("loose"))

        let rows = ConnectionOutline(library: library).rows

        #expect(rows.map(\.name) == ["Production", "EU", "fra", "loose"])
        #expect(rows.map(\.depth) == [0, 1, 2, 0])
    }

    @Test func aCollapsedBranchHidesItsGrandchildrenToo() {
        var library = ConnectionLibrary()
        let production = library.addFolder(named: "Production")
        let eu = library.addFolder(named: "EU", in: production.id)
        library.upsert(profile("fra", in: eu.id))
        library.setFolder(production.id, expanded: false)

        #expect(ConnectionOutline(library: library).rows.map(\.name) == ["Production"])
    }

    @Test func anEmptyFolderSaysSo() throws {
        var library = ConnectionLibrary()
        library.addFolder(named: "Empty")

        let row = try #require(ConnectionOutline(library: library).rows.first)

        #expect(row.isEmptyFolder)
        #expect(row.childCount == 0)
        #expect(row.descendantProfileCount == 0)
    }

    // MARK: - Drop geometry

    @Test func siblingAfterSkipsTheRowsOnScreenAndFindsTheNextSibling() {
        var library = ConnectionLibrary()
        let production = library.addFolder(named: "Production")
        library.addFolder(named: "EU", in: production.id)
        let staging = library.addFolder(named: "Staging")

        let outline = ConnectionOutline(library: library)

        // The row below Production is its child EU, but the next *sibling* is Staging.
        #expect(outline.sibling(after: .folder(production.id)) == .folder(staging.id))
        #expect(outline.sibling(after: .folder(staging.id)) == nil)
    }

    @Test func parentOfReportsTheContainerAnItemLivesIn() {
        var library = ConnectionLibrary()
        let folder = library.addFolder(named: "Production")
        let broker = profile("fra", in: folder.id)
        library.upsert(broker)
        let loose = profile("loose")
        library.upsert(loose)

        let outline = ConnectionOutline(library: library)

        #expect(outline.parent(of: .profile(broker.id)) == folder.id)
        #expect(outline.parent(of: .profile(loose.id)) == nil)
        #expect(outline.parent(of: .folder(folder.id)) == nil)
    }

    @Test func firstChildMatchesTheKindBeingDragged() {
        var library = ConnectionLibrary()
        let production = library.addFolder(named: "Production")
        let eu = library.addFolder(named: "EU", in: production.id)
        let broker = profile("direct", in: production.id)
        library.upsert(broker)

        let outline = ConnectionOutline(library: library)

        #expect(outline.firstChild(of: production.id, matching: .folder(UUID())) == .folder(eu.id))
        #expect(outline.firstChild(of: production.id, matching: .profile(UUID())) == .profile(broker.id))
    }
}
