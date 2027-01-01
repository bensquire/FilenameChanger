import Foundation
import Synchronization

/// How long a plan may spend on slow patterns, shared by all its rows. Some
/// patterns try every way of splitting a name: `(a+)+b` against 28 a's took
/// 16 s, on the main thread, and twice as long for each letter more. Time a
/// slow match takes comes out of this. Once it has run out a match is stopped
/// as soon as it shows itself to be slow, and once as much again has gone that
/// way no more are started, so a list of any length is planned within half a
/// second.
public final class MatchingAllowance: Sendable {
    /// How long a match may take before it counts as slow. An ordinary one is
    /// over in a few microseconds.
    static let patience = Duration.milliseconds(1)

    private let total: Duration
    private let spent = Mutex(Duration.zero)

    public init(_ total: Duration = .milliseconds(200)) {
        self.total = total
    }

    /// Take `time` from what is left; false when that is all of it.
    func spend(_ time: Duration) -> Bool {
        spent.withLock { spent in
            spent += time
            return spent < total
        }
    }

    /// Spent twice over: matches aren't worth starting.
    var isOverdrawn: Bool { spent.withLock { $0 > total * 2 } }
}

/// Literal, wildcard and regular-expression matching for the replace
/// functions. Each returns `nil` when there is no match, so the engine can
/// skip the row rather than rename it to itself.
///
/// Replacement uses `NSRegularExpression`: it is the Foundation API built for
/// first-match range replacement and `$1` template back-references, which the
/// `Regex` value type does not express directly.
enum TextMatching {
    enum Occurrences {
        case first
        case last
        case all
    }

    static func replaceLiteral(
        in base: String, find: String, with replacement: String,
        occurrences: Occurrences, ignoreCase: Bool
    ) -> String? {
        guard !find.isEmpty else { return nil }
        var options: String.CompareOptions = []
        if ignoreCase { options.insert(.caseInsensitive) }

        switch occurrences {
        case .first:
            guard let range = base.range(of: find, options: options) else { return nil }
            return base.replacingCharacters(in: range, with: replacement)
        case .last:
            guard let range = base.range(of: find, options: options.union(.backwards))
            else { return nil }
            return base.replacingCharacters(in: range, with: replacement)
        case .all:
            guard base.range(of: find, options: options) != nil else { return nil }
            return base.replacingOccurrences(of: find, with: replacement, options: options)
        }
    }

    static func replaceWildcard(
        in base: String, pattern: String, with replacement: String, ignoreCase: Bool,
        allowance: MatchingAllowance
    ) throws(RenameIssue) -> String? {
        guard !pattern.isEmpty else { return nil }
        let regexPattern = wildcardToRegex(pattern)
        // The replacement is literal here (wildcards have no capture groups),
        // so escape any `$` so it is not read as a back-reference.
        let template = NSRegularExpression.escapedTemplate(for: replacement)
        return try replaceFirstMatch(
            in: base, pattern: regexPattern, template: template, ignoreCase: ignoreCase,
            allowance: allowance)
    }

    static func replaceRegex(
        in base: String, pattern: String, template: String, ignoreCase: Bool,
        allowance: MatchingAllowance
    ) throws(RenameIssue) -> String? {
        guard !pattern.isEmpty else { return nil }
        return try replaceFirstMatch(
            in: base, pattern: pattern, template: template, ignoreCase: ignoreCase, allowance: allowance)
    }

    // MARK: - Private

    /// Translate `*` (any run) and `?` (one character, as a reader counts them:
    /// `\X` takes an emoji or a letter with its accent whole, where `.` takes a
    /// part of it) to a regex, escaping every other metacharacter so it matches
    /// literally.
    private static func wildcardToRegex(_ pattern: String) -> String {
        var out = ""
        for ch in pattern {
            switch ch {
            case "*": out += ".*"
            case "?": out += #"\X"#
            default: out += NSRegularExpression.escapedPattern(for: String(ch))
            }
        }
        return out
    }

    /// Compiled patterns, keyed by options and pattern. A plan runs the same
    /// pattern for every row on every keystroke, so compile each one once.
    /// `NSCache` is thread-safe and `NSRegularExpression` immutable, so
    /// sharing them across threads is safe.
    nonisolated(unsafe) private static let compiled = NSCache<NSString, NSRegularExpression>()

    private static func compiledRegex(
        _ pattern: String, options: NSRegularExpression.Options
    ) -> NSRegularExpression? {
        let key = "\(options.rawValue)|\(pattern)" as NSString
        if let cached = compiled.object(forKey: key) { return cached }
        // An invalid pattern matches nothing: skip the row rather than throw.
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
            return nil
        }
        compiled.setObject(regex, forKey: key)
        return regex
    }

    private static func replaceFirstMatch(
        in base: String, pattern: String, template: String, ignoreCase: Bool,
        allowance: MatchingAllowance
    ) throws(RenameIssue) -> String? {
        var options: NSRegularExpression.Options = []
        if ignoreCase { options.insert(.caseInsensitive) }
        // An "é" typed is one character and one in a file's name may be two, an
        // "e" and an accent, which a regex takes for something else. Composed,
        // both are one.
        let base = base.composed
        guard let regex = compiledRegex(pattern.composed, options: options) else { return nil }
        let ns = base as NSString
        guard let match = try firstMatch(of: regex, in: base, allowance: allowance) else { return nil }
        let replacement = regex.replacementString(for: match, in: base, offset: 0, template: template)
        return ns.replacingCharacters(in: match.range, with: replacement)
    }
}

extension TextMatching {
    /// `NSRegularExpression.firstMatch`, but stopped when the allowance runs
    /// out. `reportProgress` calls back at each place in the text a match is
    /// tried from, and about every 0.2 ms within one (measured, macOS 27.0.1).
    /// /documentation/foundation/nsregularexpression/matchingoptions/reportprogress
    private static func firstMatch(
        of regex: NSRegularExpression, in text: String, allowance: MatchingAllowance
    ) throws(RenameIssue) -> NSTextCheckingResult? {
        if allowance.isOverdrawn { throw .tooSlow }
        var match: NSTextCheckingResult?
        var wasStopped = false
        // The clock that stops while the Mac sleeps.
        let start = SuspendingClock.now
        var counted = Duration.zero
        let full = NSRange(location: 0, length: (text as NSString).length)
        regex.enumerateMatches(in: text, options: .reportProgress, range: full) { result, _, stop in
            if let result {
                match = result
                stop.pointee = true
                return
            }
            let taken = SuspendingClock.now - start
            guard taken > MatchingAllowance.patience else { return }
            if !allowance.spend(taken - counted) {
                wasStopped = true
                stop.pointee = true
            }
            counted = taken
        }
        if wasStopped { throw .tooSlow }
        return match
    }
}

extension String {
    /// With each letter and its accents as one character where there is one.
    /// Plain ASCII, which most names are, is that already.
    fileprivate var composed: String {
        utf8.allSatisfy { $0 < 0x80 } ? self : precomposedStringWithCanonicalMapping
    }
}

/// Formats a date for the Date rename. The POSIX locale keeps a given pattern's
/// text stable regardless of the user's region (type a pattern for localized
/// month names). The local time zone is used so the stamp matches the calendar
/// day the user sees in Finder — a custom date picked as "Jan 1", a file's
/// created/modified day, or a photo's EXIF capture day — rather than shifting
/// across midnight into UTC. (`SystemFileMetadataProvider` parses EXIF
/// wall-clock strings in the same local zone, so capture dates round-trip.)
enum DateStamp {
    /// One formatter per pattern, reused for every row rather than built per
    /// call. `DateFormatter` is thread-safe for formatting and `NSCache` for
    /// access, so sharing them is safe.
    nonisolated(unsafe) private static let formatters = NSCache<NSString, DateFormatter>()

    static func string(from date: Date, pattern: String) -> String {
        formatter(for: pattern).string(from: date)
    }

    private static func formatter(for pattern: String) -> DateFormatter {
        if let cached = formatters.object(forKey: pattern as NSString) { return cached }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        // Autoupdating, so a cached formatter follows a time-zone change.
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = pattern
        formatters.setObject(formatter, forKey: pattern as NSString)
        return formatter
    }
}
