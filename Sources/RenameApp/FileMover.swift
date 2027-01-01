import Foundation
import RenameKit

/// Carries out an ordered batch of moves, all or nothing: on the first failure
/// every completed step is taken back. The one place the user's files change.
///
/// A move into a folder that isn't there yet (Smart Name filing into
/// "{from}/…") makes the folder first. Making one is a step like a move, taken
/// back in its turn: a folder made where a file used to be has to go before
/// that file can come home.
struct FileMover {
    /// One change on disk, and what takes it back.
    enum Step: Equatable {
        case move(MoveOp)
        case makeFolder(URL)
        /// Only while it is empty: one the user has put something in stays.
        case removeFolder(URL)

        var inverse: Step {
            switch self {
            case let .move(move): return .move(MoveOp(from: move.to, to: move.from))
            case let .makeFolder(folder): return .removeFolder(folder)
            case let .removeFolder(folder): return .makeFolder(folder)
            }
        }

        /// The name the step writes, or clears away.
        var name: String {
            switch self {
            case let .move(move): return move.to.lastPathComponent
            case let .makeFolder(folder), let .removeFolder(folder): return folder.lastPathComponent
            }
        }

        /// Whether the file a move takes is still there to be moved. Asked of
        /// the name itself: a link whose target has gone is still a file.
        var canStillHappen: Bool {
            guard case let .move(move) = self else { return true }
            return (try? FileManager.default.attributesOfItem(atPath: move.from.filePath)) != nil
        }
    }

    /// What a batch did.
    struct Outcome {
        /// Every step that happened, in order, including any that took one back
        /// after a failure.
        var applied: [Step] = []
        /// What went wrong: the name that couldn't be written and why, and any
        /// file a rollback couldn't put back. Empty when the whole batch
        /// succeeded.
        var failures: [String] = []
        /// Whether a batch that failed could still work later: everything was
        /// put back and the file it failed on is still there, so what stopped
        /// it (a file in the way, a locked folder) can be cleared.
        var canRetry = false

        /// The moves that happened, in order — replay them (`MoveTrail`) to
        /// know where each file is now.
        var moves: [MoveOp] {
            applied.compactMap { step in
                if case let .move(move) = step { return move }
                return nil
            }
        }

        /// The steps that take the whole batch back.
        var inverse: [Step] { applied.reversed().map(\.inverse) }
    }

    /// Moves one file, never onto another: `moveExclusively`, unless a test
    /// makes a move fail on demand.
    let moveItem: (URL, URL) throws -> Void

    /// Move a file, refusing a name that is taken in the same instant the disk
    /// would take it. `FileManager.moveItem` looks first and renames after, so
    /// a file made in between was replaced: 29,383 of 30,000 tries when another
    /// thread made one on purpose, and none of 30,000 this way.
    ///
    /// ExFAT can't do it (`ENOTSUP`, macOS 27.0.1); APFS, HFS+ and FAT can.
    /// There, and for a move to another disk, it is `moveItem`, which also puts
    /// any other failure into words.
    /// `man 2 renamex_np`, /documentation/foundation/filemanager/moveitem(at:to:)
    static func moveExclusively(from: URL, to: URL) throws {
        if renamex_np(from.filePath, to.filePath, UInt32(RENAME_EXCL)) == 0 { return }
        if errno == EEXIST { throw RenameIssue.collision }
        try FileManager.default.moveItem(at: from, to: to)
    }

    func run(_ steps: [Step]) -> Outcome {
        var outcome = Outcome()
        for step in steps {
            do {
                try take(step, recordingIn: &outcome.applied)
            } catch {
                outcome.failures = ["\(step.name): \(error.localizedDescription)"]
                outcome.canRetry = step.canStillHappen
                rollBack(&outcome)
                return outcome
            }
        }
        return outcome
    }

    /// Take back the steps made so far, newest first. A move back can itself
    /// fail (a file locked or deleted outside the app): that file stays where
    /// it is, possibly under a temporary name from a half-finished cycle, and
    /// the message says where it was left.
    private func rollBack(_ outcome: inout Outcome) {
        for step in outcome.inverse {
            do {
                try take(step, recordingIn: &outcome.applied)
            } catch {
                guard case let .move(back) = step else { continue }
                outcome.canRetry = false
                outcome.failures.append(
                    "\(back.to.lastPathComponent) (left as \(back.from.lastPathComponent))")
            }
        }
    }

    /// Carry out one step, adding what it did to `applied`.
    private func take(_ step: Step, recordingIn applied: inout [Step]) throws {
        switch step {
        case let .move(move):
            // Only a file changing folders can need one made. A file renamed in
            // place whose folder has gone has gone too, and must just fail.
            if move.from.deletingLastPathComponent() != move.to.deletingLastPathComponent() {
                try makeFolders(for: move.to, recordingIn: &applied)
            }
            try moveItem(move.from, move.to)
            applied.append(step)
        case let .makeFolder(folder):
            guard !FileManager.default.fileExists(atPath: folder.filePath) else { return }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            applied.append(step)
        case let .removeFolder(folder):
            // `rmdir` itself refuses a folder with anything in it, so a file
            // that arrives between a look and a delete can't be deleted.
            if rmdir(folder.filePath) == 0 { applied.append(step) }
        }
    }

    /// Make the folders `destination` sits in that don't exist yet, one level
    /// at a time, outermost first, so a failure partway still knows what to
    /// take away.
    /// /documentation/foundation/filemanager/createdirectory(at:withintermediatedirectories:attributes:)
    private func makeFolders(for destination: URL, recordingIn applied: inout [Step]) throws {
        var missing: [URL] = []
        var folder = destination.deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: folder.filePath) {
            missing.insert(folder, at: 0)
            folder = folder.deletingLastPathComponent()
        }
        for folder in missing { try take(.makeFolder(folder), recordingIn: &applied) }
    }
}
