import Foundation
import Observation
import RenameIntelligence
import RenameKit

/// The whole of the app's state: the files in the table, the chosen function
/// and its parameters, the options, and the saved presets and history. Views
/// read and bind to it; all file-system work funnels through `performRename`.
@MainActor
@Observable
public final class AppModel {
    // The files queued for renaming, in table order.
    public var items: [FileItem] = []
    public var selection: Set<FileItem.ID> = []
    /// What went wrong in the last rename: the name that couldn't be written
    /// and why, and any file a rollback couldn't put back. Non-empty drives the
    /// "couldn't rename" alert.
    public var renameFailures: [String] = []
    // The window's sheets, opened from its buttons and the File menu alike.
    public var isSavingPreset = false
    public var isShowingHistory = false

    /// The rename as a chain of steps, run in order; one step is a plain
    /// rename. Never empty.
    public var steps = [FunctionSettings()] {
        didSet {
            selectedStepIndex = min(selectedStepIndex, steps.count - 1)
            // Only when a step that reads documents arrives: not on every
            // keystroke in a step's fields. New files are read as they're added.
            if !oldValue.contains(where: { $0.function.readsDocument }) { analyzeIfNeeded() }
        }
    }
    /// The step the panel is editing; always one of `steps`.
    public var selectedStepIndex = 0
    // Hide Extensions defaults on so every function operates on the name and
    // leaves the extension intact; turn it off to deliberately edit extensions
    // (e.g. Replace/Regex, or replacing the whole name including its extension).
    public var options = RenameOptions(hideExtension: true)
    /// What Smart Name read in each file.
    public let analysis: DocumentAnalysis

    // Presets and history, persisted as JSON.
    public var presets: [Preset] = []
    public var history: [HistoryEntry] = []

    /// Why presets or history couldn't be written, for the alert; nil when all
    /// is well.
    public var saveFailure: String?

    private let provider: FileMetadataProvider
    /// Smart Name's reader, for renames from Shortcuts; the window reads
    /// through `analysis`.
    private let summarizer: DocumentSummarizer
    private let store: PersistenceStore
    /// The one thing that changes the user's files.
    private let mover: FileMover

    public init(
        provider: FileMetadataProvider = SystemFileMetadataProvider(),
        store: PersistenceStore = PersistenceStore(),
        summarizer: DocumentSummarizer = AppleIntelligenceSummarizer(),
        moveItem: ((URL, URL) throws -> Void)? = nil
    ) {
        self.provider = provider
        self.summarizer = summarizer
        self.store = store
        self.analysis = DocumentAnalysis(summarizer: summarizer)
        self.mover = FileMover(moveItem: moveItem ?? FileMover.moveExclusively)
        self.presets = store.loadPresets()
        self.history = store.loadHistory()
    }

    /// The step the panel is editing. Its kind is the function picker.
    public var step: FunctionSettings {
        get { steps[selectedStepIndex] }
        set { steps[selectedStepIndex] = newValue }
    }

    /// The chain's `RenameFunction`s, in order.
    public var functions: [RenameFunction] { steps.map(\.function) }

    /// Whether a step names files from their contents (Smart Name), so the
    /// files must be read.
    public var readsDocuments: Bool { steps.contains { $0.function.readsDocument } }

    /// Whether dragging rows changes anything: not while a step sorts the
    /// files itself, which would scramble the order behind the sorted view.
    public var allowsManualOrder: Bool { !steps.contains { $0.function.reordersItems } }

    /// The live plan for the current files, steps and options. Kept until one
    /// of them changes: the window asks for it on every render, and selecting a
    /// row or opening a sheet planned all over again (120 ms for 10,000 files,
    /// release build). The disk can change with nothing here to say so, so it
    /// is looked at afresh when the app comes forward and before a rename.
    public var plan: [PlannedRename] {
        let inputs = PlanInputs(
            items: items, functions: functions, options: options,
            summaries: readsDocuments ? analysis.summaries : [:], looksAtDisk: looksAtDisk)
        if let latestPlan, latestPlan.inputs == inputs { return latestPlan.plan }
        let plan = RenameEngine.plan(
            items: items, steps: inputs.functions, options: options,
            provider: planProvider(for: inputs.functions, documents: windowDocuments))
        latestPlan = (inputs, plan)
        return plan
    }

    /// Everything the plan depends on. Comparing two is quick: lists that
    /// haven't been touched share their storage, which is looked at first.
    private struct PlanInputs: Equatable {
        let items: [FileItem]
        let functions: [RenameFunction]
        let options: RenameOptions
        let summaries: [FileItem.ID: DocumentSummary]
        let looksAtDisk: Int
    }

    @ObservationIgnored private var latestPlan: (inputs: PlanInputs, plan: [PlannedRename])?
    /// How many times the plan has had to forget what it saw on disk.
    private var looksAtDisk = 0

    /// Have the plan look at the disk again, for files that have come, gone or
    /// changed since.
    public func planAfresh() {
        looksAtDisk += 1
    }

    /// What Smart Name found for the window's files, keyed by where each is now.
    private var windowDocuments: [URL: DocumentSummary] {
        let summaries = analysis.summaries
        return Dictionary(
            items.compactMap { item in summaries[item.id].map { (item.url, $0) } },
            uniquingKeysWith: { first, _ in first })
    }

    /// The provider a plan reads, with what Smart Name found for each file
    /// in place of the disk read: a summary already carries its fallback date,
    /// so typing a template never goes to the disk — unless another step (a
    /// Date stamp, a date-sorted Sequence) reads the file's own dates too.
    private func planProvider(
        for functions: [RenameFunction], documents: @autoclosure () -> [URL: DocumentSummary]
    ) -> FileMetadataProvider {
        guard functions.contains(where: \.readsDocument) else { return provider }
        return SummarizedMetadataProvider(
            base: provider, documents: documents())
    }

    /// Read every file Smart Name hasn't yet — only while a step is Smart
    /// Name, so the model never runs for a rename that doesn't use it.
    /// Called as files arrive and Smart Name joins the steps, and when the app
    /// comes forward, which is when Apple Intelligence may have become ready.
    public func analyzeIfNeeded() {
        guard readsDocuments else { return }
        analysis.analyze(items)
    }

    /// Smart Name's progress for a row; nil when no step is Smart Name.
    public func readingStatus(for id: FileItem.ID) -> DocumentAnalysis.Status? {
        readsDocuments ? analysis.status[id] : nil
    }

    /// What Smart Name's details sheet starts from for a row: what was read,
    /// and the date a read falls back to, the file's own.
    public func documentDetails(for item: FileItem) -> (summary: DocumentSummary?, fileDate: Date?) {
        (analysis.summaries[item.id], provider.metadata(for: item.url, reading: .fileDates).creationDate)
    }

    // MARK: - Steps

    /// The most steps a chain takes. A rename that needs more is better
    /// split into two, and five numbered steps still fit the narrowest window.
    public static let maxSteps = 5

    public var canAddStep: Bool { steps.count < Self.maxSteps }

    /// Add a step after the selected one, and edit it.
    public func addStep() {
        guard canAddStep else { return }
        steps.insert(FunctionSettings(), at: selectedStepIndex + 1)
        selectedStepIndex += 1
    }

    /// Remove the selected step; the last one left stays.
    public func removeSelectedStep() {
        guard steps.count > 1 else { return }
        steps.remove(at: selectedStepIndex)
    }

    /// Move the selected step one place earlier (`by: -1`) or later (`1`),
    /// keeping it selected.
    public func moveSelectedStep(by offset: Int) {
        let from = selectedStepIndex
        let to = from + offset
        guard steps.indices.contains(to) else { return }
        steps.swapAt(from, to)
        selectedStepIndex = to
    }

    // MARK: - File list

    public func add(urls: [URL]) {
        // Keyed by file identity, not the exact URL, and checked within the
        // incoming batch too: one drop can name a file twice (a folder plus a
        // file inside it), or spell it two ways ("/var/…" vs "/private/var/…").
        var seen = Set(items.map { Self.identityKey($0.url) })
        for url in urls where seen.insert(Self.identityKey(url)).inserted {
            items.append(item(at: url))
        }
        analyzeIfNeeded()
    }

    private func item(at url: URL) -> FileItem {
        FileItem(url: url, isFolder: provider.isFolder(atPath: url.filePath))
    }

    /// The folder resolved through symlinks plus the file's own name, so two
    /// URLs naming the same file share a key. The file itself isn't resolved:
    /// a symlink stays a separate item from its target.
    private static func identityKey(_ url: URL) -> String {
        let url = url.standardizedFileURL  // fold "x/.." first
        return url.deletingLastPathComponent().resolvingSymlinksInPath()
            .appending(component: url.lastPathComponent).path(percentEncoded: false)
    }

    public func removeSelected() {
        remove(ids: selection)
    }

    public func remove(ids: Set<FileItem.ID>) {
        items.removeAll { ids.contains($0.id) }
        selection.subtract(ids)
        analysis.forget(ids)
    }

    public func clear() {
        items.removeAll()
        selection.removeAll()
        analysis.cancelAll()
    }

    public func setEnabled(_ enabled: Bool, for id: FileItem.ID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].isEnabled = enabled
    }

    /// Reorder the table: move the dragged rows to `offset` (the drop position
    /// among the current rows). Used by the table's drag-to-reorder.
    public func moveRows(ids droppedIDStrings: [String], toOffset offset: Int) {
        let draggedIDs = Set(droppedIDStrings.compactMap(UUID.init(uuidString:)))
        let source = IndexSet(items.indices.filter { draggedIDs.contains(items[$0].id) })
        guard !source.isEmpty else { return }
        items.move(fromOffsets: source, toOffset: offset)
    }

    // MARK: - Rename

    /// Apply the plan: move each actionable file, record history, and register
    /// an undo that moves them back. The batch is ordered so chained renames
    /// (shifts, swaps, rotations) run safely, and it is all-or-nothing — any
    /// failure rolls the whole batch back — so a file is never stranded.
    public func performRename(undoManager: UndoManager?) {
        planAfresh()
        renameFailures = commit(RenameEngine.actionableRenames(plan), undoManager: undoManager).failures
    }

    /// Move the planned rows' files, in an order that lets chains and swaps
    /// run, and record the batch in history. Returns what happened, with no
    /// failures when the whole batch succeeded.
    private func commit(_ actions: [PlannedRename], undoManager: UndoManager?) -> FileMover.Outcome {
        guard !actions.isEmpty else { return FileMover.Outcome() }
        let moves = actions.map { MoveOp(from: $0.url, to: $0.url.renamed(to: $0.proposedName)) }
        let outcome = apply(
            RenameSequencer.ordered(moves).map(FileMover.Step.move), undoManager: undoManager,
            actionName: "Rename")
        if outcome.failures.isEmpty {
            recordHistory(
                actions.map { HistoryEntry.Row(original: $0.originalName, renamed: $0.proposedName) })
        }
        return outcome
    }

    // MARK: - Renaming from Shortcuts

    /// What a rename run from outside the window did.
    public struct OutsideRename: Sendable {
        /// Where each file is now, in the order given: renamed or not.
        public let files: [URL]
        /// The files left as they were, and why: one Smart Name couldn't
        /// read, a name that would collide.
        public let skipped: [String]
    }

    /// Rename `urls` with `steps`, as Shortcuts asks: the same plan, the same
    /// all-or-nothing moves and the same history as the Rename button, but
    /// not the window's files or settings, which stay as they are. Smart Name
    /// reads each file first. Throws when nothing could be renamed, the files
    /// couldn't be moved (none are), or Smart Name can't run on this Mac.
    public func rename(_ urls: [URL], steps: [RenameFunction], options: RenameOptions) async throws
        -> OutsideRename
    {
        // A shortcut can hand the same file over twice; it is renamed once.
        var rows: [String: FileItem] = [:]
        var items: [FileItem] = []
        for url in urls where rows[Self.identityKey(url)] == nil {
            let item = item(at: url)
            rows[Self.identityKey(url)] = item
            items.append(item)
        }
        var documents: [URL: DocumentSummary] = [:]
        var skipped: [String] = []
        if steps.contains(where: \.readsDocument) {
            guard summarizer.availability == .available else {
                throw OutsideRenameError(summarizer.availability.explanation ?? "Smart Name can’t run.")
            }
            (documents, skipped) = await readDocuments(items)
        }
        let plan = RenameEngine.plan(
            items: items, steps: steps, options: options,
            provider: planProvider(for: steps, documents: documents))
        skipped += plan.compactMap { row in row.issue.map { "\(row.originalName): \($0.explanation)" } }
        let actions = RenameEngine.actionableRenames(plan)
        if actions.isEmpty, !skipped.isEmpty {
            throw OutsideRenameError("Nothing was renamed. " + skipped.joined(separator: " "))
        }
        let outcome = commit(actions, undoManager: nil)
        guard outcome.failures.isEmpty else {
            throw OutsideRenameError(
                "Nothing was renamed. " + outcome.failures.joined(separator: " "))
        }
        let trail = MoveTrail(outcome.moves)
        let files = urls.map { trail.location(of: rows[Self.identityKey($0)]?.url ?? $0) }
        return OutsideRename(files: files, skipped: skipped)
    }

    /// Read `items` for Smart Name through a queue of their own, the same as
    /// the window's (which gets a scan's text while the model answers for the
    /// file before), starting from what the window has read — or been told —
    /// for any of them. Returns what was found, and why the rest weren't.
    private func readDocuments(_ items: [FileItem]) async -> ([URL: DocumentSummary], [String]) {
        let reader = DocumentAnalysis(summarizer: summarizer)
        let known = windowDocuments
        for item in items {
            if let summary = known[item.url] { reader.correct(item.id, to: summary) }
        }
        reader.analyze(items)
        await reader.waitUntilIdle()
        var documents: [URL: DocumentSummary] = [:]
        var failures: [String] = []
        for item in items {
            if let summary = reader.summaries[item.id] {
                documents[item.url] = summary
            } else if case let .failed(reason) = reader.status[item.id] {
                failures.append("\(item.originalName): \(reason)")
            }
        }
        return (documents, failures)
    }

    /// Rename a single file now (double-click / context menu), outside the
    /// batch plan. Returns false — and populates `renameFailures` — when the
    /// name is empty, contains a "/", is taken, or the move fails.
    @discardableResult
    public func renameSingle(_ id: FileItem.ID, to newName: String, undoManager: UndoManager?)
        -> Bool
    {
        guard let item = items.first(where: { $0.id == id }) else { return false }
        let trimmed = newName.trimmingCharacters(in: .whitespaces)
        // Validate and check for collisions with the same engine rules — and
        // the same injected provider — the batch plan uses, so collision
        // semantics live in one place.
        let planned = RenameEngine.planOverride(name: trimmed, for: item, provider: provider)
        guard planned.willRename, planned.issue == nil else {
            // A real problem (taken name, or "/"/"."/".." etc.) is surfaced; an
            // unchanged name is just a silent no-op.
            if let issue = planned.issue { renameFailures = ["\(trimmed): \(issue.explanation)"] }
            return false
        }
        let move = MoveOp(from: item.url, to: item.url.renamed(to: trimmed))
        let outcome = apply([.move(move)], undoManager: undoManager, actionName: "Rename")
        guard outcome.failures.isEmpty else {
            renameFailures = outcome.failures
            return false
        }
        recordHistory([.init(original: item.originalName, renamed: trimmed)])
        return true
    }

    /// Execute steps in order, updating the table and registering the inverse
    /// for undo. All-or-nothing (see `FileMover`). Returns what happened, with
    /// no failures when the whole batch succeeded; the table keeps pointing at
    /// each file's real location either way.
    private func apply(
        _ steps: [FileMover.Step], undoManager: UndoManager?, actionName: String
    ) -> FileMover.Outcome {
        let outcome = mover.run(steps)
        updateItemURLs(outcome.moves)
        planAfresh()  // also after a failure, for what was in the way
        if outcome.failures.isEmpty, !outcome.applied.isEmpty {
            registerUndo(outcome.inverse, with: undoManager, actionName: actionName)
        }
        return outcome
    }

    /// Have ⌘Z carry out `steps`. An undo that fails (a file is in the way, say)
    /// puts everything back and says why, and stays on offer if it could work
    /// once that is cleared. A redo is the same, the other way round.
    private func registerUndo(
        _ steps: [FileMover.Step], with undoManager: UndoManager?, actionName: String
    ) {
        undoManager?.registerUndo(withTarget: self) { model in
            let outcome = model.apply(steps, undoManager: undoManager, actionName: actionName)
            guard !outcome.failures.isEmpty else { return }
            model.renameFailures = outcome.failures
            if outcome.canRetry {
                model.offerAgain(steps, with: undoManager, actionName: actionName)
            }
        }
        undoManager?.setActionName(actionName)
    }

    /// Put an undo that failed back on the undo stack, or a redo that failed
    /// back on the redo stack. What is registered during an undo goes to the
    /// redo stack, so this registers there, then has the undo manager redo it
    /// once the undo is over, which registers `steps` where they came from. The
    /// other batches on both stacks stay where they are.
    /// /documentation/foundation/undomanager/isundoing
    private func offerAgain(
        _ steps: [FileMover.Step], with undoManager: UndoManager?, actionName: String
    ) {
        guard let undoManager else { return }
        let wasUndoing = undoManager.isUndoing
        undoManager.registerUndo(withTarget: self) { model in
            model.registerUndo(steps, with: undoManager, actionName: actionName)
        }
        Task { if wasUndoing { undoManager.redo() } else { undoManager.undo() } }
    }

    /// Point the table at where the moves left each file, those inside a
    /// renamed folder included.
    private func updateItemURLs(_ moves: [MoveOp]) {
        guard !moves.isEmpty else { return }
        let trail = MoveTrail(moves)
        for index in items.indices {
            let location = trail.location(of: items[index].url)
            guard location != items[index].url else { continue }
            items[index].url = location
            analysis.follow(items[index].id, to: location)
        }
    }

    // MARK: - Presets

    public func saveCurrentAsPreset(named name: String) {
        presets.removeAll { $0.name == name }
        presets.append(Preset(name: name, steps: functions, options: options))
        save { try store.savePresets(presets) }
    }

    public func apply(_ preset: Preset) {
        guard !preset.steps.isEmpty else { return }
        options = preset.options
        selectedStepIndex = 0
        steps = preset.steps.map(FunctionSettings.init(loading:))
    }

    public func deletePreset(named name: String) {
        presets.removeAll { $0.name == name }
        save { try store.savePresets(presets) }
    }

    /// Write presets or history, and say why if they couldn't be: what is on
    /// screen looks saved either way, and would be gone at the next launch.
    private func save(_ write: () throws -> Void) {
        do { try write() } catch { saveFailure = error.localizedDescription }
    }

    // MARK: - History

    private func recordHistory(_ rows: [HistoryEntry.Row]) {
        history.insert(HistoryEntry(date: Date(), rows: rows), at: 0)
        if history.count > 50 { history = Array(history.prefix(50)) }
        save { try store.saveHistory(history) }
    }

    public func clearHistory() {
        history.removeAll()
        save { try store.saveHistory(history) }
    }
}

/// Smart Name's findings as file metadata. Unless another step needs the
/// file's own dates, this never asks the base provider (a disk and ImageIO
/// read per file).
private struct SummarizedMetadataProvider: FileMetadataProvider {
    let base: FileMetadataProvider
    let documents: [URL: DocumentSummary]

    func metadata(for url: URL, reading fields: MetadataFields) -> FileMetadata {
        let fromFile = fields.subtracting(.document)
        var metadata = fromFile.isEmpty ? FileMetadata() : base.metadata(for: url, reading: fromFile)
        metadata.document = documents[url]
        return metadata
    }

    func fileExists(atPath path: String) -> Bool {
        base.fileExists(atPath: path)
    }

    func isFolder(atPath path: String) -> Bool {
        base.isFolder(atPath: path)
    }
}

/// Why a rename from Shortcuts didn't happen, in words for the person.
struct OutsideRenameError: LocalizedError {
    public let errorDescription: String?

    init(_ description: String) {
        errorDescription = description
    }
}
