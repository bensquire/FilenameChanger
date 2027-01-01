import Foundation

/// One file-move operation: move the file at `from` to `to`. Both are full URLs
/// in the same directory (a rename is a move within the parent folder), or `to`
/// is in a folder below it, when Smart Name files the document away.
public struct MoveOp: Equatable, Sendable {
    public let from: URL
    public let to: URL

    public init(from: URL, to: URL) {
        self.from = from
        self.to = to
    }
}

/// Orders a batch of renames so no move ever lands on a file that has not yet
/// moved out of the way, inserting moves through a temporary name to break
/// cycles — a swap (`a→b`, `b→a`) or a rotation (`a→b→c→a`). This is what lets
/// the app perform chained renames that a naive one-pass rename would refuse.
/// A folder moves after the files inside it, whose paths it would change.
///
/// Pure: it performs no file-system access and simply returns the ordered move
/// list, so it is fully unit-tested. The caller executes the moves in order.
///
/// Precondition, guaranteed by `RenameEngine`'s collision check: destinations
/// are distinct, and any destination that is occupied on disk is the source of
/// another move in the batch (never an outside file that will not move). A
/// case-only move — `from` and `to` the same file on a case-insensitive volume
/// — is emitted directly, since the move renames the file in place.
public enum RenameSequencer {
    /// A hidden, unique sibling of `source` to park a file under while breaking
    /// a cycle — in the same directory so the move stays an on-volume rename,
    /// never a cross-device copy. This is the default `temporaryName`; tests
    /// inject a deterministic one.
    public static func temporaryName(for source: URL) -> URL {
        source.deletingLastPathComponent()
            .appending(component: ".filenamechanger-rename-\(UUID().uuidString).tmp")
    }

    /// Each move goes once the moves it waits for have gone, found by following
    /// what each waits for, so the time grows with the batch: shifting 4,000
    /// numbered files by one takes 5 ms to order, where looking through the
    /// whole list for the next free move took 3.9 s (release build).
    public static func ordered(
        _ moves: [MoveOp], temporaryName: (URL) -> URL = temporaryName
    ) -> [MoveOp] {
        let waits = waits(of: moves)
        var result: [MoveOp] = []
        var source = moves.map(\.from)  // where each file is, as moves are emitted
        var hasLeft = Array(repeating: false, count: moves.count)
        var isReached = hasLeft
        var nextWait = Array(repeating: 0, count: moves.count)

        for first in moves.indices where !isReached[first] {
            isReached[first] = true
            // A move, what it waits for, what that waits for, and so on. A list,
            // not recursion: a shift of 10,000 files is 10,000 deep.
            var path = [first]
            while let index = path.last {
                guard nextWait[index] < waits[index].count else {
                    result.append(MoveOp(from: source[index], to: moves[index].to))
                    hasLeft[index] = true
                    path.removeLast()
                    continue
                }
                let other = waits[index][nextWait[index]]
                if hasLeft[other] {
                    nextWait[index] += 1
                } else if isReached[other] {
                    // `other` is waiting, further back, for this very move: a
                    // cycle. Park its file under a temporary name, which frees
                    // its place; it reaches its destination in its turn.
                    let parked = temporaryName(source[other])
                    result.append(MoveOp(from: source[other], to: parked))
                    source[other] = parked
                    hasLeft[other] = true
                } else {
                    isReached[other] = true
                    path.append(other)
                }
            }
        }
        return result
    }

    /// The moves each move must wait for, by index: first those of files inside
    /// the folder it moves, then the one that vacates its destination, and the
    /// ones that vacate a name its destination needs as a folder ("Acme" moving
    /// away before a bill is filed into a new "Acme/").
    private static func waits(of moves: [MoveOp]) -> [[Int]] {
        let sources = moves.map(\.from.caseFoldedPathKey)
        let moveFrom = Dictionary(
            zip(sources, moves.indices), uniquingKeysWith: { first, _ in first })
        var contents = Array(repeating: [Int](), count: moves.count)
        var vacating = contents
        // The nearest folder above a path that is itself moving. Kept per
        // folder, as a batch's files are mostly in one.
        var movingFolders: [String: Int?] = [:]
        func movingFolder(above key: String) -> Int? {
            let folder = key.parentPath
            guard !folder.isEmpty else { return nil }
            if let known = movingFolders[folder] { return known }
            let found = moveFrom[folder] ?? movingFolder(above: folder)
            movingFolders[folder] = found
            return found
        }
        for (index, move) in moves.enumerated() {
            if let folder = movingFolder(above: sources[index]) { contents[folder].append(index) }
            let destination = move.to.caseFoldedPathKey
            if destination != sources[index], let occupant = moveFrom[destination] {
                vacating[index].append(occupant)
            }
            let home = sources[index].parentPath
            var folder = destination.parentPath
            while folder.count > home.count {
                if let occupant = moveFrom[folder] { vacating[index].append(occupant) }
                folder = folder.parentPath
            }
        }
        return zip(contents, vacating).map { $0 + $1 }
    }
}

/// Where files are after a list of moves, replayed in order: each through its
/// own moves (a swap goes by a temporary name) and those of any folder it is in.
public struct MoveTrail {
    /// The moves that start at each path, by position in the list.
    private let movesFrom: [String: [Int]]
    private let moves: [MoveOp]

    public init(_ moves: [MoveOp]) {
        self.moves = moves
        movesFrom = Dictionary(grouping: moves.indices) { moves[$0].from.filePath }
    }

    /// Where the file that was at `url` before the moves is now.
    public func location(of url: URL) -> URL {
        var url = url
        var next = 0
        while let (index, moved) = firstMove(of: url, from: next) {
            url = moved
            next = index + 1
        }
        return url
    }

    /// The first move, at or after position `start`, that takes the file at
    /// `url` somewhere, whether by itself or along with a folder it is in.
    private func firstMove(of url: URL, from start: Int) -> (index: Int, moved: URL)? {
        let path = url.filePath
        var first: (index: Int, moved: URL)?
        var ancestor = path
        while !ancestor.isEmpty {
            if let index = movesFrom[ancestor]?.first(where: { $0 >= start }), index < first?.index ?? .max {
                let to = moves[index].to
                let rest = path.dropFirst(ancestor.count)
                first = (index, rest.isEmpty ? to : URL(filePath: to.filePath + rest))
            }
            ancestor = ancestor.parentPath
        }
        return first
    }
}

extension String {
    /// The folder this path is in, without a trailing "/"; empty for something
    /// at the top of the disk.
    fileprivate var parentPath: String {
        lastIndex(of: "/").map { String(self[..<$0]) } ?? ""
    }
}
