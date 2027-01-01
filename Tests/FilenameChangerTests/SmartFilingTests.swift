import Foundation
import Testing

@testable import RenameApp
@testable import RenameIntelligence
@testable import RenameKit

@Suite("Smart Name: {type}, and filing into folders")
struct SmartFilingTests {
    private let bill = DocumentSummary(
        title: "Electricity Bill", from: "Acme Energy", type: "Bill", date: localNoon(2026, 3, 3))

    private func smartName(_ template: String) -> RenameFunction {
        .smartName(SmartNameConfig(template: template))
    }

    @Test("{type} names what kind of document it is")
    func typeToken() {
        let result = proposedName(
            "scan.pdf", smartName("{type} - {title}"), provider: documentProvider("scan.pdf", bill))
        #expect(result == "Bill - Electricity Bill.pdf")
    }

    @Test("a document of no listed type drops {type} and its separator")
    func missingTypeDrops() {
        var letter = bill
        letter.type = nil
        let result = proposedName(
            "scan.pdf", smartName("{type} - {title}"), provider: documentProvider("scan.pdf", letter))
        #expect(result == "Electricity Bill.pdf")
    }

    @Test("a / in the template files the document into a folder")
    func slashMakesFolder() {
        let result = proposedName(
            "scan.pdf", smartName("{from}/{date} - {title}"), provider: documentProvider("scan.pdf", bill))
        #expect(result == "Acme Energy/20260303 - Electricity Bill.pdf")
    }

    @Test("with no sender, {from}/ files nowhere rather than into a nameless folder")
    func emptyFolderTokenStaysPut() {
        var unsigned = bill
        unsigned.from = nil
        let result = proposedName(
            "scan.pdf", smartName("{from}/{title}"), provider: documentProvider("scan.pdf", unsigned))
        #expect(result == "Electricity Bill.pdf")
    }

    @Test("a / from the document itself never makes a folder")
    func slashInValueIsNotAFolder() {
        var report = bill
        report.title = "Q1/Q2 Report"
        let result = proposedName(
            "scan.pdf", smartName("{title}"), provider: documentProvider("scan.pdf", report))
        #expect(result == "Q1-Q2 Report.pdf")
    }

    @Test(
        "a folder path that can't be made is flagged invalid",
        arguments: ["/{title}", "{title}//{date}", "../{title}", ".hidden/{title}"])
    func badFolderInvalid(template: String) {
        let plan = RenameEngine.plan(
            items: items(["scan.pdf"]), function: smartName(template),
            options: RenameOptions(hideExtension: true),
            provider: documentProvider("scan.pdf", bill))
        #expect(plan.first?.issue == .invalidName)
    }

    @Test(
        "a document is filed only into the folders it isn't in already",
        arguments: [
            ("Acme Energy", "{from}/{title}", "Electricity Bill.pdf"),
            ("ACME ENERGY", "{from}/{title}", "Electricity Bill.pdf"),
            ("Acme Energy/Bill", "{from}/{type}/{title}", "Electricity Bill.pdf"),
            ("Acme Energy", "{from}/{type}/{title}", "Bill/Electricity Bill.pdf"),
            ("Acme Energy/2026", "{from}/{title}", "Acme Energy/Electricity Bill.pdf"),
            ("New Acme Energy", "{from}/{title}", "Acme Energy/Electricity Bill.pdf"),
        ])
    func alreadyFiled(folder: String, template: String, expected: String) {
        let plan = RenameEngine.plan(
            items: items(["scan.pdf"], in: URL(filePath: "/tmp/fnc-test/\(folder)")),
            function: smartName(template), options: RenameOptions(hideExtension: true),
            provider: documentProvider("scan.pdf", bill))
        #expect(plan.first?.proposedName == expected)
    }

    @Test("a document can't be filed into something that is a file, and can into a folder")
    func filedOntoAFile() {
        // Arrange: "Acme Energy" is taken, by a file and then by a folder.
        let filed = smartName("{from}/{title}")
        var provider = documentProvider("scan.pdf", bill)
        // Act / Assert
        provider.existingNames = ["Acme Energy"]
        #expect(plannedIssue("scan.pdf", filed, provider: provider) == .collision)
        provider.existingNames = []
        provider.folderNames = ["Acme Energy"]
        #expect(plannedIssue("scan.pdf", filed, provider: provider) == nil)
    }

    @Test(
        "a file can't take the name of a folder another is filed into",
        arguments: [
            (false, "Acme Energy", RenameIssue?.some(.duplicateResult)), (true, "Acme Energy 1", nil),
        ])
    func folderNameIsSpokenFor(forceUnique: Bool, name: String, issue: RenameIssue?) {
        // Arrange: the second file's title is the first one's sender.
        let provider = FakeMetadataProvider(metadataByName: [
            "scan.pdf": FileMetadata(document: bill),
            "logo": FileMetadata(document: DocumentSummary(title: "Acme Energy")),
        ])
        // Act
        let plan = RenameEngine.plan(
            items: items(["scan.pdf", "logo"]), function: smartName("{from}/{title}"),
            options: RenameOptions(hideExtension: true, forceUnique: forceUnique), provider: provider)
        // Assert
        #expect(plan[0].issue == nil)
        #expect(plan[1].issue == issue)
        #expect(plan[1].proposedName == name)
    }

    @Test("a / from any other function is still an invalid name")
    func otherFunctionsMakeNoFolders() {
        let plan = RenameEngine.plan(
            items: items(["a-b.txt"]), function: .replaceAll(find: "-", with: "/"),
            options: RenameOptions(hideExtension: true), provider: FakeMetadataProvider())
        #expect(plan.first?.issue == .invalidName)
    }
}

@MainActor
@Suite("Smart Name on disk: filing into folders, and corrections")
struct SmartFilingOnDiskTests {
    /// A model with `names` added and read, each filed by who it is from.
    private func makeModel(
        in sandbox: Sandbox, _ summaries: [String: DocumentSummary], adding names: [String],
        template: String = "{from}/{title}", moveItem: ((URL, URL) throws -> Void)? = nil
    ) async -> AppModel {
        let model = makeDiskModel(
            in: sandbox, summarizer: FakeSummarizer(summaries: summaries), moveItem: moveItem)
        model.step.kind = .smartName
        model.step.smartTemplate = template
        model.add(urls: sandbox.urls(names))
        await model.analysis.waitUntilIdle()
        return model
    }

    @Test("filing makes the folder, ⌘Z takes it away again, and redo makes it again")
    func filingAndUndo() async throws {
        let sandbox = try Sandbox()
        sandbox.file("scan.pdf", contents: "the bill")
        let model = await makeModel(
            in: sandbox, ["scan.pdf": DocumentSummary(title: "Electricity Bill", from: "Acme Energy")],
            adding: ["scan.pdf"])
        let undo = UndoManager()

        model.performRename(undoManager: undo)
        #expect(sandbox.contents(of: "Acme Energy/Electricity Bill.pdf") == "the bill")
        #expect(!sandbox.exists("scan.pdf"))

        undo.undo()
        #expect(sandbox.contents(of: "scan.pdf") == "the bill")
        #expect(!sandbox.exists("Acme Energy"))

        undo.redo()
        #expect(sandbox.contents(of: "Acme Energy/Electricity Bill.pdf") == "the bill")
    }

    @Test("a document that has been filed stays where it is when Rename is pressed again")
    func filedOnce() async throws {
        let sandbox = try Sandbox()
        sandbox.file("scan.pdf", contents: "the bill")
        let model = await makeModel(
            in: sandbox, ["scan.pdf": DocumentSummary(title: "Electricity Bill", from: "Acme Energy")],
            adding: ["scan.pdf"])

        model.performRename(undoManager: nil)
        model.performRename(undoManager: nil)

        #expect(sandbox.contents(of: "Acme Energy/Electricity Bill.pdf") == "the bill")
        #expect(!sandbox.exists("Acme Energy/Acme Energy"))
        #expect(model.history.count == 1, "the second press has nothing to rename")
    }

    @Test("a folder that already exists is used, and kept on undo")
    func existingFolderKept() async throws {
        let sandbox = try Sandbox(["Acme Energy/old.pdf", "scan.pdf"])
        let model = await makeModel(
            in: sandbox, ["scan.pdf": DocumentSummary(title: "Electricity Bill", from: "Acme Energy")],
            adding: ["scan.pdf"])
        let undo = UndoManager()

        model.performRename(undoManager: undo)
        undo.undo()

        #expect(sandbox.exists("scan.pdf"))
        #expect(sandbox.exists("Acme Energy/old.pdf"))
    }

    @Test("a batch that fails takes away the folders it made")
    func failedBatchRemovesFolders() async throws {
        let sandbox = try Sandbox(["a.pdf", "b.pdf"])
        var moves = 0
        let summaries = [
            "a.pdf": DocumentSummary(title: "One", from: "Acme"),
            "b.pdf": DocumentSummary(title: "Two", from: "Bolt"),
        ]
        let model = await makeModel(in: sandbox, summaries, adding: ["a.pdf", "b.pdf"]) { from, to in
            moves += 1
            if moves == 2 { throw CocoaError(.fileWriteNoPermission) }
            try FileManager.default.moveItem(at: from, to: to)
        }

        model.performRename(undoManager: nil)

        #expect(sandbox.exists("a.pdf") && sandbox.exists("b.pdf"))
        #expect(!sandbox.exists("Acme") && !sandbox.exists("Bolt"))
    }

    /// A file called "Acme" that Smart Name renames to "Old Acme", and a scan
    /// that it files into a new folder called "Acme".
    private let nameBecomesFolder = [
        "Acme": DocumentSummary(title: "Old Acme"),
        "scan.pdf": DocumentSummary(title: "Bill", from: "Acme"),
    ]

    @Test("a folder made where a file used to be is taken away again before the file comes home")
    func folderTakesVacatedName() async throws {
        // Arrange
        let sandbox = try Sandbox()
        sandbox.file("Acme", contents: "the file")
        sandbox.file("scan.pdf", contents: "the bill")
        let model = await makeModel(in: sandbox, nameBecomesFolder, adding: ["scan.pdf", "Acme"])
        let undo = UndoManager()

        // Act / Assert
        model.performRename(undoManager: undo)
        #expect(sandbox.contents(of: "Old Acme") == "the file")
        #expect(sandbox.contents(of: "Acme/Bill.pdf") == "the bill")

        undo.undo()
        #expect(model.renameFailures.isEmpty)
        #expect(sandbox.contents(of: "Acme") == "the file")
        #expect(sandbox.contents(of: "scan.pdf") == "the bill")
    }

    @Test("a file is filed into a folder of its own name, and comes back from it")
    func filedIntoOwnName() async throws {
        let sandbox = try Sandbox()
        sandbox.file("Acme", contents: "the bill")
        let model = await makeModel(
            in: sandbox, ["Acme": DocumentSummary(title: "Bill", from: "Acme")], adding: ["Acme"])
        let undo = UndoManager()

        model.performRename(undoManager: undo)
        #expect(sandbox.contents(of: "Acme/Bill") == "the bill")

        undo.undo()
        #expect(sandbox.contents(of: "Acme") == "the bill")
    }

    @Test("a failed batch takes its folder away before putting back the file whose name it took")
    func rollbackAcrossFolder() async throws {
        // Arrange: the last of the three moves fails.
        let sandbox = try Sandbox(["scan.pdf", "z.pdf"])
        sandbox.file("Acme", contents: "the file")
        var moves = 0
        let summaries = nameBecomesFolder.merging(["z.pdf": DocumentSummary(title: "Zed")]) { $1 }
        let model = await makeModel(in: sandbox, summaries, adding: ["Acme", "scan.pdf", "z.pdf"]) {
            from, to in
            moves += 1
            if moves == 3 { throw CocoaError(.fileWriteUnknown) }
            try FileManager.default.moveItem(at: from, to: to)
        }

        // Act
        model.performRename(undoManager: nil)

        // Assert: one failure, and nothing left somewhere else.
        #expect(model.renameFailures.count == 1)
        #expect(sandbox.contents(of: "Acme") == "the file")
        #expect(sandbox.exists("scan.pdf"))
        #expect(!sandbox.exists("Old Acme"))
    }

    @Test("a folder a rename made stays on undo when something has been put in it")
    func folderInUseIsKept() async throws {
        let sandbox = try Sandbox(["scan.pdf"])
        let model = await makeModel(in: sandbox, nameBecomesFolder, adding: ["scan.pdf"])
        let undo = UndoManager()
        model.performRename(undoManager: undo)
        sandbox.file("Acme/mine.txt", contents: "MINE")

        undo.undo()

        #expect(sandbox.exists("scan.pdf"))
        #expect(sandbox.contents(of: "Acme/mine.txt") == "MINE")
    }

    @Test("a corrected row is named from the correction, and a failed one can be named by hand")
    func correctionNamesTheRow() async throws {
        let sandbox = try Sandbox(["scan.pdf", "archive.zip"])
        let model = await makeModel(
            in: sandbox, ["scan.pdf": DocumentSummary(title: "Electricty Bil")],
            adding: ["scan.pdf", "archive.zip"], template: "{title}")

        model.analysis.correct(model.items[0].id, to: DocumentSummary(title: "Electricity Bill"))
        model.analysis.correct(model.items[1].id, to: DocumentSummary(title: "Photos 2025"))

        #expect(model.plan.map(\.proposedName) == ["Electricity Bill.pdf", "Photos 2025.zip"])
        #expect(model.analysis.status.isEmpty)
    }

    @Test("a row corrected before it is read is not then read over")
    func correctionBeatsTheRead() async throws {
        let sandbox = try Sandbox(["a.pdf", "b.pdf"])
        let summarizer = FakeSummarizer(titles: ["a.pdf": "Read First", "b.pdf": "Read Second"])
        let model = makeTestModel(summarizer: summarizer, storeIn: sandbox.url("store"))
        model.step.smartTemplate = "{title}"
        model.add(urls: sandbox.urls(["a.pdf", "b.pdf"]))
        model.step.kind = .smartName

        model.analysis.correct(model.items[1].id, to: DocumentSummary(title: "Typed Second"))
        await model.analysis.waitUntilIdle()

        #expect(model.plan.map(\.proposedName) == ["Read First.pdf", "Typed Second.pdf"])
        #expect(await summarizer.calls == ["a.pdf"])
    }
}

@Suite("Smart Name: the model's list of document types")
struct DocumentTypeTests {
    @Test("every type but 'other' has a word for {type}")
    func names() {
        #expect(DocumentType.bill.name == "Bill")
        #expect(DocumentType.other.name == nil)
        #expect(DocumentType.names.count == DocumentType.allCases.count - 1)
    }
}
