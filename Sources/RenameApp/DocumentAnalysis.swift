import Foundation
import Observation
import RenameIntelligence
import RenameKit

/// Smart Name's reading queue: each file is read once, in the background, and
/// what was found is kept for the plan to name it from. Keyed by the row's id
/// rather than its URL, so renaming a file (or undoing that) never reads it
/// again.
@MainActor
@Observable
public final class DocumentAnalysis {
    public enum Status: Equatable, Sendable {
        /// Waiting to be read, or being read.
        case pending
        case failed(String)
    }

    public private(set) var summaries: [FileItem.ID: DocumentSummary] = [:]
    /// Rows not yet read, or that couldn't be. A row with a summary has no
    /// status.
    public private(set) var status: [FileItem.ID: Status] = [:]

    private let summarizer: DocumentSummarizer
    /// For the date of a file whose contents give none.
    private let provider: FileMetadataProvider
    /// Waiting to be read, oldest first.
    private var queue: [FileItem.ID] = []
    /// Where each row being read, or waiting to be, is now.
    private var locations: [FileItem.ID: URL] = [:]
    private var worker: Task<Void, Never>?

    public init(summarizer: DocumentSummarizer, provider: FileMetadataProvider) {
        self.summarizer = summarizer
        self.provider = provider
    }

    /// Whether the model can read files on this Mac right now. Read live: it
    /// changes as Apple Intelligence is turned on or finishes downloading.
    public var availability: ModelAvailability { summarizer.availability }

    /// Rows still to be read, for the "Reading 3 documents" progress line.
    public var pendingCount: Int {
        status.values.count { $0 == .pending }
    }

    /// Queue every row not already read, queued or failed — while the model
    /// is available. Rows are read one at a time: the on-device model answers
    /// one request at a time.
    public func analyze(_ items: [FileItem]) {
        guard availability == .available else { return }
        for item in items where summaries[item.id] == nil && status[item.id] == nil {
            status[item.id] = .pending
            locations[item.id] = item.url
            queue.append(item.id)
        }
        guard worker == nil, !queue.isEmpty else { return }
        worker = Task { await drain() }
    }

    /// A rename has moved the file of row `id`, which may not have been read yet.
    public func follow(_ id: FileItem.ID, to url: URL) {
        if locations[id] != nil { locations[id] = url }
    }

    /// Put what the person says a document is in place of what was read — or
    /// of a read that failed, or one not yet done, which is then not read.
    public func correct(_ id: FileItem.ID, to summary: DocumentSummary) {
        queue.removeAll { $0 == id }
        locations[id] = nil
        summaries[id] = summary
        status[id] = nil
    }

    /// Drop what was found for these rows, and stop waiting to read them.
    public func forget(_ ids: Set<FileItem.ID>) {
        queue.removeAll { ids.contains($0) }
        for id in ids {
            locations[id] = nil
            summaries[id] = nil
            status[id] = nil
        }
    }

    public func cancelAll() {
        worker?.cancel()
        worker = nil
        queue.removeAll()
        locations.removeAll()
        summaries.removeAll()
        status.removeAll()
    }

    /// Wait for the queue to empty: for a rename from Shortcuts, which names
    /// the files once they’re all read, and for tests.
    func waitUntilIdle() async {
        await worker?.value
    }

    /// Read the queue in order. The model answers one file at a time, but
    /// getting a file's text (OCR, for a scan) doesn't need it, so the next
    /// file's text is got while the model answers for this one.
    private func drain() async {
        var upcoming = takeNext()
        defer { upcoming?.text.cancel() }  // stopped early: drop the look-ahead
        while let current = upcoming, !Task.isCancelled {
            upcoming = takeNext()
            let result: Result<DocumentSummary, Error>
            do {
                let text = try await current.text.value
                // Removed while its text was being got: don't spend the model on it.
                guard status[current.id] == .pending else { continue }
                result = .success(try await summarizer.summarize(text))
            } catch {
                result = .failure(error)
            }
            // Forgotten (removed, or the list cleared) while it was being read.
            guard !Task.isCancelled, status[current.id] == .pending else { continue }
            let place = locations[current.id] ?? current.url
            if case .failure = result, place != current.url {
                // Renamed before it could be opened: read it where it is now.
                queue.insert(current.id, at: 0)
                if upcoming == nil { upcoming = takeNext() }
                continue
            }
            locations[current.id] = nil
            switch result {
            case var .success(summary):
                // Every row that was read gets a date: the document's, or the file's.
                if summary.date == nil {
                    summary.date = provider.metadata(for: place, reading: .fileDates).creationDate
                }
                summaries[current.id] = summary
                status[current.id] = nil
            case let .failure(error):
                status[current.id] = .failed(error.localizedDescription)
            }
        }
        if !Task.isCancelled { worker = nil }
    }

    /// The next row off the queue, with its text already being got.
    private func takeNext() -> (id: FileItem.ID, url: URL, text: Task<String, Error>)? {
        guard let id = queue.first, let url = locations[id] else { return nil }
        queue.removeFirst()
        let summarizer = summarizer
        return (id, url, Task { try await summarizer.extractText(from: url) })
    }
}
