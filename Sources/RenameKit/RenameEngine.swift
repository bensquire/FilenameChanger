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
    public static func plan(
        items: [FileItem],
        steps: [RenameFunction],
        options: RenameOptions,
        provider: FileMetadataProvider
    ) -> [PlannedRename] {
        // Metadata is a disk + ImageIO read per file, and the plan reruns on
        // every keystroke: read only when a step uses it, and once per file,
        // shared by a Sequence's sort and the names.
        let readsMetadata = steps.contains(where: \.readsMetadata)
        var metadataCache: [UUID: FileMetadata] = [:]
        func metadata(for item: FileItem) -> FileMetadata {
            guard readsMetadata else { return FileMetadata() }
            if let cached = metadataCache[item.id] { return cached }
            let read = provider.metadata(for: item.url)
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
            let context = ItemContext(index: sequenceIndex, metadata: metadata(for: item), options: options)
            sequenceIndex += 1
            guard let proposal = chainedName(item.originalName, steps: steps, context: context),
                proposal.path != item.originalName
            else { continue }
            drafts[row].propose(proposal.path, issue: proposal.isValid ? nil : .invalidName)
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
        var draft = Draft(item)
        guard name != item.originalName else { return draft.row }
        draft.propose(name, issue: validate(name))
        if draft.isMover, !draft.isSameFile, provider.fileExists(atPath: draft.path) {
            draft.issue = .collision
        }
        return draft.row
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
            sourceKey = item.path(renamedTo: item.originalName).caseFolded
        }

        mutating func propose(_ name: String, issue: RenameIssue? = nil) {
            self.name = name
            self.issue = issue
            path = item.path(renamedTo: name)
            destinationKey = path.caseFolded
        }

        /// Will be renamed, as far as is known.
        var isMover: Bool { name != nil && issue == nil }

        /// The new name is the file's own in another case. Not a collision,
        /// though a case-insensitive disk has a file there: this one.
        var isSameFile: Bool { destinationKey == sourceKey }

        var row: PlannedRename {
            PlannedRename(
                id: item.id, url: item.url, originalName: item.originalName, isEnabled: item.isEnabled,
                proposedName: name ?? item.originalName,
                willRename: isMover && name != item.originalName, issue: issue)
        }
    }

    /// Flag the rows that want one name between them, then those whose name is
    /// held by a file that won't be moving away.
    private static func flagCollisions(in drafts: inout [Draft], provider: FileMetadataProvider) {
        var wanting: [String: [Int]] = [:]
        for row in drafts.indices where drafts[row].isMover {
            wanting[drafts[row].destinationKey, default: []].append(row)
        }
        for rows in wanting.values where rows.count > 1 {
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
        let vacating = Set(drafts.lazy.filter(\.isMover).map(\.sourceKey))
        var waiting: [String: [Int]] = [:]
        var blocked: [Int] = []
        for row in drafts.indices where drafts[row].isMover && !drafts[row].isSameFile {
            guard provider.fileExists(atPath: drafts[row].path) else { continue }
            let key = drafts[row].destinationKey
            if vacating.contains(key) {
                waiting[key, default: []].append(row)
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
        let sources = Set(drafts.lazy.filter(\.item.isEnabled).map(\.sourceKey))
        var taken: Set<String> = []
        // The last number given to each name, where the next row wanting it
        // starts: 2,000 files wanting one name plan in 20 ms, where counting
        // from 1 for each took 4.8 s (release build).
        var lastNumber: [String: Int] = [:]
        for row in drafts.indices where drafts[row].isMover {
            func take(_ name: String) -> Bool {
                drafts[row].propose(name)
                let draft = drafts[row]
                let isFree =
                    !taken.contains(draft.destinationKey)
                    && (draft.isSameFile
                        || !sources.contains(draft.destinationKey)
                            && !provider.fileExists(atPath: draft.path))
                if isFree { taken.insert(draft.destinationKey) }
                return isFree
            }
            guard let name = drafts[row].name, !take(name) else { continue }
            let (base, ext) = split(name, hideExtension: true)
            func numbered(_ number: Int) -> String {
                join(base: "\(base) \(number)", ext: ext, hideExtension: true)
            }
            let key = drafts[row].destinationKey
            let last = lastNumber[key, default: 0]
            // Its own name may be one of those passed over: "same 2" stays so.
            let own = drafts[row].item.originalName
            if let number = Int(split(own, hideExtension: true).base.dropFirst(base.count + 1)),
                number >= 1, number <= last, numbered(number).caseFolded == own.caseFolded,
                take(numbered(number))
            {
                continue
            }
            var number = last + 1
            while !take(numbered(number)) { number += 1 }
            lastNumber[key] = number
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

        /// The name passes `validate`, and each folder is a proper name too —
        /// not empty (a leading "/" would be the disk's root), "." or "..", or
        /// hidden. Under a folder, a hidden file ("Bills/.pdf") is refused too.
        var isValid: Bool {
            guard validate(name) == nil else { return false }
            return folders.allSatisfy { folder in
                !folder.trimmingCharacters(in: .whitespaces).isEmpty && folder != ".."
                    && !folder.hasPrefix(".")
            } && (folders.isEmpty || !name.hasPrefix("."))
        }
    }

    /// The name `steps` make of `name`, or nil to hold the row back: a step
    /// still waiting on what it reads (Smart Name before the file is read)
    /// mustn't let the rest of the chain rename it without that step's part.
    /// The folders a step files into are set apart as it makes them, so the
    /// steps after it work on the name alone, and a "/" any other step makes
    /// stays an invalid name.
    private static func chainedName(_ name: String, steps: [RenameFunction], context: ItemContext)
        -> Proposal?
    {
        var proposal = Proposal(name: name)
        for step in steps {
            if step.isWaiting(for: context.metadata) { return nil }
            // Some functions (the word-splitting Change Case styles, Smart
            // Name) must never touch the extension, even when Hide Extensions
            // is off.
            let hidesExtension = context.options.hideExtension || step.preservesExtension
            let (base, ext) = split(proposal.name, hideExtension: hidesExtension)
            guard var newBase = step.proposedBaseName(for: base, context: context) else { continue }
            if step.makesFolders {
                var parts = newBase.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
                newBase = parts.removeLast()
                proposal.folders += parts
            }
            // A base emptied (or left as only spaces) would rejoin as a bare
            // ".ext" — a hidden dotfile that seems to vanish. Propose an empty
            // name instead, which `validate` flags: one rule for every function.
            guard !newBase.trimmingCharacters(in: .whitespaces).isEmpty else {
                proposal.name = ""
                return proposal
            }
            proposal.name = join(base: newBase, ext: ext, hideExtension: hidesExtension)
        }
        return proposal
    }

    private static func validate(_ name: String) -> RenameIssue? {
        // Empty or only spaces, the current/parent directory, or a path
        // separator: not a renamable file name.
        let blank = name.trimmingCharacters(in: .whitespaces).isEmpty
        return blank || name == "." || name == ".." || name.contains("/") ? .invalidName : nil
    }

    private static func split(_ name: String, hideExtension: Bool) -> (base: String, ext: String) {
        guard hideExtension else { return (name, "") }
        let ns = name as NSString
        return (ns.deletingPathExtension, ns.pathExtension)
    }

    private static func join(base: String, ext: String, hideExtension: Bool) -> String {
        guard hideExtension, !ext.isEmpty else { return base }
        return "\(base).\(ext)"
    }
}
