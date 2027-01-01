import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import RenameKit

@Suite("Metadata: what is read from a file, and when")
struct SystemMetadataTests {
    private let provider = SystemFileMetadataProvider()

    @Test(
        "a step asks only for the dates it uses",
        arguments: [
            (RenameFunction.prepend(text: "x"), MetadataFields()),
            (.date(DateConfig(source: .custom(Date(timeIntervalSince1970: 0)))), MetadataFields()),
            (.date(DateConfig(source: .fileCreated)), .fileDates),
            (.date(DateConfig(source: .exif)), .exifDate),
            (.sequence(SequenceConfig(sort: .alphabetical)), MetadataFields()),
            (.sequence(SequenceConfig(sort: .fileDate)), .fileDates),
            (.sequence(SequenceConfig(sort: .exifDate)), .exifDate),
            (.smartName(SmartNameConfig()), .document),
        ])
    func fieldsPerStep(function: RenameFunction, fields: MetadataFields) {
        #expect(function.metadataFields == fields)
    }

    @Test("a photo's EXIF is left alone when only the file's dates are asked for")
    func fileDatesAlone() throws {
        let sandbox = try Sandbox()
        let photo = try writePhoto(takenAt: "2026:03:03 12:00:00", to: sandbox.url("photo.jpg"))

        let metadata = provider.metadata(for: photo, reading: .fileDates)

        #expect(metadata.creationDate != nil)
        #expect(metadata.exifDate == nil)
    }

    @Test("a photo's capture date is read, and read again once the photo changes")
    func captureDateFollowsTheFile() throws {
        // Arrange
        let sandbox = try Sandbox()
        let photo = try writePhoto(takenAt: "2026:03:03 12:00:00", to: sandbox.url("photo.jpg"))
        func stamp() -> String? {
            provider.metadata(for: photo, reading: .exifDate).exifDate
                .map { DateStamp.string(from: $0, pattern: "yyyy-MM-dd") }
        }

        // Act / Assert: twice as it is, the second from what was kept.
        #expect(stamp() == "2026-03-03")
        #expect(stamp() == "2026-03-03")
        try writePhoto(takenAt: "2025:12:25 12:00:00", to: photo)
        #expect(stamp() == "2025-12-25")
    }

    @Test("a file with no capture date has none, however often it is asked for")
    func noCaptureDate() throws {
        let sandbox = try Sandbox(["notes.txt"])
        for _ in 1...2 {
            let metadata = provider.metadata(for: sandbox.url("notes.txt"), reading: .exifDate)
            #expect(metadata.exifDate == nil)
        }
    }

    /// An 8 × 8 JPEG with that capture date.
    @discardableResult
    private func writePhoto(takenAt date: String, to url: URL) throws -> URL {
        let context = try #require(
            CGContext(
                data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try #require(context.makeImage())
        let destination = try #require(
            CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let exif = [kCGImagePropertyExifDateTimeOriginal: date]
        CGImageDestinationAddImage(
            destination, image, [kCGImagePropertyExifDictionary: exif] as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        return url
    }
}
