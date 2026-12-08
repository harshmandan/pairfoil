//
//  OutgoingAttachment.swift
//  Pairfoil
//
//  A file going out with a text, which makes it an MMS, and fitting a
//  message's files under what a phone can send.
//

import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A file attached to a text being written.
nonisolated struct OutgoingAttachment: Identifiable, Sendable, Equatable {
    let id: UUID
    var fileName: String
    var mimeType: String
    var data: Data

    init(id: UUID = UUID(), fileName: String, mimeType: String, data: Data) {
        self.id = id
        self.fileName = fileName
        self.mimeType = mimeType
        self.data = data
    }

    var isImage: Bool { mimeType.hasPrefix("image/") }

    /// Reads a file to attach, named and typed by its extension.
    init(contentsOf url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let type = UTType(filenameExtension: url.pathExtension)
        self.init(fileName: url.lastPathComponent,
                  mimeType: type?.preferredMIMEType ?? "application/octet-stream", data: data)
    }

    /// An entry of a `kdeconnect.sms.request`'s `attachments`, as KDE
    /// Connect's Android app reads it (SMSHelper.jsonArrayToAttachmentsList).
    var packetEntry: [String: Any] {
        ["fileName": fileName, "base64EncodedFile": data.base64EncodedString(), "mimeType": mimeType]
    }
}

/// Fits a message's attachments under what a phone can send as one MMS.
nonisolated enum MMSAttachments {
    /// What a whole message may come to. Carriers cap an MMS at about 300 KB
    /// to 1 MB and a phone over its carrier's cap fails it with no reason
    /// given, so pictures are shrunk to fit 1 MB together, text included.
    /// Desktop KDE Connect refuses anything over 600 KB instead of shrinking.
    static let messageByteLimit = 1_000_000

    /// The longest side a sent picture keeps. Phones show MMS pictures
    /// small, and most carriers recompress anything larger.
    static let maxImagePixels = 2048

    /// Kinds a phone shows as they are; anything else (HEIC, TIFF, ...) is
    /// sent as a JPEG, since many Android phones and carriers can't show it.
    static let passThroughImageTypes: Set<String> = ["image/jpeg", "image/png", "image/gif"]

    enum FitError: Error, Equatable {
        /// Files that can't be shrunk already come to more than the limit.
        case tooLarge
        /// A picture that couldn't be read or shrunk enough.
        case unreadableImage(String)
    }

    /// The attachments as they'll be sent: pictures shrunk so everything,
    /// with `text`, comes to at most `limit` bytes; other files as they are.
    /// Pictures share what's left equally.
    static func fitted(_ attachments: [OutgoingAttachment], text: String = "",
                       limit: Int = messageByteLimit) throws(FitError) -> [OutgoingAttachment] {
        let fixedBytes = text.utf8.count + attachments.filter { !$0.isImage }.reduce(0) { $0 + $1.data.count }
        let imageCount = attachments.filter(\.isImage).count
        guard fixedBytes <= limit else { throw .tooLarge }
        guard imageCount > 0 else { return attachments }
        let budget = (limit - fixedBytes) / imageCount
        return try attachments.map { attachment throws(FitError) in
            guard attachment.isImage else { return attachment }
            if passThroughImageTypes.contains(attachment.mimeType), attachment.data.count <= budget,
               let size = pixelSize(of: attachment.data), max(size.width, size.height) <= CGFloat(maxImagePixels) {
                return attachment
            }
            guard let jpeg = downscaledJPEG(attachment.data, maxBytes: budget) else {
                throw .unreadableImage(attachment.fileName)
            }
            return OutgoingAttachment(id: attachment.id, fileName: jpegName(attachment.fileName),
                                      mimeType: "image/jpeg", data: jpeg)
        }
    }

    /// The picture as a JPEG of at most `maxBytes`, no more than `maxPixels`
    /// on its longer side and upright. Tries smaller sizes and lower quality
    /// in turn, keeping the largest picture that fits. Nil when it can't be
    /// read, or doesn't fit even small.
    static func downscaledJPEG(_ data: Data, maxBytes: Int, maxPixels: Int = maxImagePixels) -> Data? {
        guard maxBytes > 0, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let size = pixelSize(of: data) else { return nil }
        let longest = Int(max(size.width, size.height))
        guard longest > 0 else { return nil }
        var side = min(longest, maxPixels)
        // Down to 160 px, below which a photo is no use; a picture already
        // smaller than that is still tried once at its own size.
        while side >= min(160, longest) {
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: side,
                kCGImageSourceCreateThumbnailWithTransform: true,
            ] as CFDictionary) else { return nil }
            for quality in [0.85, 0.7, 0.55, 0.4] {
                if let jpeg = jpegData(image, quality: quality), jpeg.count <= maxBytes { return jpeg }
            }
            side = side * 3 / 4
        }
        return nil
    }

    /// A small preview of a picture, as the phone sends its own
    /// (`encoded_thumbnail`), for the copy shown while the text is sent.
    static func thumbnail(of data: Data, maxPixels: Int = 400) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                  kCGImageSourceCreateThumbnailWithTransform: true,
              ] as CFDictionary) else { return nil }
        return jpegData(image, quality: 0.7)
    }

    /// Width and height as shown, after the picture's own rotation.
    static func pixelSize(of data: Data) -> CGSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        // Orientations 5 to 8 turn the picture on its side.
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        return orientation >= 5 ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    private static func jpegData(_ image: CGImage, quality: Double) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    /// "IMG_0042.HEIC" becomes "IMG_0042.jpg".
    static func jpegName(_ fileName: String) -> String {
        let base = (fileName as NSString).deletingPathExtension
        return (base.isEmpty ? "image" : base) + ".jpg"
    }

    /// The `kdeconnect.sms.request` body KDE Connect's Android app reads
    /// (SMSPlugin.kt): every recipient in `addresses`, which makes a group
    /// message when there are several; the text, left out when there's none,
    /// as desktop KDE Connect does; the SIM; and the files, which make it an MMS.
    static func requestBody(text: String, addresses: [String], subId: Int64?,
                            attachments: [OutgoingAttachment] = []) -> [String: Any] {
        var body: [String: Any] = [
            "version": 2,
            "addresses": addresses.map { ["address": $0] },
        ]
        if !text.isEmpty { body["messageBody"] = text }
        if let subId { body["subID"] = subId }
        if !attachments.isEmpty { body["attachments"] = attachments.map(\.packetEntry) }
        return body
    }
}
