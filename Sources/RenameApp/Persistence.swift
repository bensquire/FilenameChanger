import Foundation
import RenameKit

/// A saved rename: a name, its steps, and the options in force.
public struct Preset: Identifiable, Codable, Sendable, Equatable {
    public var id: String { name }
    public var name: String
    /// The chain, in order. Never empty: a preset saved before chains is read
    /// as one step.
    public var steps: [RenameFunction]
    public var options: RenameOptions

    public init(name: String, steps: [RenameFunction], options: RenameOptions) {
        self.name = name
        self.steps = steps
        self.options = options
    }

    private enum CodingKeys: String, CodingKey {
        case name, steps, options
        // The one function a preset held before chains.
        case function
    }

    /// Reads both shapes, so presets saved before chains still load (an
    /// unreadable file would be set aside as `.bak`, losing them all).
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        options = try container.decode(RenameOptions.self, forKey: .options)
        if let steps = try container.decodeIfPresent([RenameFunction].self, forKey: .steps), !steps.isEmpty {
            self.steps = steps
        } else {
            steps = [try container.decode(RenameFunction.self, forKey: .function)]
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(steps, forKey: .steps)
        try container.encode(options, forKey: .options)
    }
}

extension FunctionKind: Codable {}

/// One past rename action: when it ran and the original → new names.
public struct HistoryEntry: Identifiable, Codable, Sendable, Equatable {
    /// Not `Identifiable`: names aren't unique within an entry (files in
    /// different folders can share a name), so views identify rows by index.
    public struct Row: Codable, Sendable, Equatable {
        public var original: String
        public var renamed: String

        public init(original: String, renamed: String) {
            self.original = original
            self.renamed = renamed
        }
    }

    public var id = UUID()
    public var date: Date
    public var rows: [Row]

    public init(id: UUID = UUID(), date: Date, rows: [Row]) {
        self.id = id
        self.date = date
        self.rows = rows
    }
}

/// Reads and writes presets and history as JSON under Application Support.
/// Dependency-free and injectable: tests point it at a temp directory. What
/// can't be read is kept as a `.bak` file beside it, since the next save writes
/// over the original.
public struct PersistenceStore: Sendable {
    private let directory: URL

    public init(directory: URL? = nil) {
        self.directory =
            directory
            ?? URL.applicationSupportDirectory.appending(
                component: "FilenameChanger", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(
            at: self.directory, withIntermediateDirectories: true)
    }

    private var presetsURL: URL { directory.appending(component: "presets.json") }
    private var historyURL: URL { directory.appending(component: "history.json") }

    public func loadPresets() -> [Preset] { load(from: presetsURL) }
    public func savePresets(_ presets: [Preset]) throws { try save(presets, to: presetsURL) }
    public func loadHistory() -> [HistoryEntry] { load(from: historyURL) }
    public func saveHistory(_ history: [HistoryEntry]) throws { try save(history, to: historyURL) }

    private func load<Entry: Decodable>(from url: URL) -> [Entry] {
        let entries: [Readable<Entry>]
        do {
            entries = try JSONDecoder().decode([Readable<Entry>].self, from: Data(contentsOf: url))
        } catch CocoaError.fileReadNoSuchFile {
            return []
        } catch {
            // Corrupt, or not ours to read: nothing of it can be used.
            replaceBackup(of: url, by: FileManager.default.moveItem)
            return []
        }
        let readable = entries.compactMap(\.value)
        if readable.count < entries.count {
            replaceBackup(of: url, by: FileManager.default.copyItem)
        }
        return readable
    }

    private func replaceBackup(of url: URL, by transfer: (URL, URL) throws -> Void) {
        let backup = url.appendingPathExtension("bak")
        try? FileManager.default.removeItem(at: backup)
        try? transfer(url, backup)
    }

    private func save<T: Encodable>(_ value: T, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(value).write(to: url, options: .atomic)
    }
}

/// One entry of a saved list, nil when it can't be read: a function this
/// version doesn't have, say. The entries beside it are still good.
private struct Readable<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: any Decoder) throws {
        value = try? Value(from: decoder)
    }
}
