import Foundation

/// Context handed to a function for one row.
public struct ItemContext: Sendable {
    /// Zero-based position in the working order (after any sequence sort).
    public let index: Int
    public let metadata: FileMetadata
    public let options: RenameOptions
    /// The time the plan has left for slow patterns.
    public let allowance: MatchingAllowance

    public init(
        index: Int, metadata: FileMetadata, options: RenameOptions,
        allowance: MatchingAllowance = MatchingAllowance()
    ) {
        self.index = index
        self.metadata = metadata
        self.options = options
        self.allowance = allowance
    }
}

/// Letter-case transforms for Change Case. The first three operate on the raw
/// text; the rest split it into words (on separators and camelCase boundaries)
/// and rejoin them in the chosen convention.
public enum TextCase: String, Sendable, CaseIterable, Codable {
    case title
    case lower
    case upper
    case snake
    case kebab
    case camel
    case pascal
    case screamingSnake

    /// Transform a name's base into this case.
    func apply(to text: String) -> String {
        switch self {
        case .title: return Self.titleCased(text)
        case .lower: return text.localizedLowercase
        case .upper: return text.localizedUppercase
        case .snake: return join(text, with: "_") { $0.localizedLowercase }
        case .kebab: return join(text, with: "-") { $0.localizedLowercase }
        case .screamingSnake: return join(text, with: "_") { $0.localizedUppercase }
        case .camel: return camel(text, upperFirst: false)
        case .pascal: return camel(text, upperFirst: true)
        }
    }

    /// The styles that split the name into words. They treat a "." as a word
    /// separator, so they must only ever see the name *without* its extension —
    /// otherwise snake/kebab/… would fold ".jpg" into the name and destroy it.
    /// Title/lower/upper, by contrast, may case the extension (honouring the
    /// Hide Extensions option).
    var operatesOnWords: Bool {
        switch self {
        case .title, .lower, .upper: return false
        case .snake, .kebab, .camel, .pascal, .screamingSnake: return true
        }
    }

    /// Lower/upper each word and join with `separator`. A name with no letters
    /// or digits yields no words; it is returned unchanged so the row skips
    /// rather than becoming empty.
    private func join(
        _ text: String, with separator: String, _ transform: (String) -> String
    ) -> String {
        let words = Self.words(in: text)
        return words.isEmpty ? text : words.map(transform).joined(separator: separator)
    }

    private func camel(_ text: String, upperFirst: Bool) -> String {
        let words = Self.words(in: text)
        guard !words.isEmpty else { return text }
        return words.enumerated()
            .map { index, word in
                index == 0 && !upperFirst ? word.localizedLowercase : Self.capitalized(word)
            }
            .joined()
    }

    /// Title Case that respects how words were written. Each word gets a
    /// capital first letter, except short joining words ("of", "the") after the
    /// first. A short all-capitals word is an acronym and is kept ("VAT",
    /// "BT"); a longer one is lowered first ("PHOTO" → "Photo"); a mixed-case
    /// one is kept as written ("iPhone", "eBay"). A name in capitals
    /// throughout is shouting, not acronyms, so it is lowered first.
    /// Separators are kept: "my_holiday-photo" → "My_Holiday-Photo".
    public static func titleCased(_ text: String) -> String {
        let shouting = isShouting(text)
        var result = ""
        var word = ""
        var isFirstWord = true
        func flush() {
            guard !word.isEmpty else { return }
            result += titledWord(shouting ? word.localizedLowercase : word, isFirst: isFirstWord)
            isFirstWord = false
            word = ""
        }
        for character in text {
            if character.isLetter || character.isNumber || character == "'" || character == "’" {
                word.append(character)
            } else {
                flush()
                result.append(character)
            }
        }
        flush()
        return result
    }

    /// Written in capitals throughout, with at least one capitalised word too
    /// long to be an acronym: "ACME ENERGY LTD", but not "BT" or "VAT".
    private static func isShouting(_ text: String) -> Bool {
        guard !text.contains(where: \.isLowercase) else { return false }
        return text.split(whereSeparator: { !$0.isLetter }).contains { $0.count > 3 }
    }

    private static func titledWord(_ word: String, isFirst: Bool) -> String {
        let lowered = word.localizedLowercase
        if !isFirst, minorWords.contains(lowered) { return lowered }
        let letters = word.filter(\.isLetter)
        let hasUpper = letters.contains(where: \.isUppercase)
        let hasLower = letters.contains(where: \.isLowercase)
        if hasUpper && hasLower { return word }  // iPhone, eBay, McDonald
        if hasUpper && letters.count <= 3 { return word }  // VAT, BT, PDF
        return capitalized(lowered)
    }

    private static let minorWords: Set<String> = [
        "a", "an", "and", "as", "at", "by", "for", "in", "of", "on", "or", "the", "to",
    ]

    private static func capitalized(_ word: String) -> String {
        guard let first = word.first else { return word }
        return first.uppercased() + String(word.dropFirst()).localizedLowercase
    }

    /// Split into words on any non-alphanumeric character and at camelCase
    /// boundaries, including the end of an acronym ("XMLFile" → "XML", "File").
    private static func words(in text: String) -> [String] {
        var words: [String] = []
        var current = ""
        let chars = Array(text)
        func flush() {
            if !current.isEmpty { words.append(current) }
            current = ""
        }
        for (index, ch) in chars.enumerated() {
            guard ch.isLetter || ch.isNumber else {
                flush()
                continue
            }
            if let last = current.last {
                let camelBoundary = last.isLowercase && ch.isUppercase
                let acronymEnd =
                    last.isUppercase && ch.isUppercase
                    && index + 1 < chars.count && chars[index + 1].isLowercase
                if camelBoundary || acronymEnd { flush() }
            }
            current.append(ch)
        }
        flush()
        return words
    }
}

/// How Remove Characters chooses what to drop.
public enum RemoveMode: Sendable, Equatable, Codable {
    /// Remove `length` characters starting at `location` (0-based).
    case range(location: Int, length: Int)
    /// Remove `count` characters from the end.
    case fromEnd(count: Int)
}

/// Where Insert Characters puts the text.
public enum InsertMode: Sendable, Equatable, Codable {
    case atIndex(Int)
    case fromEnd
}

/// Sort order for Sequence numbering. `custom` keeps the table's own order.
public enum SequenceSort: String, Sendable, CaseIterable, Codable {
    case custom
    case alphabetical
    case fileDate
    case exifDate
}

/// Where the sequence name sits relative to the index digits.
public enum NamePosition: String, Sendable, CaseIterable, Codable {
    case before
    case after
}

public struct SequenceConfig: Sendable, Equatable, Codable {
    public var name: String
    public var namePosition: NamePosition
    public var placement: Placement
    public var digits: Int
    public var start: Int
    public var sort: SequenceSort
    public var ascending: Bool

    public init(
        name: String = "", namePosition: NamePosition = .before, placement: Placement = .replaceAll,
        digits: Int = 3, start: Int = 1, sort: SequenceSort = .custom, ascending: Bool = true
    ) {
        self.name = name
        self.namePosition = namePosition
        self.placement = placement
        self.digits = digits
        self.start = start
        self.sort = sort
        self.ascending = ascending
    }
}

/// Which date a Date rename stamps on.
public enum DateSource: Sendable, Equatable, Codable {
    case custom(Date)
    case fileCreated
    case exif
}

/// Six presets, or a custom Unicode (UTS#35) pattern typed by the user.
public enum DateFormatChoice: Sendable, Equatable, Codable {
    case preset(DatePreset)
    case custom(String)
}

public enum DatePreset: String, Sendable, CaseIterable, Codable {
    case isoDash = "yyyy-MM-dd"
    case usSlash = "MM-dd-yyyy"
    case euDash = "dd-MM-yyyy"
    case compact = "yyyyMMdd"
    case underscored = "yyyy_MM_dd"
    case longText = "MMM d, yyyy"
}

public struct DateConfig: Sendable, Equatable, Codable {
    public var source: DateSource
    public var format: DateFormatChoice
    public var placement: Placement

    public init(
        source: DateSource = .fileCreated,
        format: DateFormatChoice = .preset(.isoDash),
        placement: Placement = .prepend
    ) {
        self.source = source
        self.format = format
        self.placement = placement
    }
}

/// Tidy-up toggles for the Clean Up function, applied in a fixed order: remove
/// characters that are unsafe in a file name, collapse runs of whitespace,
/// replace spaces, then strip accents.
public struct CleanUpConfig: Sendable, Equatable, Codable {
    public var collapseWhitespace: Bool
    public var replaceSpaces: Bool
    public var spaceReplacement: String
    public var removeDiacritics: Bool
    public var removeIllegal: Bool

    public init(
        collapseWhitespace: Bool = true, replaceSpaces: Bool = true,
        spaceReplacement: String = "_", removeDiacritics: Bool = false,
        removeIllegal: Bool = true
    ) {
        self.collapseWhitespace = collapseWhitespace
        self.replaceSpaces = replaceSpaces
        self.spaceReplacement = spaceReplacement
        self.removeDiacritics = removeDiacritics
        self.removeIllegal = removeIllegal
    }
}

/// Smart Name: a template filled from what reading the file found. Tokens are
/// `{date}` (the document's date, or the file's when it states none),
/// `{title}`, `{from}` (who sent or issued it), `{type}` (Bill, Statement…)
/// and `{name}` (the current name).
public struct SmartNameConfig: Sendable, Equatable, Codable {
    public var template: String
    public var dateFormat: DateFormatChoice
    /// The case `{title}`, `{from}` and `{type}` are put in; nil keeps them as the
    /// document writes them. The template's own text, the date and `{name}`
    /// are never re-cased.
    public var textCase: TextCase?

    public init(
        template: String = "{date} - {title}", dateFormat: DateFormatChoice = .preset(.compact),
        textCase: TextCase? = .title
    ) {
        self.template = template
        self.dateFormat = dateFormat
        self.textCase = textCase
    }
}

/// The rename behaviours, one case each. Adding a behaviour is a new case and
/// its arm in `proposedBaseName` — never a flag threaded through the others.
public enum RenameFunction: Sendable, Equatable, Codable {
    case prepend(text: String)
    case append(text: String)
    case replaceFirst(find: String, with: String)
    case replaceLast(find: String, with: String)
    case replaceAll(find: String, with: String)
    case wildcard(find: String, with: String)
    case regex(pattern: String, template: String)
    case removeCharacters(RemoveMode)
    case insertCharacters(text: String, mode: InsertMode, padToLength: Int?)
    case changeCase(TextCase)
    case sequence(SequenceConfig)
    case date(DateConfig)
    case cleanUp(CleanUpConfig)
    case smartName(SmartNameConfig)

    /// Whether this function must keep the file extension intact even when Hide
    /// Extensions is off. The word-splitting Change Case styles do — otherwise
    /// they would fold the extension into the name — so the engine always
    /// splits the extension off before applying them. Smart Name builds a whole
    /// new name, which would otherwise drop the extension.
    public var preservesExtension: Bool {
        switch self {
        case let .changeCase(textCase): return textCase.operatesOnWords
        case .smartName: return true
        default: return false
        }
    }

    /// What this function needs to know about each file besides its name: the
    /// dates a Date stamp or a sorted Sequence takes from it, or what Smart
    /// Name read. The engine reads nothing else, and nothing for the rest.
    public var metadataFields: MetadataFields {
        switch self {
        case let .date(config):
            switch config.source {
            case .custom: return []
            case .fileCreated: return .fileDates
            case .exif: return .exifDate
            }
        case let .sequence(config):
            switch config.sort {
            case .custom, .alphabetical: return []
            case .fileDate: return .fileDates
            case .exifDate: return .exifDate
            }
        case .smartName: return .document
        default: return []
        }
    }

    /// Whether this function names a file from what reading its contents
    /// found: Smart Name, which needs the file read before it can say anything.
    public var readsDocument: Bool { metadataFields.contains(.document) }

    /// Whether this function puts the files in an order of its own, so the
    /// table's order (dragging rows) doesn't decide anything: a sorted Sequence.
    public var reordersItems: Bool {
        switch self {
        case let .sequence(config): return config.sort != .custom
        default: return false
        }
    }

    /// Whether a "/" in the name this function proposes means a folder to file
    /// the file into, rather than a mistake: a Smart Name template that has
    /// one ("{from}/{date} - {title}"). Values read from a document never do;
    /// `fileSafe` turns their "/" into "-".
    public var makesFolders: Bool {
        switch self {
        case let .smartName(config): return config.template.contains("/")
        default: return false
        }
    }

    /// Whether this function can't say anything yet about a file with this
    /// metadata, so the row must wait rather than be renamed without it:
    /// Smart Name before the file has been read.
    func isWaiting(for metadata: FileMetadata) -> Bool {
        readsDocument && metadata.document == nil
    }

    /// The proposed name for the working string `base` (the name without its
    /// extension when Hide Extensions is on, otherwise the whole name).
    /// Returns `nil` to skip the row — no match, or an out-of-range index — and
    /// throws the issue when no name can be made at all.
    public func proposedBaseName(
        for base: String, context: ItemContext
    ) throws(RenameIssue) -> String? {
        switch self {
        case let .prepend(text):
            return text + base

        case let .append(text):
            return base + text

        case let .replaceFirst(find, with):
            return TextMatching.replaceLiteral(
                in: base, find: find, with: with, occurrences: .first,
                ignoreCase: context.options.ignoreCase)

        case let .replaceLast(find, with):
            return TextMatching.replaceLiteral(
                in: base, find: find, with: with, occurrences: .last,
                ignoreCase: context.options.ignoreCase)

        case let .replaceAll(find, with):
            return TextMatching.replaceLiteral(
                in: base, find: find, with: with, occurrences: .all,
                ignoreCase: context.options.ignoreCase)

        case let .wildcard(find, with):
            return try TextMatching.replaceWildcard(
                in: base, pattern: find, with: with, ignoreCase: context.options.ignoreCase,
                allowance: context.allowance)

        case let .regex(pattern, template):
            return try TextMatching.replaceRegex(
                in: base, pattern: pattern, template: template,
                ignoreCase: context.options.ignoreCase, allowance: context.allowance)

        case let .removeCharacters(mode):
            return removeCharacters(from: base, mode: mode)

        case let .insertCharacters(text, mode, pad):
            return insertCharacters(into: base, text: text, mode: mode, padToLength: pad)

        case let .changeCase(textCase):
            return textCase.apply(to: base)

        case let .cleanUp(config):
            return Self.cleanUp(base, config: config)

        case let .sequence(config):
            return sequenceName(base: base, config: config, index: context.index)

        case let .date(config):
            return dateName(base: base, config: config, metadata: context.metadata)

        case let .smartName(config):
            return smartName(base: base, config: config, metadata: context.metadata)
        }
    }

    /// Order the items before numbering. Only a sorted Sequence reorders
    /// (`reordersItems`); everything else keeps the table's order.
    /// `metadata` gives each file's dates, read once for the whole plan.
    public func order(_ items: [FileItem], metadata: (FileItem) -> FileMetadata) -> [FileItem] {
        guard reordersItems, case let .sequence(config) = self else { return items }
        let sorted: [FileItem]
        switch config.sort {
        case .custom:
            return items  // Unreachable: `reordersItems` is false for .custom.
        case .alphabetical:
            sorted = items.sorted {
                $0.originalName.localizedStandardCompare($1.originalName) == .orderedAscending
            }
        case .fileDate, .exifDate:
            // Each file's date once, not on every comparison. Tie-break on name
            // so files sharing a date (or missing one) keep a stable,
            // run-to-run order rather than numbering arbitrarily.
            sorted = items.map { item in
                let dates = metadata(item)
                let date = config.sort == .fileDate ? dates.modificationDate : dates.exifDate
                return (item: item, key: date ?? .distantPast)
            }
            .sorted {
                ($0.key, $0.item.originalName) < ($1.key, $1.item.originalName)
            }
            .map(\.item)
        }
        return config.ascending ? sorted : sorted.reversed()
    }

    // MARK: - Clean Up

    /// Characters removed by Clean Up's "remove illegal" step: those unsafe in
    /// a file name on macOS or Windows, plus control characters.
    private static let illegalCharacters = CharacterSet(charactersIn: #"/\:*?"<>|"#)
        .union(.controlCharacters)

    /// May empty the name (a base of only illegal characters); the engine
    /// flags an emptied name as invalid, as it does for every function.
    private static func cleanUp(_ base: String, config: CleanUpConfig) -> String {
        let unwanted = config.removeIllegal ? illegalCharacters : CharacterSet()
        var result =
            config.collapseWhitespace
            ? collapsingWhitespace(base, removing: unwanted) : removing(unwanted, from: base)
        if config.replaceSpaces {
            result = result.replacingOccurrences(
                of: " ", with: removing(unwanted, from: config.spaceReplacement))
        }
        if config.removeDiacritics {
            result = result.folding(
                options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        }
        return result
    }

    // MARK: - Remove / Insert

    /// Longer than any file name (`RenameEngine` flags it), so padding stops here.
    private static let longestPadding = 1_000

    private func removeCharacters(from base: String, mode: RemoveMode) -> String? {
        let chars = Array(base)
        switch mode {
        case let .range(location, length):
            // A start beyond the name skips the row; an end beyond it clamps.
            // Clamp the count before adding so a huge `length` can't overflow.
            guard location >= 0, location < chars.count, length > 0 else { return nil }
            let end = location + min(length, chars.count - location)
            var result = chars
            result.removeSubrange(location..<end)
            return String(result)
        case let .fromEnd(count):
            guard count > 0 else { return base }
            guard count < chars.count else { return "" }
            return String(chars.dropLast(count))
        }
    }

    private func insertCharacters(
        into base: String, text: String, mode: InsertMode, padToLength: Int?
    ) -> String? {
        var chars = Array(base)
        let position: Int
        switch mode {
        case let .atIndex(index):
            // An index past the name skips the row (matches the original).
            guard index >= 0, index <= chars.count else { return nil }
            position = index
        case .fromEnd:
            position = chars.count
        }
        var insertion = Array(text)
        if let target = padToLength, !insertion.isEmpty {
            // Pad: repeat the text at the insertion point until the name is
            // `target` characters — "7" with "0" at index 0 to 3 is "007". A
            // name already that long is skipped, as the original does. Past
            // what any name can hold, more padding changes nothing but the
            // time: 10,000,000 took 0.6 s for one file, on every keystroke.
            let needed = min(target, Self.longestPadding) - chars.count
            guard needed > 0 else { return nil }
            let unit = insertion
            insertion = (0..<needed).map { unit[$0 % unit.count] }
        }
        chars.insert(contentsOf: insertion, at: position)
        return String(chars)
    }

    // MARK: - Sequence / Date

    private func sequenceName(base: String, config: SequenceConfig, index: Int) -> String? {
        // A number too big to count on from skips the row, as an index past the
        // end of a name does.
        let (number, isTooBig) = config.start.addingReportingOverflow(index)
        guard !isTooBig else { return nil }
        // Not `%03d`, which is for 32-bit numbers: 20261027001 came out as
        // -1213809479.
        let digits = String(number.magnitude)
        let zeros = String(repeating: "0", count: max(0, min(6, config.digits) - digits.count))
        let padded = (number < 0 ? "-" : "") + zeros + digits
        let token =
            config.namePosition == .before ? config.name + padded : padded + config.name
        switch config.placement {
        case .prepend: return token + base
        case .append: return base + token
        case .replaceAll: return token
        }
    }

    private func dateName(base: String, config: DateConfig, metadata: FileMetadata) -> String? {
        let date: Date?
        switch config.source {
        case let .custom(value): date = value
        case .fileCreated: date = metadata.creationDate
        case .exif: date = metadata.exifDate
        }
        // No date available (e.g. EXIF absent): skip the row.
        guard let date else { return nil }
        let stamp = DateStamp.string(from: date, pattern: config.format.pattern)
        guard !stamp.isEmpty else { return nil }
        switch config.placement {
        case .prepend: return stamp + base
        case .append: return base + stamp
        case .replaceAll: return stamp
        }
    }

    // MARK: - Smart Name

    /// Fill the template from the document's summary. A file not yet read (or
    /// that couldn't be) has no summary and is skipped until it has one.
    private func smartName(base: String, config: SmartNameConfig, metadata: FileMetadata) -> String? {
        guard let document = metadata.document else { return nil }
        // Literal text and filled tokens, in template order. Filled in one pass,
        // so a title that happens to contain "{name}" stays as written.
        var pieces: [(text: String, isLiteral: Bool)] = []
        var cursor = config.template.startIndex
        for match in config.template.matches(of: Self.smartNameToken) {
            pieces.append((String(config.template[cursor..<match.range.lowerBound]), true))
            cursor = match.range.upperBound
            let value: String
            switch match.output.1 {
            case "date":
                // No date to stamp (the summarizer falls back to the file's own).
                guard let date = document.date else { return nil }
                value = DateStamp.string(from: date, pattern: config.dateFormat.pattern)
            case "title": value = Self.fileSafe(config.recased(document.title))
            case "from": value = Self.fileSafe(config.recased(document.from ?? ""))
            case "type": value = Self.fileSafe(config.recased(document.type ?? ""))
            default: value = base
            }
            pieces.append((value, false))
        }
        pieces.append((String(config.template[cursor...]), true))
        // A token with nothing to say (no sender or type found) takes its separator
        // along — the one before it, or after it when it leads — so
        // "{date} - {from} - {title}" never leaves " -  - ". Only that
        // literal is touched; the values keep their own punctuation.
        for index in pieces.indices where !pieces[index].isLiteral && pieces[index].text.isEmpty {
            if pieces[..<index].contains(where: { !$0.text.isEmpty }) {
                pieces[index - 1].text = String(
                    pieces[index - 1].text.reversed().drop(while: Self.isSeparator).reversed())
            } else if index + 1 < pieces.count {
                pieces[index + 1].text = String(pieces[index + 1].text.drop(while: Self.isSeparator))
            }
        }
        return pieces.map(\.text).joined()
    }

    /// A "/" counts, so "{from}/{title}" with no sender files nowhere rather
    /// than into a folder with no name.
    private static func isSeparator(_ character: Character) -> Bool {
        " -_.,/".contains(character)
    }

    /// Compiled once. `Regex` isn't `Sendable`, but matching against it is
    /// read-only and reentrant, so sharing these across threads is safe.
    nonisolated(unsafe) private static let smartNameToken = /\{(date|title|name|from|type)\}/
    nonisolated(unsafe) private static let pathSeparator = /[\/:]/

    /// Characters a document's text can hold that don't show: controls, and the
    /// marks that turn the direction of text round, with which a name can be
    /// made to look like another ("Bill\u{202E}fdp.exe" shows as "Billexe.pdf").
    /// The two joiners stay: emoji such as 👨‍👩‍👧, and Persian, are spelled with them.
    private static let unseenCharacters = CharacterSet.controlCharacters
        .subtracting(CharacterSet(charactersIn: "\u{200C}\u{200D}"))

    /// Text from the document as it can sit in a file name: "/" and ":" (a
    /// path separator, and Finder's display of one) become "-", whitespace runs
    /// one space, and characters that don't show are dropped.
    static func fileSafe(_ text: String) -> String {
        collapsingWhitespace(text.replacing(pathSeparator, with: "-"), removing: unseenCharacters)
    }

    /// `text` without the `unwanted` characters, and its whitespace collapsed:
    /// before they go, as a tab or a line break is a space as well as a
    /// character to remove, and again after, for the gap one leaves ("Report :
    /// final" has two spaces without its ":"). Shared by Clean Up and Smart Name.
    private static func collapsingWhitespace(_ text: String, removing unwanted: CharacterSet) -> String {
        let collapsed = collapsingWhitespace(text)
        let kept = removing(unwanted, from: collapsed)
        return kept == collapsed ? kept : collapsingWhitespace(kept)
    }

    /// Runs of whitespace as one space, trimmed at both ends. Split and joined,
    /// not a `Regex`, which took 16 µs a name to this one's 6.
    private static func collapsingWhitespace(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    private static func removing(_ unwanted: CharacterSet, from text: String) -> String {
        text.components(separatedBy: unwanted).joined()
    }
}

extension SmartNameConfig {
    /// Text the model found, in the chosen case.
    func recased(_ text: String) -> String {
        textCase.map { $0.apply(to: text) } ?? text
    }
}

extension DateFormatChoice {
    /// The Unicode (UTS#35) pattern this choice formats with.
    var pattern: String {
        switch self {
        case let .preset(preset): return preset.rawValue
        case let .custom(custom): return custom
        }
    }
}
