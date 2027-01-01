import Foundation
import Testing

@testable import RenameApp
@testable import RenameKit

@MainActor
@Suite("AppModel: reordering")
struct ModelTests {
    private func makeModel(_ names: [String]) -> AppModel {
        let model = makeTestModel()
        model.add(urls: names.map { URL(fileURLWithPath: "/tmp/\($0)") })
        return model
    }

    @Test("the app protects extensions by default (Hide Extensions on)")
    func defaultProtectsExtensions() {
        #expect(makeModel(["a"]).options.hideExtension)
    }

    @Test("the same file is queued once, however it arrives")
    func addQueuesEachFileOnce() {
        // Arrange: one file named four ways — twice in one batch, through the
        // /tmp → /private/tmp symlink, and with a redundant "x/..".
        let model = makeModel([])
        let name = "dup-\(UUID().uuidString).txt"
        let file = URL(fileURLWithPath: "/tmp/\(name)")

        // Act
        model.add(urls: [
            file, file,
            URL(fileURLWithPath: "/private/tmp/\(name)"),
            URL(fileURLWithPath: "/tmp/x/../\(name)"),
        ])
        model.add(urls: [file])  // and again in a later add

        // Assert
        #expect(model.items.count == 1)
    }

    @Test("dragging a row to an offset reorders the files")
    func moveRowsReorders() {
        // Arrange
        let model = makeModel(["a", "b", "c"])
        let cID = model.items[2].id.uuidString
        // Act: move "c" to the front.
        model.moveRows(ids: [cID], toOffset: 0)
        // Assert
        #expect(model.items.map(\.originalName) == ["c", "a", "b"])
    }
}

@MainActor
@Suite("AppModel: when the plan is worked out again")
struct PlanKeepingTests {
    /// A model of two files that prepends "x-", and the disk it asks.
    private func makeModel() -> (AppModel, CountingProvider) {
        let disk = CountingProvider()
        let model = makeTestModel(provider: disk)
        model.add(urls: ["a.txt", "b.txt"].map { URL(filePath: "/tmp/fnc-test/\($0)") })
        model.step.prependText = "x-"
        return (model, disk)
    }

    @Test("selecting a row or opening a sheet doesn't work the plan out again")
    func keptBetweenRenders() {
        let (model, disk) = makeModel()
        let plan = model.plan

        model.selection = [model.items[0].id]
        model.isShowingHistory = true

        #expect(model.plan == plan)
        #expect(disk.existsCalls == 2, "once a file, for the first plan alone")
    }

    @Test(
        "a change to the files, the step or the options does, and so does coming back to the app",
        arguments: [
            { $0.setEnabled(false, for: $0.items[0].id) }, { $0.step.prependText = "y-" },
            { $0.options.forceUnique = true }, { $0.planAfresh() },
        ] as [@MainActor @Sendable (AppModel) -> Void])
    func replanned(change: @MainActor @Sendable (AppModel) -> Void) {
        let (model, disk) = makeModel()
        _ = model.plan

        change(model)

        _ = model.plan
        #expect(disk.existsCalls > 2)
    }

    @Test("Rename looks at the disk afresh, so a file that has just arrived is stepped round")
    func renamePlansAfresh() throws {
        // Arrange: planned while both names were free, then one is taken.
        let sandbox = try Sandbox(["a.txt", "b.txt"])
        let model = makeTestModel(provider: SystemFileMetadataProvider(), storeIn: sandbox.url("store"))
        model.add(urls: sandbox.urls(["a.txt", "b.txt"]))
        model.step.prependText = "x-"
        #expect(model.plan.allSatisfy { $0.willRename })
        sandbox.file("x-a.txt", contents: "JUST ARRIVED")

        // Act
        model.performRename(undoManager: nil)

        // Assert
        #expect(model.renameFailures.isEmpty)
        #expect(sandbox.contents(of: "x-a.txt") == "JUST ARRIVED")
        #expect(sandbox.exists("x-b.txt"))
        #expect(model.plan.first?.issue == .collision)
    }
}
