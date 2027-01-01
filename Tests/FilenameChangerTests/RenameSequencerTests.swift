import Foundation
import Testing

@testable import RenameKit

/// The pure ordering of a rename batch: shifts need only reordering, cycles
/// (swaps, rotations) need a move through a temporary name. No file system.
@Suite("RenameSequencer: safe ordering of chained renames")
struct RenameSequencerTests {
    private let dir = URL(fileURLWithPath: "/d")
    private func u(_ name: String) -> URL { dir.appendingPathComponent(name) }
    private func op(_ from: String, _ to: String) -> MoveOp {
        MoveOp(from: u(from), to: u(to))
    }
    /// A deterministic temp name so the expected sequence is stable.
    private func ordered(_ moves: [MoveOp]) -> [MoveOp] {
        var counter = 0
        return RenameSequencer.ordered(moves) { _ in
            defer { counter += 1 }
            return self.u("TMP\(counter)")
        }
    }

    @Test("independent renames keep their order, no temp")
    func independent() {
        #expect(ordered([op("a", "x"), op("b", "y")]) == [op("a", "x"), op("b", "y")])
    }

    @Test("a shift runs tail-first so nothing is overwritten")
    func shift() {
        // 1→2, 2→3, 3→4 must run 3→4, 2→3, 1→2.
        #expect(
            ordered([op("1", "2"), op("2", "3"), op("3", "4")])
                == [op("3", "4"), op("2", "3"), op("1", "2")])
    }

    @Test("a swap parks one file under a temp name")
    func swap() {
        #expect(
            ordered([op("a", "b"), op("b", "a")])
                == [op("a", "TMP0"), op("b", "a"), op("TMP0", "b")])
    }

    @Test("a three-way rotation parks one file and unwinds")
    func rotation() {
        #expect(
            ordered([op("a", "b"), op("b", "c"), op("c", "a")])
                == [op("a", "TMP0"), op("c", "a"), op("b", "c"), op("TMP0", "b")])
    }

    @Test("a case-only move is emitted directly, no temp")
    func caseOnly() {
        #expect(ordered([op("photo", "PHOTO")]) == [op("photo", "PHOTO")])
    }

    @Test("an empty batch orders to nothing")
    func empty() {
        #expect(ordered([]) == [])
    }

    @Test("a folder moves after the files inside it, wherever it is in the list")
    func folderAfterContents() {
        let moves = [op("Dir", "x-Dir"), op("Dir/Sub/a", "Dir/Sub/x-a"), op("Dir/Sub", "Dir/x-Sub")]
        #expect(
            ordered(moves)
                == [op("Dir/Sub/a", "Dir/Sub/x-a"), op("Dir/Sub", "Dir/x-Sub"), op("Dir", "x-Dir")])
    }

    @Test("a file is filed into a folder only once the name it needs is free")
    func filedAfterNameVacated() {
        #expect(
            ordered([op("scan", "Acme/bill"), op("Acme", "Old Acme")])
                == [op("Acme", "Old Acme"), op("scan", "Acme/bill")])
    }

    @Test("a file filed into a folder of its own name goes through a temp")
    func filedIntoOwnName() {
        #expect(ordered([op("Acme", "Acme/bill")]) == [op("Acme", "TMP0"), op("TMP0", "Acme/bill")])
    }
}

@Suite("MoveTrail: where files are after a batch")
struct MoveTrailTests {
    private func u(_ path: String) -> URL { URL(filePath: "/d/\(path)") }
    private func trail(_ moves: [(String, String)]) -> MoveTrail {
        MoveTrail(moves.map { MoveOp(from: u($0), to: u($1)) })
    }

    @Test("each file of a swap is followed through its own moves")
    func swap() {
        let trail = trail([("a", "TMP"), ("b", "a"), ("TMP", "b")])
        #expect(trail.location(of: u("a")) == u("b"))
        #expect(trail.location(of: u("b")) == u("a"))
    }

    @Test("a file goes with the folders it is in, and keeps its own new name")
    func folders() {
        let trail = trail([("Dir/Sub/a", "Dir/Sub/x-a"), ("Dir/Sub", "Dir/x-Sub"), ("Dir", "x-Dir")])
        #expect(trail.location(of: u("Dir/Sub/a")) == u("x-Dir/x-Sub/x-a"))
        #expect(trail.location(of: u("Dir/Sub/b")) == u("x-Dir/x-Sub/b"))
    }

    @Test("a file no move touches stays where it is, even beside a folder of a longer name")
    func untouched() {
        let trail = trail([("Dir", "x-Dir")])
        #expect(trail.location(of: u("Dir 2/a")) == u("Dir 2/a"))
    }
}
