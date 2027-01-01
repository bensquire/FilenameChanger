import Foundation

@testable import RenameKit

/// A metadata provider the tests control: dates and "already on disk" names
/// are set per URL, so Sequence/Date and collision tests stay off the clock
/// and the real file system.
struct FakeMetadataProvider: FileMetadataProvider {
    var metadataByName: [String: FileMetadata] = [:]
    /// File names that should report as already existing on disk, and those of
    /// them that are folders.
    var existingNames: Set<String> = []
    var folderNames: Set<String> = []

    func metadata(for url: URL, reading fields: MetadataFields) -> FileMetadata {
        metadataByName[url.lastPathComponent] ?? FileMetadata()
    }

    func fileExists(atPath path: String) -> Bool {
        let name = URL(filePath: path).lastPathComponent
        return existingNames.contains(name) || folderNames.contains(name)
    }

    func isFolder(atPath path: String) -> Bool {
        folderNames.contains(URL(filePath: path).lastPathComponent)
    }
}

/// Counts reads of the disk, on which nothing exists. The plan calls it
/// synchronously on the test's own thread, so the unsynchronised counters are
/// safe here.
final class CountingProvider: FileMetadataProvider, @unchecked Sendable {
    /// Metadata reads, by file name.
    private(set) var reads: [String: Int] = [:]
    private(set) var existsCalls = 0

    func metadata(for url: URL, reading fields: MetadataFields) -> FileMetadata {
        reads[url.lastPathComponent, default: 0] += 1
        return FileMetadata(creationDate: Date(timeIntervalSince1970: 0))
    }

    func fileExists(atPath path: String) -> Bool {
        existsCalls += 1
        return false
    }

    func isFolder(atPath path: String) -> Bool { false }
}

/// Build file items under a throwaway directory from a list of names.
func items(_ names: [String], in directory: URL = URL(fileURLWithPath: "/tmp/fnc-test"))
    -> [FileItem]
{
    names.map { FileItem(url: directory.appending(component: $0)) }
}

/// The proposed name for the single file `name` under `function`, or nil if the
/// row is skipped/unchanged. A convenience for the one-file function tests.
func proposedName(
    _ name: String,
    _ function: RenameFunction,
    options: RenameOptions = RenameOptions(),
    provider: FakeMetadataProvider = FakeMetadataProvider()
) -> String? {
    proposedName(name, steps: [function], options: options, provider: provider)
}

/// The proposed name for the single file `name` under a chain of `steps`.
func proposedName(
    _ name: String,
    steps: [RenameFunction],
    options: RenameOptions = RenameOptions(),
    provider: FakeMetadataProvider = FakeMetadataProvider()
) -> String? {
    let plan = RenameEngine.plan(items: items([name]), steps: steps, options: options, provider: provider)
    guard let row = plan.first, row.willRename, row.issue == nil else { return nil }
    return row.proposedName
}

/// What is in the way of the single file `name` under `function`, if anything.
func plannedIssue(
    _ name: String,
    _ function: RenameFunction,
    options: RenameOptions = RenameOptions(),
    provider: FakeMetadataProvider = FakeMetadataProvider()
) -> RenameIssue? {
    RenameEngine.plan(items: items([name]), function: function, options: options, provider: provider)
        .first?.issue
}

/// A provider where the file `name` has been read by Smart Name as `summary`.
func documentProvider(_ name: String, _ summary: DocumentSummary) -> FakeMetadataProvider {
    FakeMetadataProvider(metadataByName: [name: FileMetadata(document: summary)])
}
