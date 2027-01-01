import Foundation
import Testing

@testable import RenameKit

@Suite("Engine: skipping, extensions, collisions, force unique")
struct EngineTests {
    @Test("an unchecked row is left untouched")
    func disabledRowSkipped() {
        // Arrange
        var file = items(["photo.jpg"])[0]
        file.isEnabled = false
        // Act
        let plan = RenameEngine.plan(
            items: [file], function: .prepend(text: "x-"), options: RenameOptions(),
            provider: FakeMetadataProvider())
        // Assert
        #expect(plan.first?.willRename == false)
        #expect(plan.first?.proposedName == "photo.jpg")
    }

    @Test("a function that produces the same name does not rename")
    func unchangedNameSkips() {
        let plan = RenameEngine.plan(
            items: items(["photo.jpg"]), function: .prepend(text: ""), options: RenameOptions(),
            provider: FakeMetadataProvider())
        #expect(plan.first?.willRename == false)
    }

    @Test("two rows resolving to one name are both flagged as duplicates")
    func duplicateResultsFlagged() {
        // Arrange: a regex that maps every base to the literal "same".
        let function = RenameFunction.regex(pattern: ".+", template: "same")
        // Act
        let plan = RenameEngine.plan(
            items: items(["a.txt", "b.txt"]), function: function,
            options: RenameOptions(hideExtension: true), provider: FakeMetadataProvider())
        // Assert
        #expect(plan.allSatisfy { $0.issue == .duplicateResult })
        #expect(plan.allSatisfy { !$0.willRename })
    }

    @Test("Force Unique bumps the colliding name with a counter")
    func forceUniqueBumps() {
        let function = RenameFunction.regex(pattern: ".+", template: "same")
        let plan = RenameEngine.plan(
            items: items(["a.txt", "b.txt"]), function: function,
            options: RenameOptions(hideExtension: true, forceUnique: true),
            provider: FakeMetadataProvider())
        #expect(plan.map(\.proposedName) == ["same.txt", "same 1.txt"])
        #expect(plan.allSatisfy { $0.issue == nil && $0.willRename })
    }

    @Test("a name already on disk outside the batch is flagged as a collision")
    func diskCollisionFlagged() {
        // Arrange: the target "report.txt" already exists on disk.
        let provider = FakeMetadataProvider(existingNames: ["report.txt"])
        // Act
        let plan = RenameEngine.plan(
            items: items(["draft.txt"]), function: .replaceFirst(find: "draft", with: "report"),
            options: RenameOptions(), provider: provider)
        // Assert
        #expect(plan.first?.issue == .collision)
        #expect(plan.first?.willRename == false)
    }

    @Test("Force Unique steps past a name that already exists on disk")
    func forceUniquePastDisk() {
        let provider = FakeMetadataProvider(existingNames: ["report.txt"])
        let plan = RenameEngine.plan(
            items: items(["draft.txt"]), function: .replaceFirst(find: "draft", with: "report"),
            options: RenameOptions(forceUnique: true), provider: provider)
        #expect(plan.first?.proposedName == "report 1.txt")
        #expect(plan.first?.willRename == true)
    }

    @Test("a case-only rename is not a false collision with itself")
    func caseOnlyRenameNotCollision() {
        // A case-insensitive file system reports the new-case name as existing,
        // because it is the same file — this must not block the rename.
        let provider = FakeMetadataProvider(existingNames: ["photo.jpg"])
        let plan = RenameEngine.plan(
            items: items(["PHOTO.JPG"]), function: .changeCase(.lower),
            options: RenameOptions(), provider: provider)
        #expect(plan.first?.proposedName == "photo.jpg")
        #expect(plan.first?.issue == nil)
        #expect(plan.first?.willRename == true)
    }

    @Test("a result that is empty is flagged as an invalid name")
    func emptyNameInvalid() {
        // "ab" with no extension, remove 2 from the end → "".
        let plan = RenameEngine.plan(
            items: items(["ab"]), function: .removeCharacters(.fromEnd(count: 2)),
            options: RenameOptions(), provider: FakeMetadataProvider())
        #expect(plan.first?.issue == .invalidName)
        #expect(plan.first?.willRename == false)
    }

    @Test("Hide Extensions strips the extension from the displayed name only")
    func displayNameHidesExtension() {
        // Off: the name is shown whole.
        #expect(RenameOptions(hideExtension: false).displayName(for: "photo.jpg") == "photo.jpg")
        // On: only the extension is hidden for display.
        #expect(RenameOptions(hideExtension: true).displayName(for: "photo.jpg") == "photo")
        // A name with no extension is unchanged either way.
        #expect(RenameOptions(hideExtension: true).displayName(for: "notes") == "notes")
    }

    @Test(
        "a folder's name is all name: a dot in it starts no extension",
        arguments: [
            (RenameFunction.append(text: "-old"), "v1.2-old"), (.changeCase(.snake), "v1_2"),
            (.sequence(SequenceConfig(placement: .replaceAll)), "001"),
        ])
    func folderHasNoExtension(function: RenameFunction, name: String) {
        let folder = FileItem(url: URL(filePath: "/tmp/fnc-test/v1.2"), isFolder: true)
        let plan = RenameEngine.plan(
            items: [folder], function: function, options: RenameOptions(hideExtension: true),
            provider: FakeMetadataProvider())
        #expect(plan.first?.proposedName == name)
        #expect(RenameOptions(hideExtension: true).displayName(for: "v1.2", isFolder: true) == "v1.2")
    }

    @Test("two targets differing only in case are flagged as duplicates")
    func caseOnlyDuplicatesFlagged() {
        // On a case-insensitive volume "Same.txt" and "same.txt" are one file,
        // so both rows must be blocked rather than one silently clobbering.
        let plan = RenameEngine.plan(
            items: items(["Same-1.txt", "same-2.txt"]),
            function: .regex(pattern: #"-\d+"#, template: ""),
            options: RenameOptions(), provider: FakeMetadataProvider())
        #expect(plan.map(\.proposedName) == ["Same.txt", "same.txt"])
        #expect(plan.allSatisfy { $0.issue == .duplicateResult && !$0.willRename })
    }

    @Test("Force Unique bumps a target that differs from another only in case")
    func forceUniqueCaseOnly() {
        let plan = RenameEngine.plan(
            items: items(["Same-1.txt", "same-2.txt"]),
            function: .regex(pattern: #"-\d+"#, template: ""),
            options: RenameOptions(forceUnique: true), provider: FakeMetadataProvider())
        #expect(plan.map(\.proposedName) == ["Same.txt", "same 1.txt"])
        #expect(plan.allSatisfy { $0.issue == nil && $0.willRename })
    }

    @Test("two spellings the disk takes as one name are flagged as duplicates")
    func caseFoldedDuplicatesFlagged() {
        // APFS has "straße" and "strasse" as one file; lower case alone doesn't.
        let plan = RenameEngine.plan(
            items: items(["1 straße.txt", "2 STRASSE.txt"]),
            function: .removeCharacters(.range(location: 0, length: 2)),
            options: RenameOptions(), provider: FakeMetadataProvider())
        #expect(plan.allSatisfy { $0.issue == .duplicateResult })
    }

    @Test("Force Unique leaves a file that already has one of the numbered names alone")
    func forceUniqueKeepsOwnNumber() {
        // Arrange: as an earlier Force Unique left them, in another order.
        let names = ["same.txt", "same 1.txt", "same 3.txt", "same 2.txt"]
        // Act
        let plan = RenameEngine.plan(
            items: items(names), function: .regex(pattern: ".+", template: "same"),
            options: RenameOptions(hideExtension: true, forceUnique: true),
            provider: FakeMetadataProvider(existingNames: Set(names)))
        // Assert
        #expect(plan.allSatisfy { !$0.willRename })
    }

    @Test("Force Unique looks at the disk a couple of times a file, however many want one name")
    func forceUniqueDiskReads() {
        // Arrange: counting from 1 for each file would look 20,000 times.
        let provider = CountingProvider()
        // Act
        let plan = RenameEngine.plan(
            items: items((1...200).map { "\($0).txt" }), function: .regex(pattern: ".+", template: "same"),
            options: RenameOptions(hideExtension: true, forceUnique: true), provider: provider)
        // Assert
        #expect(plan.last?.proposedName == "same 199.txt")
        #expect(provider.existsCalls <= 400)
    }

    @Test(
        "the plan checks the path the move will use",
        arguments: ["new.txt", "Acme/new.txt", "a b#c%20?.txt", "é.txt"])
    func plannedPathIsMovedPath(name: String) {
        for folder in ["/", "/tmp/fnc-test", "/tmp/a b#c"] {
            let item = FileItem(url: URL(filePath: folder).appending(component: "old.txt"))
            #expect(item.path(renamedTo: name) == item.url.renamed(to: name).filePath)
        }
    }

    @Test("two files in different folders may take the same name")
    func crossDirectorySameNameAllowed() {
        let plan = RenameEngine.plan(
            items: items(["x.txt"], in: URL(fileURLWithPath: "/tmp/fnc-a"))
                + items(["y.txt"], in: URL(fileURLWithPath: "/tmp/fnc-b")),
            function: .regex(pattern: ".+", template: "out.txt"),
            options: RenameOptions(), provider: FakeMetadataProvider())
        #expect(plan.allSatisfy { $0.proposedName == "out.txt" })
        #expect(plan.allSatisfy { $0.issue == nil && $0.willRename })
    }

    @Test("a result of \".\" or \"..\" is an invalid name")
    func dotNamesInvalid() {
        let plan = RenameEngine.plan(
            items: items(["x"]), function: .replaceAll(find: "x", with: "."),
            options: RenameOptions(), provider: FakeMetadataProvider())
        #expect(plan.first?.issue == .invalidName)
    }

    @Test("planOverride validates and flags collisions through the provider")
    func planOverrideRules() {
        let item = items(["draft.txt"])[0]
        let provider = FakeMetadataProvider(existingNames: ["taken.txt"])
        // A clean new name renames.
        #expect(
            RenameEngine.planOverride(name: "final.txt", for: item, provider: provider).willRename)
        // A name already on disk is a collision (seen via the injected provider).
        #expect(
            RenameEngine.planOverride(name: "taken.txt", for: item, provider: provider).issue
                == .collision)
        // An empty name is invalid; the unchanged name is a no-op.
        #expect(
            RenameEngine.planOverride(name: "", for: item, provider: provider).issue == .invalidName)
        #expect(
            !RenameEngine.planOverride(name: "draft.txt", for: item, provider: provider).willRename)
    }

    @Test("a shift onto names the batch vacates is allowed, not flagged")
    func shiftChainAllRename() {
        // 1,2,3 all exist on disk; renumber to 2,3,4. Each target but the last
        // is occupied by a file that the batch itself moves, so none collide.
        let provider = FakeMetadataProvider(existingNames: ["1.txt", "2.txt", "3.txt"])
        let config = SequenceConfig(placement: .replaceAll, digits: 1, start: 2, sort: .custom)
        let plan = RenameEngine.plan(
            items: items(["1.txt", "2.txt", "3.txt"]), function: .sequence(config),
            options: RenameOptions(hideExtension: true), provider: provider)
        #expect(plan.map(\.proposedName) == ["2.txt", "3.txt", "4.txt"])
        #expect(plan.allSatisfy { $0.issue == nil && $0.willRename })
    }

    @Test("a swap cycle is allowed, not flagged as a mutual collision")
    func swapCycleAllRename() {
        // Table order 2,1 renumbered from 1 swaps the two names; both exist on
        // disk, but each is the other's source, so both rename.
        let provider = FakeMetadataProvider(existingNames: ["1.txt", "2.txt"])
        let config = SequenceConfig(placement: .replaceAll, digits: 1, start: 1, sort: .custom)
        let plan = RenameEngine.plan(
            items: items(["2.txt", "1.txt"]), function: .sequence(config),
            options: RenameOptions(hideExtension: true), provider: provider)
        #expect(plan.map(\.proposedName) == ["1.txt", "2.txt"])
        #expect(plan.allSatisfy { $0.issue == nil && $0.willRename })
    }

    @Test("a shift across packages sees the names the batch vacates")
    func packageShiftAllRename() {
        // Arrange: packages as a folder walk finds them, with a trailing "/".
        // A target built from a name has none, yet names the same path.
        let folder = URL(filePath: "/tmp/fnc-test/", directoryHint: .isDirectory)
        let packages = ["1.app", "2.app"].map {
            FileItem(url: folder.appending(component: $0, directoryHint: .isDirectory))
        }
        let provider = FakeMetadataProvider(existingNames: ["1.app", "2.app"])
        let config = SequenceConfig(placement: .replaceAll, digits: 1, start: 2, sort: .custom)

        // Act
        let plan = RenameEngine.plan(
            items: packages, function: .sequence(config),
            options: RenameOptions(hideExtension: true), provider: provider)

        // Assert: 1 → 2 is allowed because 2 moves out to 3.
        #expect(plan.map(\.proposedName) == ["2.app", "3.app"])
        #expect(plan.allSatisfy { $0.issue == nil && $0.willRename })
    }

    @Test("a target held by a file that stays put is still a collision")
    func collisionWhenOccupantStaysPut() {
        // "b.txt" is in the list but unchanged (it does not move), so renaming
        // a.txt → b.txt must still be blocked.
        let provider = FakeMetadataProvider(existingNames: ["b.txt"])
        let plan = RenameEngine.plan(
            items: items(["a.txt", "b.txt"]), function: .replaceAll(find: "a", with: "b"),
            options: RenameOptions(hideExtension: true), provider: provider)
        #expect(plan.first?.proposedName == "b.txt")
        #expect(plan.first?.issue == .collision)
        #expect(plan.first?.willRename == false)
    }

    @Test("actionableRenames keeps only the rows that will change cleanly")
    func actionableFilter() {
        let provider = FakeMetadataProvider(existingNames: ["taken.txt"])
        let plan = RenameEngine.plan(
            items: items(["a.txt", "taken-src.txt"]),
            function: .replaceFirst(find: "a.txt", with: "b.txt"),
            options: RenameOptions(), provider: provider)
        let actionable = RenameEngine.actionableRenames(plan)
        #expect(actionable.count == 1)
        #expect(actionable.first?.proposedName == "b.txt")
    }

    @Test(
        "a function that empties the name is flagged invalid, never a hidden \".ext\"",
        arguments: [
            RenameFunction.removeCharacters(.fromEnd(count: 5)),
            .removeCharacters(.range(location: 0, length: 99)),
            .replaceAll(find: "ab", with: ""),
            .regex(pattern: ".*", template: ""),
        ])
    func emptiedNameIsInvalid(function: RenameFunction) {
        // With Hide Extensions on, an emptied base would rejoin as ".jpg".
        let plan = RenameEngine.plan(
            items: items(["ab.jpg"]), function: function,
            options: RenameOptions(hideExtension: true), provider: FakeMetadataProvider())
        #expect(plan.first?.issue == .invalidName)
        #expect(plan.first?.willRename == false)
    }

    @Test("a name left as only spaces is flagged invalid")
    func blankNameIsInvalid() {
        let plan = RenameEngine.plan(
            items: items(["ab.jpg"]), function: .replaceAll(find: "ab", with: "  "),
            options: RenameOptions(hideExtension: true), provider: FakeMetadataProvider())
        #expect(plan.first?.issue == .invalidName)
    }

    @Test(
        "a name longer than the disk allows is flagged, and one that just fits is not",
        arguments: [("n", 255), ("é", 127), ("日", 255), ("😀", 127)])
    func nameLength(character: String, most: Int) {
        // Arrange: the file is called one character; padding makes the rest.
        let file = items([character])
        func issue(length: Int) -> RenameIssue? {
            RenameEngine.plan(
                items: file,
                function: .insertCharacters(text: character, mode: .fromEnd, padToLength: length),
                options: RenameOptions(), provider: FakeMetadataProvider()
            ).first?.issue
        }
        // Act / Assert
        #expect(issue(length: most) == nil)
        #expect(issue(length: most + 1) == .tooLong)
        #expect(issue(length: 10_000_000) == .tooLong)
    }

    @Test("a number from Force Unique that no longer fits is flagged")
    func forceUniqueTooLong() {
        let long = String(repeating: "n", count: 251)
        let plan = RenameEngine.plan(
            items: items(["a.txt", "b.txt"]), function: .regex(pattern: ".+", template: long),
            options: RenameOptions(hideExtension: true, forceUnique: true), provider: FakeMetadataProvider())
        #expect(plan.map(\.issue) == [nil, .tooLong])
    }

    @Test(
        "a name that would start with a dot is flagged, as the file would vanish from Finder",
        arguments: [
            ("IMG.holiday.jpg", RenameFunction.removeCharacters(.range(location: 0, length: 3)), true),
            ("abc.jpg", .removeCharacters(.range(location: 0, length: 3)), false),
            ("env.txt", .prepend(text: "."), true),
        ])
    func hiddenNameFlagged(name: String, function: RenameFunction, hidesExtension: Bool) {
        let plan = RenameEngine.plan(
            items: items([name]), function: function,
            options: RenameOptions(hideExtension: hidesExtension), provider: FakeMetadataProvider())
        #expect(plan.first?.issue == .hidden)
    }

    @Test("a file that is hidden already can be renamed as one")
    func hiddenFileStaysRenamable() {
        #expect(proposedName(".gitignore", .append(text: "-old")) == ".gitignore-old")
    }

    @Test("a name typed by hand may start with a dot")
    func hiddenNameByHand() {
        let plan = RenameEngine.planOverride(
            name: ".env", for: items(["env.txt"])[0], provider: FakeMetadataProvider())
        #expect(plan.willRename)
    }

    @Test("metadata is read only for a Date stamp that uses it")
    func metadataReadOnlyWhenUsed() {
        let files = items(["a.jpg", "b.jpg"])
        let provider = CountingProvider()

        _ = RenameEngine.plan(
            items: files, function: .prepend(text: "x"), options: RenameOptions(),
            provider: provider)
        _ = RenameEngine.plan(
            items: files, function: .date(DateConfig(source: .custom(Date()))),
            options: RenameOptions(), provider: provider)
        #expect(provider.calls == 0)

        _ = RenameEngine.plan(
            items: files, function: .date(DateConfig(source: .fileCreated)),
            options: RenameOptions(), provider: provider)
        #expect(provider.calls == 2)
    }
}

/// Counts reads of the disk. The engine calls it synchronously on the test's
/// own thread, so the unsynchronised counters are safe here.
private final class CountingProvider: FileMetadataProvider, @unchecked Sendable {
    var calls = 0
    var existsCalls = 0

    func metadata(for url: URL, reading fields: MetadataFields) -> FileMetadata {
        calls += 1
        return FileMetadata()
    }

    func fileExists(atPath path: String) -> Bool {
        existsCalls += 1
        return false
    }

    func isFolder(atPath path: String) -> Bool { false }
}
