import Foundation

/// Turns a list of files plus a chosen function and options into a plan: the
/// name each file would take, whether it would change, and any issue blocking
/// it. Pure — all file-system knowledge comes through the injected provider —
/// so the whole of it is unit-tested.
public enum RenameEngine {
    /// Build the plan for one function: a chain of one step.
    public static func plan(
        items: [FileItem],
        function: RenameFunction,
        options: RenameOptions,
        provider: FileMetadataProvider
    ) -> [PlannedRename] {
        plan(items: items, steps: [function], options: options, provider: provider)
    }

    /// Build the plan. Rows come back in working order (a sequence sort
    /// reorders them); each row carries the id of its source `FileItem`.
    ///
    /// The steps run in order, each on the name the one before it left: Smart
    /// Name, then Clean Up, then Change Case. A step that doesn't match a row
    /// (a Replace with nothing to find) leaves the name as it is for the next
    /// step, so a row is skipped only when the chain changes nothing.
    /// `allowance` is how long slow patterns may take over the whole list.
    public static func plan(
        items: [FileItem],
        steps: [RenameFunction],
        options: RenameOptions,
        provider: FileMetadataProvider,
        allowance: MatchingAllowance = MatchingAllowance()
    ) -> [PlannedRename] {
        // Metadata is a disk + ImageIO read per file, and the plan reruns on
        // every keystroke: read only what a step uses, and once per file,
        // shared by a Sequence's sort and the names.
        let fields = steps.reduce(into: MetadataFields()) { $0.formUnion($1.metadataFields) }
        var metadataCache: [UUID: FileMetadata] = [:]
        func metadata(for item: FileItem) -> FileMetadata {
            guard !fields.isEmpty else { return FileMetadata() }
            if let cached = metadataCache[item.id] { return cached }
            let read = provider.metadata(for: item.url, reading: fields)
            metadataCache[item.id] = read
            return read
        }

        // Only Sequence reorders; with two, the later sort numbers both.
        let working = steps.reduce(items) { items, step in step.order(items, metadata: metadata) }

        // Pass one: the proposed name for each row that changes, and which of
        // those can't be a name. `sequenceIndex` counts only enabled rows, so
        // Sequence numbering has no gaps when a row is unchecked.
        var drafts = working.map(Draft.init)
        var sequenceIndex = 0
        for row in drafts.indices where drafts[row].item.isEnabled {
            let item = drafts[row].item
            let context = ItemContext(
                index: sequenceIndex, metadata: metadata(for: item), options: options, allowance: allowance)
            sequenceIndex += 1
            do {
                guard let proposal = try chainedName(item, steps: steps, context: context),
                    proposal.path != item.originalName
                else { continue }
                drafts[row].propose(proposal.path, issue: proposal.issue(renaming: item.originalName))
            } catch {
                drafts[row].issue = error
            }
        }

        // Pass two: what stands in each name's way.
        if options.forceUnique {
            makeUnique(&drafts, provider: provider)
        } else {
            flagCollisions(in: &drafts, provider: provider)
        }
        return drafts.map(\.row)
    }

    /// Rows that will actually be renamed, in the order they should run.
    public static func actionableRenames(_ plan: [PlannedRename]) -> [PlannedRename] {
        plan.filter { $0.willRename && $0.issue == nil }
    }

    /// Plan one explicit rename of `item` to `name` (the whole final name,
    /// extension included) — the inline single-file rename path. Reuses the
    /// batch plan's validation and collision rules, through the injected
    /// provider, so there is a single authority for what counts as a collision.
    public static func planOverride(
        name: String, for item: FileItem, provider: FileMetadataProvider
    ) -> PlannedRename {
        var drafts = [Draft(item)]
        if name != item.originalName { drafts[0].propose(name, issue: validate(name)) }
        flagCollisions(in: &drafts, provider: provider)
        return drafts[0].row
    }

    // MARK: - Collision strategies

    /// One row as the plan is worked out: the name it would take, and what is
    /// in the way. The keys are full paths, case-folded, so two files in
    /// different folders don't false-collide and two names that differ only in
    /// case (the same file on a case-insensitive volume) do.
    private struct Draft {
        let item: FileItem
        /// Where the file is now.
        let sourceKey: String
        /// The name the steps made; nil when they leave the file's own.
        private(set) var name: String?
        /// Where that name would put it, and the same as a key. Empty until
        /// there is one.
        private(set) var path = ""
        private(set) var destinationKey = ""
        var issue: RenameIssue?

        init(_ item: FileItem) {
            self.item = item
            sourceKey = item.pathKey
        }

        mutating func propose(_ name: String, issue: RenameIssue?) {
            self.name = name
            self.issue = issue
            path = item.path(renamedTo: name)
            destinationKey = item.pathKey(renamedTo: name)
        }

        /// Will be renamed, as far as is known.
        var isMover: Bool { name != nil && issue == nil }

        /// The new name is the file's own in another case. Not a collision,
        /// though a case-insensitive disk has a file there: this one.
        var isSameFile: Bool { destinationKey == sourceKey }

        /// The folders the name files the file into, outermost first.
        var folderPaths: [String] {
            guard let name, name.utf8.contains(0x2F) else { return [] }
            let folders = name.split(separator: "/").dropLast()
            return folders.indices.map { item.path(renamedTo: folders[...$0].joined(separator: "/")) }
        }

        var row: PlannedRename {
            PlannedRename(
                id: item.id, url: item.url, originalName: item.originalName, isFolder: item.isFolder,
                isEnabled: item.isEnabled,
                proposedName: name ?? item.originalName,
                willRename: isMover && name != item.originalName, issue: issue, destination: path)
        }
    }

    /// Flag the rows that want one name between them, then those whose name is
    /// held by a file that won't be moving away.
    private static func flagCollisions(in drafts: inout [Draft], provider: FileMetadataProvider) {
        let folders = neededFolders(drafts)
        // Sized ahead, here and below: growing hashes every key again, which for
        // paths with an accent in them was a third of the plan.
        var wanting: [String: [Int]] = [:]
        wanting.reserveCapacity(drafts.count)
        for row in drafts.indices where drafts[row].isMover {
            wanting[drafts[row].destinationKey, default: []].append(row)
        }
        for (key, rows) in wanting where rows.count > 1 || folders.contains(key) {
            for row in rows { drafts[row].issue = .duplicateResult }
        }

        // What is left are movers, whose own places come free if they run. A
        // mover whose name is taken by another mover waits on that one; taken
        // by anything else, it is blocked. Blocking it keeps its own place
        // taken, which blocks whoever waits on that, and so down the line: each
        // row once, so 4,000 files renumbered onto a taken name plan in 11 ms,
        // where going over the whole list for each took 2.9 s (release build).
        // (Chains and cycles resolve fine: their occupants are all movers.)
        // Disk existence is read once a row.
        var vacating = Set<String>(minimumCapacity: drafts.count)
        for draft in drafts where draft.isMover { vacating.insert(draft.sourceKey) }
        var folderChecks = FolderChecks(provider: provider)
        var waiting: [String: [Int]] = [:]
        var blocked: [Int] = []
        for row in drafts.indices where drafts[row].isMover && !drafts[row].isSameFile {
            var inTheWay = folderChecks.fileWhereFolderGoes(drafts[row])
            if inTheWay == nil, provider.fileExists(atPath: drafts[row].path) {
                inTheWay = drafts[row].destinationKey
            }
            guard let inTheWay else { continue }
            if vacating.contains(inTheWay) {
                waiting[inTheWay, default: []].append(row)
            } else {
                blocked.append(row)
            }
        }
        while let row = blocked.popLast() {
            drafts[row].issue = .collision
            blocked += waiting.removeValue(forKey: drafts[row].sourceKey) ?? []
        }
    }

    /// Append " 1", " 2"… before the extension of each name that is taken, by
    /// another row or on disk, until it is free. A file the batch itself is
    /// moving counts as in the way too, rather than being numbered around.
    private static func makeUnique(_ drafts: inout [Draft], provider: FileMetadataProvider) {
        var sources = Set<String>(minimumCapacity: drafts.count)
        for draft in drafts where draft.item.isEnabled { sources.insert(draft.sourceKey) }
        var folderChecks = FolderChecks(provider: provider)
        var taken = neededFolders(drafts)
        // The last number given to each name, where the next row wanting it
        // starts: 2,000 files wanting one name plan in 20 ms, where counting
        // from 1 for each took 4.8 s (release build).
        var lastNumber: [String: Int] = [:]
        for row in drafts.indices where drafts[row].isMover {
            func take(_ name: String) -> Bool {
                // A number can take a name that only just fitted past the limit.
                if name != drafts[row].name {
                    drafts[row].propose(name, issue: isTooLong(name) ? .tooLong : nil)
                }
                let draft = drafts[row]
                let isFree =
                    !taken.contains(draft.destinationKey)
                    && (draft.isSameFile
                        || !sources.contains(draft.destinationKey)
                            && !provider.fileExists(atPath: draft.path))
                if isFree { taken.insert(draft.destinationKey) }
                return isFree
            }
            if folderChecks.fileWhereFolderGoes(drafts[row]) != nil {
                drafts[row].issue = .collision  // a number on the file's name wouldn't help
                continue
            }
            guard let name = drafts[row].name, !take(name) else { continue }
            let item = drafts[row].item
            let (base, ext) = item.split(name)
            func numbered(_ number: Int) -> String {
                join(base: "\(base) \(number)", ext: ext)
            }
            let key = drafts[row].destinationKey
            let last = lastNumber[key, default: 0]
            // Its own name may be one of those passed over: "same 2" stays so.
            let own = item.split(item.originalName).base
            if let number = Int(own.dropFirst(base.count + 1)), number >= 1, number <= last,
                numbered(number).caseFolded == item.originalName.caseFolded,
                take(numbered(number))
            {
                continue
            }
            var number = last + 1
            while !take(numbered(number)) { number += 1 }
            lastNumber[key] = number
        }
    }

    /// The folders the rows are filed into, as keys: a name no file can take.
    private static func neededFolders(_ drafts: [Draft]) -> Set<String> {
        Set(drafts.lazy.filter(\.isMover).flatMap(\.folderPaths).map(\.caseFolded))
    }

    /// Whether files stand where folders are needed. Each place is looked at
    /// once a plan: 1,000 documents filed by sender go to a few folders, and a
    /// look at one that exists takes 38 µs.
    private struct FolderChecks {
        let provider: FileMetadataProvider
        /// Whether each place looked at is a file, by path.
        private var known: [String: Bool] = [:]

        init(provider: FileMetadataProvider) {
            self.provider = provider
        }

        /// The key of a file that is where this row needs a folder, if one is.
        mutating func fileWhereFolderGoes(_ draft: Draft) -> String? {
            for path in draft.folderPaths {
                let isFile =
                    known[path] ?? (provider.fileExists(atPath: path) && !provider.isFolder(atPath: path))
                known[path] = isFile
                if isFile { return path.caseFolded }
            }
            return nil
        }
    }

    // MARK: - Helpers

    /// What a chain makes of a file's name: folders to file it into (from a
    /// step that makes them), and the name itself.
    private struct Proposal {
        var folders: [String] = []
        var name: String

        /// The name relative to the file's folder: "Acme Energy/Bill.pdf".
        var path: String { (folders + [name]).joined(separator: "/") }

        /// What is wrong with it as a name for the file called `original`. Each
        /// folder must be a proper name too — not empty (a leading "/" would be
        /// the disk's root), "." or "..", or hidden. A name that starts with a
        /// dot is only for a file that has one already: made by a batch it is
        /// an accident (a title that starts ".NET", "IMG" taken off
        /// "IMG.holiday.jpg"), and the file seems to vanish.
        func issue(renaming original: String) -> RenameIssue? {
            if let issue = validate(name) ?? folders.lazy.compactMap(validate).first { return issue }
            if folders.contains(where: { $0.hasPrefix(".") }) { return .invalidName }
            return name.hasPrefix(".") && !original.hasPrefix(".") ? .hidden : nil
        }
    }

    /// The name `steps` make of `item`'s, or nil to hold the row back: a step
    /// still waiting on what it reads (Smart Name before the file is read)
    /// mustn't let the rest of the chain rename it without that step's part.
    /// The folders a step files into are set apart as it makes them, so the
    /// steps after it work on the name alone, and a "/" any other step makes
    /// stays an invalid name.
    private static func chainedName(
        _ item: FileItem, steps: [RenameFunction], context: ItemContext
    ) throws(RenameIssue) -> Proposal? {
        var proposal = Proposal(name: item.originalName)
        for step in steps {
            if step.isWaiting(for: context.metadata) { return nil }
            // Some functions (the word-splitting Change Case styles, Smart
            // Name) must never touch the extension, even when Hide Extensions
            // is off.
            let hidesExtension = context.options.hideExtension || step.preservesExtension
            let (base, ext) = hidesExtension ? item.split(proposal.name) : (proposal.name, "")
            guard var newBase = try step.proposedBaseName(for: base, context: context) else { continue }
            if step.makesFolders {
                var parts = newBase.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
                newBase = parts.removeLast()
                proposal.folders += parts
            }
            // A base emptied (or left as only spaces) would rejoin as a bare
            // ".ext" — a hidden dotfile that seems to vanish. Propose an empty
            // name instead, which `validate` flags: one rule for every function.
            guard !newBase.isBlank else {
                proposal.name = ""
                return proposal
            }
            proposal.name = join(base: newBase, ext: ext)
        }
        // Filed there already: a second rename put the bill in "Acme Energy"
        // into an "Acme Energy" inside it.
        proposal.folders.removeFirst(item.depth(in: proposal.folders))
        return proposal
    }

    private static func validate(_ name: String) -> RenameIssue? {
        // Empty or only spaces, the current/parent directory, or a path
        // separator: not a renamable file name. A NUL would end it early.
        if name.isBlank || name == "." || name == ".." || name.utf8.contains(0x2F) || name.utf8.contains(0) {
            return .invalidName
        }
        return isTooLong(name) ? .tooLong : nil
    }

    /// The most a name can hold, in UTF-16 units with accents taken apart from
    /// their letters, as the disk counts: on APFS, 255 letters, 127 "é" or 127
    /// emoji (measured, macOS 27.0.1).
    private static let longestName = 255

    /// Whether the name, or any folder in front of it, is over the limit.
    private static func isTooLong(_ name: String) -> Bool {
        // Taken apart, a character is never more than 1.5 units for each byte
        // of UTF-8, so most names are cleared without taking them apart.
        guard name.utf8.count > longestName * 2 / 3 else { return false }
        return name.split(separator: "/").contains {
            $0.decomposedStringWithCanonicalMapping.utf16.count > longestName
        }
    }

    private static func join(base: String, ext: String) -> String {
        ext.isEmpty ? base : "\(base).\(ext)"
    }
}

extension String {
    /// Empty, or only spaces. Asked twice for every row on every keystroke, and
    /// a name that starts with a letter or a digit is answered without trimming.
    fileprivate var isBlank: Bool {
        if let first = utf8.first, (0x21..<0x80).contains(first) { return false }
        return trimmingCharacters(in: .whitespaces).isEmpty
    }
}
