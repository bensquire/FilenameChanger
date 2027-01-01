import Foundation
import ImageIO
import Synchronization

/// The production `FileMetadataProvider`: file dates from the file system and
/// the capture date from a photo's EXIF, read through `ImageIO`.
public struct SystemFileMetadataProvider: FileMetadataProvider {
    private let exifDates = ExifDates()

    public init() {}

    public func metadata(for url: URL, reading fields: MetadataFields) -> FileMetadata {
        var metadata = FileMetadata()
        if fields.contains(.fileDates) {
            let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
            metadata.creationDate = values?.creationDate
            metadata.modificationDate = values?.contentModificationDate
        }
        if fields.contains(.exifDate) {
            metadata.exifDate = exifDates.date(for: url)
        }
        return metadata
    }

    /// Asks about the name itself: a link whose target has gone still has it,
    /// and `FileManager.fileExists` says it doesn't.
    public func fileExists(atPath path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    public func isFolder(atPath path: String) -> Bool {
        var isDirectory: ObjCBool = false
        // The shared manager is documented thread-safe for these queries.
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue
        else { return false }
        let target = URL(filePath: path).resolvingSymlinksInPath()
        return (try? target.resourceValues(forKeys: [.isPackageKey]))?.isPackage != true
    }
}

/// Photos' capture dates, each read once while the file stays as it is, as the
/// plan asks for them again on every keystroke: stamping 1,000 photos with
/// theirs plans in 225 ms the first time and 14 ms after (release build).
private final class ExifDates: Sendable {
    /// One file as it stood when it was read. Any change to it, its name and
    /// attributes included, moves the change time on.
    private struct Version: Hashable {
        let device: dev_t
        let file: ino_t
        let seconds: Int
        let nanoseconds: Int

        init?(_ url: URL) {
            var info = stat()
            guard stat(url.filePath, &info) == 0 else { return nil }
            device = info.st_dev
            file = info.st_ino
            seconds = info.st_ctimespec.tv_sec
            nanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    /// Nil for a file that was read and has no date.
    private let known = Mutex<[Version: Date?]>([:])

    func date(for url: URL) -> Date? {
        guard let version = Version(url) else { return nil }
        if let date = known.withLock({ $0[version] }) { return date }
        let date = Self.read(url)
        known.withLock { $0[version] = .some(date) }
        return date
    }

    private static func read(_ url: URL) -> Date? {
        // Only the properties are read, so ask ImageIO not to cache a decoded
        // image; caching is the default.
        // /documentation/imageio/kcgimagesourceshouldcache
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
            let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        else { return nil }
        // EXIF stores capture time as "yyyy:MM:dd HH:mm:ss" in local time.
        let original =
            exif[kCGImagePropertyExifDateTimeOriginal] as? String
            ?? exif[kCGImagePropertyExifDateTimeDigitized] as? String
        guard let original else { return nil }
        return exifFormatter.date(from: original)
    }

    private static let exifFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter
    }()
}
