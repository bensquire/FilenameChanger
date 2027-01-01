import Foundation
import Testing

@testable import RenameApp
@testable import RenameKit

/// End-to-end tests of the real Rename-button path: `AppModel.performRename`
/// moving actual files on disk via the default `SystemFileMetadataProvider`,
/// and ⌘Z undoing the whole batch. The function-level suites use a fake that
/// never touches the file system; these do, so the move itself and the
/// `UndoManager` wiring are covered too.
@MainActor
@Suite("Rename on disk: performRename + undo")
struct RenameOnDiskTests {
    /// The real `SystemFileMetadataProvider` and move, so this is the path
    /// the Rename button takes.
    private func makeModel(
        in sandbox: Sandbox, moveItem: ((URL, URL) throws -> Void)? = nil
    ) -> AppModel {
        makeTestModel(
            provider: SystemFileMetadataProvider(), storeIn: sandbox.url("store"), moveItem: moveItem)
    }

    @Test("Prepend actually renames the files on disk")
    func performRenameMovesFiles() throws {
        // Arrange: three real files, a model pointed at them, Prepend "2026-".
        let sandbox = try Sandbox(["a.txt", "b.txt", "c.txt"])
        let model = makeModel(in: sandbox)
        model.add(urls: sandbox.urls(["a.txt", "b.txt", "c.txt"]))
        model.step.kind = .prepend
        model.step.prependText = "2026-"

        // Act
        model.performRename(undoManager: nil)

        // Assert: new names on disk, old names gone, and the table's URLs moved.
        for name in ["2026-a.txt", "2026-b.txt", "2026-c.txt"] {
            #expect(sandbox.exists(name))
        }
        for name in ["a.txt", "b.txt", "c.txt"] {
            #expect(!sandbox.exists(name))
        }
        #expect(model.items.map(\.originalName) == ["2026-a.txt", "2026-b.txt", "2026-c.txt"])
        #expect(model.history.first?.rows.count == 3)
    }

    @Test("Undo moves the whole batch back")
    func undoRestoresOriginalNames() throws {
        let sandbox = try Sandbox(["a.txt", "b.txt"])
        let model = makeModel(in: sandbox)
        model.add(urls: sandbox.urls(["a.txt", "b.txt"]))
        model.step.kind = .prepend
        model.step.prependText = "x-"
        let undo = UndoManager()

        model.performRename(undoManager: undo)
        #expect(sandbox.exists("x-a.txt") && !sandbox.exists("a.txt"))

        undo.undo()

        #expect(sandbox.exists("a.txt") && sandbox.exists("b.txt"))
        #expect(!sandbox.exists("x-a.txt") && !sandbox.exists("x-b.txt"))
        #expect(model.items.map(\.originalName) == ["a.txt", "b.txt"])

        // Redo re-applies the batch.
        undo.redo()
        #expect(sandbox.exists("x-a.txt") && sandbox.exists("x-b.txt"))
        #expect(model.items.map(\.originalName) == ["x-a.txt", "x-b.txt"])
    }

    @Test("renameSingle renames one file and records history")
    func renameSingleMovesOneFile() throws {
        let sandbox = try Sandbox(["a.txt", "b.txt"])
        let model = makeModel(in: sandbox)
        model.add(urls: sandbox.urls(["a.txt", "b.txt"]))
        let id = model.items[0].id

        let ok = model.renameSingle(id, to: "renamed.txt", undoManager: nil)

        #expect(ok)
        #expect(sandbox.exists("renamed.txt") && !sandbox.exists("a.txt"))
        #expect(sandbox.exists("b.txt"))
        #expect(model.items.map(\.originalName) == ["renamed.txt", "b.txt"])
        #expect(model.history.first?.rows.first?.renamed == "renamed.txt")
    }

    @Test("renameSingle refuses a name that is already taken")
    func renameSingleRefusesCollision() throws {
        let sandbox = try Sandbox(["a.txt", "b.txt"])
        let model = makeModel(in: sandbox)
        model.add(urls: sandbox.urls(["a.txt"]))

        let ok = model.renameSingle(model.items[0].id, to: "b.txt", undoManager: nil)

        #expect(!ok)
        #expect(model.renameFailures == ["b.txt: \(RenameIssue.collision.explanation)"])
        #expect(sandbox.exists("a.txt") && sandbox.exists("b.txt"))
    }

    @Test("renameSingle refuses an invalid name and reports it")
    func renameSingleRefusesInvalid() throws {
        let sandbox = try Sandbox(["a.txt"])
        let model = makeModel(in: sandbox)
        model.add(urls: sandbox.urls(["a.txt"]))

        let ok = model.renameSingle(model.items[0].id, to: "a/b.txt", undoManager: nil)

        #expect(!ok)
        #expect(model.renameFailures == ["a/b.txt: \(RenameIssue.invalidName.explanation)"])
        #expect(sandbox.exists("a.txt"))
    }

    @Test("a row blocked by a collision is left on disk untouched")
    func blockedRowIsNotMoved() throws {
        // "report.txt" already exists, so renaming draft → report must be skipped;
        // both files stay as they are.
        let sandbox = try Sandbox(["draft.txt", "report.txt"])
        let model = makeModel(in: sandbox)
        model.add(urls: sandbox.urls(["draft.txt"]))
        model.step.kind = .replaceFirst
        model.step.findText = "draft"
        model.step.replaceText = "report"

        model.performRename(undoManager: nil)

        #expect(sandbox.exists("draft.txt"))
        #expect(sandbox.exists("report.txt"))
        #expect(model.history.isEmpty)
    }

    @Test("a collision never overwrites the existing file's contents")
    func collisionDoesNotClobberContents() throws {
        // Data-integrity guarantee: renaming onto an existing name is refused by
        // FileManager.moveItem (it never overwrites), so the target keeps its
        // bytes and the source keeps its own.
        let sandbox = try Sandbox(["draft.txt", "report.txt"])
        sandbox.file("draft.txt", contents: "SOURCE")
        sandbox.file("report.txt", contents: "PRECIOUS")
        let model = makeModel(in: sandbox)
        model.add(urls: sandbox.urls(["draft.txt"]))
        model.step.kind = .replaceFirst
        model.step.findText = "draft"
        model.step.replaceText = "report"

        model.performRename(undoManager: nil)

        #expect(sandbox.contents(of: "report.txt") == "PRECIOUS")  // untouched
        #expect(sandbox.contents(of: "draft.txt") == "SOURCE")  // not moved
    }

    @Test("a swap renames both files through a temp, content intact")
    func swapRenamesBothFiles() throws {
        // Table order [2.txt, 1.txt] renumbered from 1 swaps the two names. The
        // executor must route one file through a temp so neither is clobbered.
        let sandbox = try Sandbox(["2.txt", "1.txt"])
        sandbox.file("2.txt", contents: "TWO")
        sandbox.file("1.txt", contents: "ONE")
        let model = makeModel(in: sandbox)
        model.add(urls: sandbox.urls(["2.txt", "1.txt"]))
        model.step.kind = .sequence
        model.step.sequence = SequenceConfig(placement: .replaceAll, digits: 1, start: 1, sort: .custom)

        model.performRename(undoManager: nil)

        #expect(model.renameFailures.isEmpty)
        #expect(sandbox.contents(of: "1.txt") == "TWO")  // old 2.txt's bytes
        #expect(sandbox.contents(of: "2.txt") == "ONE")  // old 1.txt's bytes
        // No temp files left behind.
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: sandbox.root.path)
            .filter { $0.hasPrefix(".filenamechanger-rename") }
        #expect(leftovers.isEmpty)
    }

    @Test("a shift renumber preserves every file's content")
    func shiftRenumberPreservesContent() throws {
        let sandbox = try Sandbox(["1.txt", "2.txt", "3.txt"])
        sandbox.file("1.txt", contents: "A")
        sandbox.file("2.txt", contents: "B")
        sandbox.file("3.txt", contents: "C")
        let model = makeModel(in: sandbox)
        model.add(urls: sandbox.urls(["1.txt", "2.txt", "3.txt"]))
        model.step.kind = .sequence
        model.step.sequence = SequenceConfig(placement: .replaceAll, digits: 1, start: 2, sort: .custom)

        model.performRename(undoManager: nil)

        #expect(model.renameFailures.isEmpty)
        #expect(!sandbox.exists("1.txt"))
        #expect(sandbox.contents(of: "2.txt") == "A")
        #expect(sandbox.contents(of: "3.txt") == "B")
        #expect(sandbox.contents(of: "4.txt") == "C")
    }

    @Test("undo of a swap restores the original names and content")
    func undoSwap() throws {
        let sandbox = try Sandbox(["2.txt", "1.txt"])
        sandbox.file("2.txt", contents: "TWO")
        sandbox.file("1.txt", contents: "ONE")
        let model = makeModel(in: sandbox)
        model.add(urls: sandbox.urls(["2.txt", "1.txt"]))
        model.step.kind = .sequence
        model.step.sequence = SequenceConfig(placement: .replaceAll, digits: 1, start: 1, sort: .custom)
        let undo = UndoManager()

        model.performRename(undoManager: undo)
        #expect(sandbox.contents(of: "1.txt") == "TWO")  // swapped

        undo.undo()

        #expect(sandbox.contents(of: "1.txt") == "ONE")  // restored
        #expect(sandbox.contents(of: "2.txt") == "TWO")
    }

    @Test("a case-only rename succeeds and preserves the file")
    func caseOnlyRenamePreservesFile() throws {
        // Change Case to a case variant is a rename to a name a case-insensitive
        // volume already "has" (the file itself). It must still rename, not fail
        // or lose the file.
        let sandbox = try Sandbox(["photo.txt"])
        sandbox.file("photo.txt", contents: "PIXELS")
        let model = makeModel(in: sandbox)
        model.add(urls: sandbox.urls(["photo.txt"]))
        model.step.kind = .changeCase
        model.step.textCase = .upper

        model.performRename(undoManager: nil)

        #expect(model.items.map(\.originalName) == ["PHOTO.txt"])
        #expect(sandbox.contents(of: "PHOTO.txt") == "PIXELS")
        #expect(model.renameFailures.isEmpty)
    }

    @Test("a rollback that can't finish says where the file was left")
    func failedRollbackIsReported() throws {
        // Arrange: Prepend over a.txt and b.txt. The injected mover lets a's
        // move through, then fails b's (forcing a rollback) and a's move back.
        let sandbox = try Sandbox(["a.txt", "b.txt"])
        var moves = 0
        let model = makeModel(in: sandbox) {
            from, to in
            moves += 1
            guard moves == 1 else { throw CocoaError(.fileWriteUnknown) }
            try FileManager.default.moveItem(at: from, to: to)
        }
        model.add(urls: sandbox.urls(["a.txt", "b.txt"]))
        model.step.kind = .prepend
        model.step.prependText = "x-"

        // Act
        model.performRename(undoManager: nil)

        // Assert: both problems are reported, the table points at where "a"
        // really is, and the failed batch isn't recorded as history.
        let reason = CocoaError(.fileWriteUnknown).localizedDescription
        #expect(model.renameFailures == ["x-b.txt: \(reason)", "a.txt (left as x-a.txt)"])
        #expect(sandbox.exists("x-a.txt"))
        #expect(model.items.map(\.originalName) == ["x-a.txt", "b.txt"])
        #expect(model.history.isEmpty)
    }

    @Test(
        "a folder and a file inside it are renamed together, and undone together",
        arguments: [["Trip", "Trip/a.txt", "Trip/b.txt"], ["Trip/a.txt", "Trip/b.txt", "Trip"]])
    func folderAndContents(order: [String]) throws {
        // Arrange: b.txt is listed but unticked, so only its folder moves it.
        let sandbox = try Sandbox()
        sandbox.file("Trip/a.txt", contents: "A")
        sandbox.file("Trip/b.txt", contents: "B")
        let model = makeModel(in: sandbox)
        model.add(urls: sandbox.urls(order))
        let unticked = try #require(model.items.first { $0.originalName == "b.txt" })
        model.setEnabled(false, for: unticked.id)
        model.step.kind = .prepend
        model.step.prependText = "x-"
        let undo = UndoManager()

        // Act / Assert: renamed, with every row pointing at its file…
        model.performRename(undoManager: undo)
        #expect(model.renameFailures.isEmpty)
        #expect(sandbox.contents(of: "x-Trip/x-a.txt") == "A")
        #expect(sandbox.contents(of: "x-Trip/b.txt") == "B")
        #expect(!sandbox.exists("Trip"), "no empty folder is left under the old name")
        #expect(
            model.items.allSatisfy { FileManager.default.fileExists(atPath: $0.url.filePath) })

        // …and put back.
        undo.undo()
        #expect(sandbox.contents(of: "Trip/a.txt") == "A")
        #expect(!sandbox.exists("x-Trip"))
        #expect(Set(model.items.map(\.url.filePath)) == Set(sandbox.urls(order).map(\.filePath)))
    }

    @Test("a name too long for the disk is left out, and the rest of the batch goes ahead")
    func tooLongNameIsSkipped() throws {
        // Arrange: "2026-10-27 " takes the long name to 260 characters.
        let long = String(repeating: "n", count: 245) + ".txt"
        let sandbox = try Sandbox(["a.txt", long])
        let model = makeModel(in: sandbox)
        model.add(urls: sandbox.urls([long, "a.txt"]))
        model.step.prependText = "2026-10-27 "

        // Act
        model.performRename(undoManager: nil)

        // Assert
        #expect(model.renameFailures.isEmpty)
        #expect(sandbox.exists("2026-10-27 a.txt"))
        #expect(sandbox.exists(long))
    }

    @Test(
        "the longest name the plan allows is the longest the disk takes",
        arguments: [("n", 255), ("é", 127), ("😀", 127)])
    func longestNameOnDisk(character: String, most: Int) throws {
        let sandbox = try Sandbox(["a"])
        let longest = sandbox.url(String(repeating: character, count: most))

        #expect(throws: (any Error).self) {
            try FileMover.moveExclusively(
                from: sandbox.url("a"), to: sandbox.url(String(repeating: character, count: most + 1)))
        }
        try FileMover.moveExclusively(from: sandbox.url("a"), to: longest)
        #expect(FileManager.default.fileExists(atPath: longest.filePath))
    }

    @Test("a link whose target has gone still has its name, so a rename onto it is flagged")
    func brokenLinkIsInTheWay() throws {
        let sandbox = try Sandbox(["draft.txt"])
        try FileManager.default.createSymbolicLink(
            atPath: sandbox.url("report.txt").filePath, withDestinationPath: "/nowhere")
        let model = makeModel(in: sandbox)
        model.add(urls: [sandbox.url("draft.txt")])
        model.step.kind = .replaceFirst
        model.step.findText = "draft"
        model.step.replaceText = "report"

        #expect(model.plan.first?.issue == .collision)
    }

    @Test("a folder is told from a file, and from a package, when it is added")
    func foldersToldApart() throws {
        // Arrange: a folder, a link to it, a package, which keeps its ".app",
        // and a file.
        let sandbox = try Sandbox(["v1.2.txt"])
        sandbox.directory("v1.2")
        sandbox.directory("Tool.app/Contents")
        try FileManager.default.createSymbolicLink(
            at: sandbox.url("link.d"), withDestinationURL: sandbox.url("v1.2"))
        let model = makeModel(in: sandbox)
        model.add(urls: sandbox.urls(["v1.2", "link.d", "Tool.app", "v1.2.txt"]))
        model.step.kind = .append
        model.step.appendText = "-old"

        // Act
        model.performRename(undoManager: nil)

        // Assert
        #expect(
            model.items.map(\.originalName)
                == ["v1.2-old", "link.d-old", "Tool-old.app", "v1.2-old.txt"])
    }

    @Test("a file whose folder has gone just fails: no folder is made for it")
    func vanishedFolderIsNotRemade() throws {
        let sandbox = try Sandbox(["Trip/a.txt"])
        let model = makeModel(in: sandbox)
        model.add(urls: [sandbox.url("Trip/a.txt")])
        model.step.prependText = "x-"
        try FileManager.default.removeItem(at: sandbox.url("Trip"))

        model.performRename(undoManager: nil)

        #expect(!model.renameFailures.isEmpty)
        #expect(!sandbox.exists("Trip"))
    }
}

/// The move itself, at the level of two paths.
@Suite("FileMover: a move never replaces a file")
struct ExclusiveMoveTests {
    @Test("a name that is taken is refused, and both files keep their contents")
    func takenNameRefused() throws {
        let sandbox = try Sandbox()
        sandbox.file("a", contents: "SOURCE")
        sandbox.file("b", contents: "PRECIOUS")

        #expect(throws: RenameIssue.collision) {
            try FileMover.moveExclusively(from: sandbox.url("a"), to: sandbox.url("b"))
        }

        #expect(sandbox.contents(of: "a") == "SOURCE")
        #expect(sandbox.contents(of: "b") == "PRECIOUS")
    }

    @Test("a file made under the name at the same moment is never replaced")
    func racedNameRefused() throws {
        // Arrange: 200 rounds of two threads after one name, this one moving a
        // file to it and the other making a new file there, only if it is free.
        // Looking first and moving after, as FileManager does, loses nearly
        // every time the two meet.
        let sandbox = try Sandbox()
        let (from, to) = (sandbox.url("source"), sandbox.url("target"))
        let start = DispatchSemaphore(value: 0)
        let finish = DispatchSemaphore(value: 0)
        let rounds = 200
        nonisolated(unsafe) var wasMade = false  // handed over by the semaphores
        Thread.detachNewThread {
            for _ in 0..<rounds {
                start.wait()
                let file = open(to.filePath, O_CREAT | O_EXCL | O_WRONLY, 0o644)
                wasMade = file >= 0
                if file >= 0 { close(file) }
                finish.signal()
            }
        }

        // Act
        var replaced = 0
        for _ in 0..<rounds {
            unlink(to.filePath)
            sandbox.file("source")
            start.signal()
            let wasMoved = (try? FileMover.moveExclusively(from: from, to: to)) != nil
            finish.wait()
            // Only one can have the name; both means the new file was replaced.
            if wasMoved, wasMade { replaced += 1 }
        }

        // Assert
        #expect(replaced == 0)
    }

    @Test("a failure that isn't a taken name is put into words")
    func otherFailuresExplained() throws {
        let sandbox = try Sandbox()

        #expect(throws: CocoaError.self) {
            try FileMover.moveExclusively(from: sandbox.url("gone"), to: sandbox.url("b"))
        }
    }
}

/// ⌘Z and ⇧⌘Z when the disk has changed in between.
@MainActor
@Suite("Undo on disk: blocked, retried, out of reach")
struct BlockedUndoTests {
    private let sandbox: Sandbox
    private let model: AppModel
    private let undo = UndoManager()

    /// One file, a.txt holding "A", and a model that prepends "x-" to it.
    init() throws {
        sandbox = try Sandbox()
        sandbox.file("a.txt", contents: "A")
        model = makeTestModel(provider: SystemFileMetadataProvider(), storeIn: sandbox.url("store"))
        model.add(urls: [sandbox.url("a.txt")])
        model.step.prependText = "x-"
        undo.groupsByEvent = false  // each rename its own undo, as each click is
    }

    private func rename() {
        undo.beginUndoGrouping()
        model.performRename(undoManager: undo)
        undo.endUndoGrouping()
    }

    /// Let the work an undo leaves for after itself run.
    private func settle() async {
        for _ in 0..<5 { await Task.yield() }
    }

    @Test("an undo stopped by a file in the way works once that file is gone")
    func blockedUndoIsKept() async {
        // Arrange
        rename()
        sandbox.file("a.txt", contents: "IN THE WAY")

        // Act / Assert: refused, with nothing overwritten…
        undo.undo()
        await settle()
        #expect(model.renameFailures.count == 1)
        #expect(sandbox.contents(of: "a.txt") == "IN THE WAY")
        #expect(sandbox.contents(of: "x-a.txt") == "A")
        #expect(undo.canUndo, "the undo is still on offer")

        // …and then done.
        try? FileManager.default.removeItem(at: sandbox.url("a.txt"))
        undo.undo()
        #expect(sandbox.contents(of: "a.txt") == "A")
        #expect(!sandbox.exists("x-a.txt"))
    }

    @Test("a blocked undo keeps the redo of the batch after it")
    func otherBatchesKept() async {
        // Arrange: a.txt → x-a.txt → x-x-a.txt, the second undone, the first blocked.
        rename()
        rename()
        undo.undo()
        sandbox.file("a.txt", contents: "IN THE WAY")
        undo.undo()
        await settle()

        undo.redo()

        #expect(sandbox.contents(of: "x-x-a.txt") == "A")
    }

    @Test("a redo stopped by a file in the way works once that file is gone")
    func blockedRedoIsKept() async {
        // Arrange
        rename()
        undo.undo()
        sandbox.file("x-a.txt", contents: "IN THE WAY")

        // Act / Assert
        undo.redo()
        await settle()
        #expect(sandbox.contents(of: "a.txt") == "A")
        #expect(undo.canRedo, "the redo is still on offer")
        #expect(!undo.canUndo, "and there is nothing to undo")

        try? FileManager.default.removeItem(at: sandbox.url("x-a.txt"))
        undo.redo()
        #expect(sandbox.contents(of: "x-a.txt") == "A")
    }

    @Test("an undo whose file has gone isn't offered again, so earlier ones can be reached")
    func hopelessUndoIsDropped() async throws {
        rename()
        try FileManager.default.removeItem(at: sandbox.url("x-a.txt"))

        undo.undo()
        await settle()

        #expect(model.renameFailures.count == 1)
        #expect(!undo.canUndo)
    }
}
