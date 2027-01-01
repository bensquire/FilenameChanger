import Foundation

/// A file queued for renaming. Identity is a stable id so the table and the
/// plan can refer to the same row even as the name or position changes.
public struct FileItem: Identifiable, Hashable, Sendable {
    public let id: UUID
    public var url: URL {
        didSet { place = Place(url) }
    }
    /// The left-edge checkbox: an unchecked row is skipped by the rename.
    public var isEnabled: Bool
    /// A folder's name has no extension to keep: "v1.2" is all name.
    public let isFolder: Bool

    /// Where the file is, in the pieces the plan needs for every row on every
    /// keystroke. Kept, as a URL works its path out afresh each time it is
    /// asked, and folding one with an accent in it costs more still.
    private struct Place: Hashable {
        /// The path of the folder the file is in, up to and including its "/".
        let folder: String
        let name: String
        let folderKey: String
        let key: String

        init(_ url: URL) {
            let path = url.deletingLastPathComponent().filePath
            folder = path == "/" ? path : path + "/"
            name = url.lastPathComponent
            folderKey = folder.caseFolded
            key = folderKey + name.caseFolded
        }
    }
    private var place: Place

    public var originalName: String { place.name }

    public init(url: URL, isFolder: Bool = false, isEnabled: Bool = true, id: UUID = UUID()) {
        self.id = id
        self.url = url
        self.isFolder = isFolder
        self.isEnabled = isEnabled
        place = Place(url)
    }

    /// The file's path when it is called `name`: a sibling in the same folder,
    /// or inside a folder there when `name` has a "/" ("Barclays/Statement.pdf",
    /// from a Smart Name template that files into folders).
    func path(renamedTo name: String) -> String { place.folder + name }

    /// The file's path, and the one it has when called `name`, as keys: two
    /// paths with one key are one file (`String.caseFolded`).
    var pathKey: String { place.key }
    func pathKey(renamedTo name: String) -> String { place.folderKey + name.caseFolded }

    /// How many of `folders`, outermost first, the file is in already: both of
    /// "Acme Energy", "Bill" for one in "Acme Energy/Bill", the first for one in
    /// "Acme Energy".
    func depth(in folders: [String]) -> Int {
        let innermost = folders.indices.last { last in
            place.folderKey.hasSuffix("/\(folders[...last].joined(separator: "/").caseFolded)/")
        }
        return innermost.map { $0 + 1 } ?? 0
    }

    /// A name this file has, or could be given, split at its extension. A
    /// folder has none: "v1.2" isn't a "v1" of kind ".2".
    func split(_ name: String) -> (base: String, ext: String) {
        if isFolder { return (name, "") }
        let ns = name as NSString
        return (ns.deletingPathExtension, ns.pathExtension)
    }
}

/// The three cross-cutting switches from the original's Options menu.
public struct RenameOptions: Sendable, Equatable, Codable {
    /// Operate on the name without its extension, leaving the extension intact.
    public var hideExtension: Bool
    /// Case-insensitive matching for the replace and wildcard functions.
    public var ignoreCase: Bool
    /// Resolve names that would collide within the batch by appending " 1",
    /// " 2"… before the extension, rather than flagging them.
    public var forceUnique: Bool

    public init(hideExtension: Bool = false, ignoreCase: Bool = false, forceUnique: Bool = false) {
        self.hideExtension = hideExtension
        self.ignoreCase = ignoreCase
        self.forceUnique = forceUnique
    }

    /// The name as it should appear in the table: with its extension stripped
    /// when Hide Extensions is on. The extension is only hidden, never removed —
    /// the real file keeps it — so this is a presentation concern. A folder has
    /// none to hide.
    public func displayName(for name: String, isFolder: Bool) -> String {
        hideExtension && !isFolder ? (name as NSString).deletingPathExtension : name
    }
}

/// The parts of `FileMetadata` a step uses. They cost very different amounts,
/// so only those are read: for 1,000 photos, file dates take 8 ms and EXIF
/// dates 220 ms (release build).
public struct MetadataFields: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// When the file was created and last changed, from the disk.
    public static let fileDates = MetadataFields(rawValue: 1 << 0)
    /// When a photo was taken, from inside the file.
    public static let exifDate = MetadataFields(rawValue: 1 << 1)
    /// What Smart Name read in the file. Found ahead of the plan, which never
    /// reads a document itself.
    public static let document = MetadataFields(rawValue: 1 << 2)
}

/// Metadata a function may need, read once per file and injected so tests
/// stay off the clock and the disk.
public struct FileMetadata: Sendable, Equatable {
    public var creationDate: Date?
    public var modificationDate: Date?
    public var exifDate: Date?
    /// What reading the file's contents found, for Smart Name. Nil until the
    /// file has been read — reading is slow, so it happens outside the plan.
    public var document: DocumentSummary?

    public init(
        creationDate: Date? = nil, modificationDate: Date? = nil, exifDate: Date? = nil,
        document: DocumentSummary? = nil
    ) {
        self.creationDate = creationDate
        self.modificationDate = modificationDate
        self.exifDate = exifDate
        self.document = document
    }
}

/// A document's title, who it is from, what kind of document it is, and its
/// date (the date it was issued or written), as read from its contents.
public struct DocumentSummary: Sendable, Equatable {
    public var title: String
    /// The company, organisation or person that sent or issued it; nil when
    /// the document doesn't say.
    public var from: String?
    /// What kind of document it is, in a word or two from a fixed list
    /// ("Bill", "Statement", "Payslip"), so names sort together; nil when it
    /// is none of them.
    public var type: String?
    /// The date the document gives, or the file's creation date when it gives
    /// none (put in once it is read, so the plan never goes to the disk). Nil
    /// only when neither exists.
    public var date: Date?

    public init(title: String, from: String? = nil, type: String? = nil, date: Date? = nil) {
        self.title = title
        self.from = from
        self.type = type
        self.date = date
    }
}

/// Supplies per-file metadata and answers whether a target name is already
/// taken on disk. The real implementation reads the file system; tests pass
/// a fake. See `SystemFileMetadataProvider`.
public protocol FileMetadataProvider: Sendable {
    /// The `fields` asked for; the others may be left nil.
    func metadata(for url: URL, reading fields: MetadataFields) -> FileMetadata
    /// True when a file already exists at `path` (used to flag collisions with
    /// files outside the batch). A path, not a URL: it is asked for every row
    /// on every keystroke.
    func fileExists(atPath path: String) -> Bool
    /// True for a folder, or a link to one; false for a package (`.app`,
    /// `.rtfd`…), which is a folder on disk but one item to the user.
    func isFolder(atPath path: String) -> Bool
}

/// Why a row cannot be renamed — the original's "grey rows". An `Error` too, for
/// what only comes to light as the name is made or the file is moved.
public enum RenameIssue: LocalizedError, Equatable {
    /// Another file already exists with the proposed name.
    case collision
    /// Two rows in the batch resolve to the same name.
    case duplicateResult
    /// The proposed name is empty, or contains a path separator where folders
    /// aren't being made, or names a folder that can't be one ("", ".", "..",
    /// or hidden).
    case invalidName
    /// The proposed name, or a folder in it, is longer than the disk allows.
    case tooLong
    /// The proposed name starts with a dot and the file's own doesn't, so the
    /// file would vanish from Finder.
    case hidden
    /// Matching the pattern against this name was stopped for taking too long.
    case tooSlow

    public var errorDescription: String? { explanation }

    /// Why a row can't be renamed, in words for the person: a grey row's
    /// tooltip, a line in the alert, and a file Shortcuts left alone.
    public var explanation: String {
        switch self {
        case .collision: return "A file with this name already exists."
        case .duplicateResult: return "Another row would get this same name."
        case .invalidName: return "This name is empty, or contains a “/” or a folder that can’t be made."
        case .tooLong:
            return "This name is too long. A name can have 255 characters, fewer with accents or emoji."
        case .hidden: return "This name starts with a dot, which would hide the file in Finder."
        case .tooSlow: return "This pattern takes too long to match against this name."
        }
    }
}

/// One row of the engine's output: the name a file would take, whether it
/// would actually change, and any issue blocking it.
public struct PlannedRename: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let url: URL
    public let originalName: String
    /// Mirrors of the source `FileItem`'s, so the table can draw the row
    /// without scanning the item list for each row.
    public let isFolder: Bool
    public let isEnabled: Bool
    public let proposedName: String
    /// False when the row is skipped: disabled, no match, unchanged, or blocked
    /// by an issue.
    public let willRename: Bool
    public let issue: RenameIssue?
    /// The very path the plan found free.
    let destination: String

    /// The move that carries this row out; only for one that will be renamed.
    public var move: MoveOp {
        MoveOp(from: url, to: URL(filePath: destination, directoryHint: .notDirectory))
    }
}

/// Where a generated string (sequence or date) is placed relative to the name.
public enum Placement: String, Sendable, CaseIterable, Codable {
    case prepend
    case append
    case replaceAll
}

extension URL {
    /// A case-folded full-path key: on a case-insensitive volume, two URLs with
    /// the same key are the same file. This is the single collision rule the
    /// `RenameEngine` (what counts as a clash) and the `RenameSequencer` (what
    /// counts as occupied) both rely on, so they can never drift apart.
    var caseFoldedPathKey: String { filePath.caseFolded }

    /// The decoded file-system path, without the trailing "/" a directory URL
    /// carries: a package found by a folder walk ("Foo.app/") and a rename
    /// target built from its name ("Foo.app") are the same path. The older
    /// `path` dropped it; its replacement keeps it.
    /// /documentation/foundation/url/path(percentencoded:)
    public var filePath: String {
        let path = path(percentEncoded: false)
        return path != "/" && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

}

extension String {
    /// The same for every spelling of a name the disk takes as one file. Case
    /// folding, not lower case: APFS has "straße" and "STRASSE", or "σας" and
    /// "ΣΑΣ", as one name. In plain ASCII the two agree, and it is folded by the
    /// byte: `lowercased()` goes letter by letter through a name that has been
    /// an `NSString`, which was a quarter of a Prepend plan.
    var caseFolded: String {
        guard isASCII else { return folding(options: .caseInsensitive, locale: nil) }
        return String(decoding: utf8.map { (0x41...0x5A).contains($0) ? $0 | 0x20 : $0 }, as: UTF8.self)
    }

    /// Most names are, and need none of Unicode's care.
    var isASCII: Bool { utf8.allSatisfy(UTF8.isASCII) }
}
