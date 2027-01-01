import Foundation
import Testing

@testable import RenameApp
@testable import RenameKit

/// `PersistenceStore` round-trips presets, and — the safety-net — preserves an
/// undecodable file as `.bak` instead of letting the next save overwrite it.
@Suite("Persistence: round-trip and the .bak safety-net")
struct PersistenceTests {
    @Test("presets survive a save and reload")
    func presetsRoundTrip() throws {
        let temp = try Sandbox()
        let store = PersistenceStore(directory: temp.root)
        let preset = Preset(
            name: "Add year", steps: [.prepend(text: "2026-")], options: RenameOptions(hideExtension: true))

        try store.savePresets([preset])

        #expect(PersistenceStore(directory: temp.root).loadPresets() == [preset])
    }

    @Test("an undecodable presets file is backed up, not silently dropped")
    func corruptPresetsBackedUp() throws {
        let temp = try Sandbox()
        let presets = temp.url("presets.json")
        let backup = temp.url("presets.json.bak")
        try Data("{ not valid json".utf8).write(to: presets)

        let loaded = PersistenceStore(directory: temp.root).loadPresets()

        #expect(loaded.isEmpty)  // couldn't decode → empty, not a crash
        #expect(temp.exists("presets.json.bak"))  // preserved
        #expect(try String(contentsOf: backup, encoding: .utf8) == "{ not valid json")
        // The original path is cleared, so the next save writes fresh.
        #expect(!temp.exists("presets.json"))
    }

    @Test("a missing file loads as empty with no backup")
    func missingFileNoBackup() throws {
        let temp = try Sandbox()
        let store = PersistenceStore(directory: temp.root)

        #expect(store.loadPresets().isEmpty)
        #expect(store.loadHistory().isEmpty)
        #expect(
            !temp.exists("presets.json.bak"))
    }

    @Test("one preset that can't be read is kept in the .bak file, and the rest still load")
    func unreadablePresetLeavesTheRest() throws {
        // Arrange: three presets, the middle one's function renamed to one this
        // version doesn't have.
        let temp = try Sandbox()
        let presets = ["first", "from-the-future", "last"].map {
            Preset(name: $0, steps: [.prepend(text: $0)], options: RenameOptions())
        }
        try PersistenceStore(directory: temp.root).savePresets(presets)
        let saved = try #require(temp.contents(of: "presets.json"))
        let parts = saved.components(separatedBy: #""prepend""#)
        try #require(parts.count == 4)
        let edited =
            parts[0] + #""prepend""# + parts[1] + #""translate""# + parts[2] + #""prepend""# + parts[3]
        temp.file("presets.json", contents: edited)

        // Act
        let loaded = PersistenceStore(directory: temp.root).loadPresets()

        // Assert
        #expect(loaded == [presets[0], presets[2]])
        #expect(temp.contents(of: "presets.json.bak") == edited)
        #expect(temp.contents(of: "presets.json") == edited, "nothing is written until a save")
    }

    @Test("a presets file that can't be opened is set aside, not written over")
    func unopenablePresetsSetAside() throws {
        let temp = try Sandbox()
        let file = temp.file("presets.json", contents: "[]")
        try FileManager.default.setAttributes(
            [.posixPermissions: 0], ofItemAtPath: file.path(percentEncoded: false))

        let loaded = PersistenceStore(directory: temp.root).loadPresets()

        #expect(loaded.isEmpty)
        #expect(temp.exists("presets.json.bak"))
        #expect(!temp.exists("presets.json"))
    }

    @MainActor
    @Test("a preset that couldn't be saved says so")
    func failedSaveIsReported() throws {
        // Arrange: the folder the presets go in turns out to be a file.
        let sandbox = try Sandbox(["store"])
        let model = makeTestModel(storeIn: sandbox.url("store"))

        // Act
        model.saveCurrentAsPreset(named: "Add year")

        // Assert
        let reason = try #require(model.saveFailure)
        #expect(reason.contains("presets.json"))
    }
}
