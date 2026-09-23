import Foundation
import Testing
@testable import PerchCore

@Suite struct ConnectionLibraryTests {
    private func profile(_ name: String, in folder: UUID? = nil) -> BrokerProfile {
        BrokerProfile(name: name, folderID: folder, host: "localhost")
    }

    // MARK: - Folders are optional

    @Test func aLibraryWithNoFoldersBehavesAsItAlwaysDid() {
        let library = ConnectionLibrary(profiles: [profile("a"), profile("b")])

        #expect(library.folders.isEmpty)
        #expect(library.profiles.map(\.name) == ["a", "b"])
        #expect(library.profiles(in: nil).map(\.name) == ["a", "b"])
    }

    @Test func aProfileWithNoFolderStaysAtTheRoot() {
        var library = ConnectionLibrary()
        let folder = library.addFolder(named: "Production")
        library.upsert(profile("filed", in: folder.id))
        library.upsert(profile("loose"))

        #expect(library.profiles(in: folder.id).map(\.name) == ["filed"])
        #expect(library.profiles(in: nil).map(\.name) == ["loose"])
    }

    // MARK: - Nothing is orphaned

    @Test func aProfileNamingAFolderThatDoesNotExistIsShownAtTheRoot() {
        // A hand-edited file, or one written by a build that had the folder. Losing the
        // grouping is recoverable; losing the broker is not.
        let library = ConnectionLibrary(profiles: [profile("stranded", in: UUID())])

        #expect(library.profiles.count == 1)
        #expect(library.profiles(in: nil).map(\.name) == ["stranded"])
        #expect(library.profiles.first?.folderID == nil)
    }

    @Test func aFolderNamingAParentThatDoesNotExistMovesToTheRoot() {
        let orphan = Folder(name: "EU", parentID: UUID())
        let library = ConnectionLibrary(folders: [orphan])

        #expect(library.folders(in: nil).map(\.name) == ["EU"])
    }

    @Test func aCycleAmongFoldersIsBrokenSoItsContentsStayReachable() {
        let a = UUID()
        let b = UUID()
        let library = ConnectionLibrary(
            folders: [Folder(id: a, name: "A", parentID: b), Folder(id: b, name: "B", parentID: a)],
            profiles: [profile("inside", in: a)]
        )

        // Whatever the file claimed, both folders must be reachable from the root.
        #expect(library.folders(in: nil).count >= 1)
        #expect(library.profileIDs(under: nil).count == 1)
        var reachable: Set<UUID> = []
        func walk(_ parent: UUID?) {
            for folder in library.folders(in: parent) where reachable.insert(folder.id).inserted {
                walk(folder.id)
            }
        }
        walk(nil)
        #expect(reachable == [a, b])
    }

    @Test func duplicateFolderIDsAreReducedToOne() {
        let id = UUID()
        let library = ConnectionLibrary(folders: [Folder(id: id, name: "first"), Folder(id: id, name: "second")])

        #expect(library.folders.count == 1)
    }

    // MARK: - Ordering

    @Test func foldersSortBeforeProfilesInsideTheSameContainer() {
        var library = ConnectionLibrary()
        library.upsert(profile("loose"))
        let folder = library.addFolder(named: "Production")

        let rows = ConnectionOutline(library: library).rows

        #expect(rows.map(\.name) == ["Production", "loose"])
        #expect(rows.first?.item == .folder(folder.id))
    }

    @Test func theArraysAreRewrittenIntoTheOrderTheSidebarDrawsThem() {
        var library = ConnectionLibrary()
        let production = library.addFolder(named: "Production")
        library.upsert(profile("root-broker"))
        let eu = library.addFolder(named: "EU", in: production.id)
        library.upsert(profile("fra", in: eu.id))
        library.upsert(profile("prod-direct", in: production.id))

        #expect(library.folders.map(\.name) == ["Production", "EU"])
        // Depth first: the deepest container's profiles come before its parent's, and the
        // root's come last, exactly as the rows are drawn.
        #expect(library.profiles.map(\.name) == ["fra", "prod-direct", "root-broker"])
    }

    @Test func editingAProfileLeavesItWhereItWas() throws {
        var library = ConnectionLibrary()
        let folder = library.addFolder(named: "Production")
        library.upsert(profile("first", in: folder.id))
        library.upsert(profile("second", in: folder.id))

        var renamed = try #require(library.profiles(in: folder.id).first)
        renamed.host = "elsewhere.example.com"
        library.upsert(renamed)

        #expect(library.profiles(in: folder.id).map(\.name) == ["first", "second"])
    }

    // MARK: - Moving

    @Test func aProfileCanBeMovedIntoAFolderAndBackOut() {
        var library = ConnectionLibrary()
        let folder = library.addFolder(named: "Production")
        let broker = profile("mqtt-fra-1")
        library.upsert(broker)

        let filed = library.move(.profile(broker.id), into: folder.id)
        #expect(filed)
        #expect(library.profiles(in: folder.id).map(\.name) == ["mqtt-fra-1"])

        let unfiled = library.move(.profile(broker.id), into: nil)
        #expect(unfiled)
        #expect(library.profiles(in: nil).map(\.name) == ["mqtt-fra-1"])
    }

    @Test func movingBeforeASiblingReordersWithinTheContainer() {
        var library = ConnectionLibrary()
        let a = profile("a")
        let b = profile("b")
        let c = profile("c")
        for one in [a, b, c] { library.upsert(one) }

        let moved = library.move(.profile(c.id), into: nil, before: .profile(a.id))

        #expect(moved)
        #expect(library.profiles(in: nil).map(\.name) == ["c", "a", "b"])
    }

    @Test func movingWithNoSiblingPutsTheItemLast() {
        var library = ConnectionLibrary()
        let a = profile("a")
        let b = profile("b")
        for one in [a, b] { library.upsert(one) }

        let moved = library.move(.profile(a.id), into: nil)

        #expect(moved)
        #expect(library.profiles(in: nil).map(\.name) == ["b", "a"])
    }

    @Test func foldersNestToAnyDepth() {
        var library = ConnectionLibrary()
        let production = library.addFolder(named: "Production")
        let eu = library.addFolder(named: "EU", in: production.id)
        let frankfurt = library.addFolder(named: "Frankfurt", in: eu.id)

        #expect(library.displayPath(of: frankfurt.id) == "Production / EU / Frankfurt")
        #expect(library.isDescendant(frankfurt.id, of: production.id))
    }

    @Test func aFolderCannotBeMovedIntoItself() {
        var library = ConnectionLibrary()
        let folder = library.addFolder(named: "Production")

        let moved = library.move(.folder(folder.id), into: folder.id)

        #expect(moved == false)
        #expect(library.folders(in: nil).map(\.name) == ["Production"])
    }

    @Test func aFolderCannotBeMovedIntoItsOwnSubtree() {
        var library = ConnectionLibrary()
        let production = library.addFolder(named: "Production")
        let eu = library.addFolder(named: "EU", in: production.id)
        let frankfurt = library.addFolder(named: "Frankfurt", in: eu.id)

        // Allowing it would strand Production and everything under it off the root.
        let moved = library.move(.folder(production.id), into: frankfurt.id)

        #expect(moved == false)
        #expect(library.folders(in: nil).map(\.name) == ["Production"])
    }

    @Test func movingAFolderCarriesEverythingInsideIt() {
        var library = ConnectionLibrary()
        let production = library.addFolder(named: "Production")
        let eu = library.addFolder(named: "EU", in: production.id)
        let broker = profile("fra", in: eu.id)
        library.upsert(broker)
        let archive = library.addFolder(named: "Archive")

        let moved = library.move(.folder(eu.id), into: archive.id)

        #expect(moved)
        #expect(library.folders(in: archive.id).map(\.name) == ["EU"])
        #expect(library.profiles(in: eu.id).map(\.name) == ["fra"])
        #expect(library.displayPath(of: eu.id) == "Archive / EU")
    }

    @Test func movingAnItemThatIsNotThereIsRefused() {
        var library = ConnectionLibrary()

        let profileMoved = library.move(.profile(UUID()), into: nil)
        let folderMoved = library.move(.folder(UUID()), into: nil)

        #expect(profileMoved == false)
        #expect(folderMoved == false)
    }

    @Test func movingIntoAFolderThatIsNotThereIsRefused() {
        var library = ConnectionLibrary()
        let broker = profile("a")
        library.upsert(broker)

        let moved = library.move(.profile(broker.id), into: UUID())

        #expect(moved == false)
        #expect(library.profiles(in: nil).count == 1)
    }

    // MARK: - Deleting a folder

    @Test func deletingAFolderKeepsItsConnections() {
        var library = ConnectionLibrary()
        let folder = library.addFolder(named: "Production")
        library.upsert(profile("fra", in: folder.id))

        library.removeFolder(folder.id)

        #expect(library.folders.isEmpty)
        #expect(library.profiles.map(\.name) == ["fra"])
        #expect(library.profiles(in: nil).map(\.name) == ["fra"])
    }

    @Test func deletingANestedFolderMovesItsContentsUpOneLevel() {
        var library = ConnectionLibrary()
        let production = library.addFolder(named: "Production")
        let eu = library.addFolder(named: "EU", in: production.id)
        let frankfurt = library.addFolder(named: "Frankfurt", in: eu.id)
        library.upsert(profile("fra", in: eu.id))

        library.removeFolder(eu.id)

        // Into Production, not out to the root: one level up is where the user was looking.
        #expect(library.profiles(in: production.id).map(\.name) == ["fra"])
        #expect(library.folders(in: production.id).map(\.id) == [frankfurt.id])
    }

    // MARK: - Names

    @Test func aBlankFolderNameFallsBackToThePlaceholder() {
        var library = ConnectionLibrary()
        let folder = library.addFolder(named: "   ")

        #expect(library.folder(folder.id)?.name == Folder.untitled)

        library.renameFolder(folder.id, to: "\n\t ")
        #expect(library.folder(folder.id)?.name == Folder.untitled)

        library.renameFolder(folder.id, to: "  Production  ")
        #expect(library.folder(folder.id)?.name == "Production")
    }

    // MARK: - Counting

    @Test func aFolderCountsEveryConnectionBeneathIt() {
        var library = ConnectionLibrary()
        let production = library.addFolder(named: "Production")
        let eu = library.addFolder(named: "EU", in: production.id)
        library.upsert(profile("fra", in: eu.id))
        library.upsert(profile("ams", in: eu.id))
        library.upsert(profile("direct", in: production.id))
        library.upsert(profile("loose"))

        #expect(library.profileIDs(under: production.id).count == 3)
        #expect(library.profileIDs(under: eu.id).count == 2)
    }
}
