//
//  MMSAttachmentTests.swift
//  PairfoilTests
//
//  Sending pictures and files, and texting several people at once.
//

import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Pairfoil

struct MMSAttachmentTests {
    /// A picture of `width` x `height` filled with noise, which compresses
    /// badly, so it stands for a real photo's size.
    private func noisyImage(width: Int, height: Int, as type: UTType = .png) -> Data {
        var generator = SystemRandomNumberGenerator()
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for index in stride(from: 0, to: pixels.count, by: 4) {
            pixels[index] = UInt8.random(in: 0...255, using: &generator)
            pixels[index + 1] = UInt8.random(in: 0...255, using: &generator)
            pixels[index + 2] = UInt8(index / 4 % 256)
        }
        let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let image = context.makeImage()!
        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        return output as Data
    }

    private func file(_ name: String, _ mime: String, bytes: Int) -> OutgoingAttachment {
        OutgoingAttachment(fileName: name, mimeType: mime, data: Data(repeating: 7, count: bytes))
    }

    // MARK: - Packets

    @Test func oneAttachmentMakesAnMMSRequest() throws {
        let photo = OutgoingAttachment(fileName: "photo.jpg", mimeType: "image/jpeg", data: Data([1, 2, 3, 4]))
        let body = MMSAttachments.requestBody(text: "Look", addresses: ["+15551234567"], subId: 3, attachments: [photo])

        #expect(body["version"] as? Int == 2)
        #expect(body["messageBody"] as? String == "Look")
        #expect(body["subID"] as? Int64 == 3)
        #expect((body["addresses"] as? [[String: String]]) == [["address": "+15551234567"]])
        let attachments = try #require(body["attachments"] as? [[String: String]])
        #expect(attachments.count == 1)
        #expect(attachments[0]["fileName"] == "photo.jpg")
        #expect(attachments[0]["mimeType"] == "image/jpeg")
        #expect(attachments[0]["base64EncodedFile"].flatMap { Data(base64Encoded: $0) } == Data([1, 2, 3, 4]))
        // It must survive being written as the packet's JSON.
        #expect(JSONSerialization.isValidJSONObject(body))
    }

    @Test func severalAttachmentsKeepTheirOrder() throws {
        let files = [file("a.png", "image/png", bytes: 10), file("notes.pdf", "application/pdf", bytes: 20),
                     file("c.gif", "image/gif", bytes: 30)]
        let body = MMSAttachments.requestBody(text: "", addresses: ["+1"], subId: nil, attachments: files)
        let attachments = try #require(body["attachments"] as? [[String: String]])
        #expect(attachments.map { $0["fileName"] } == ["a.png", "notes.pdf", "c.gif"])
        #expect(attachments.map { $0["mimeType"] } == ["image/png", "application/pdf", "image/gif"])
        #expect(attachments.map { Data(base64Encoded: $0["base64EncodedFile"]!)!.count } == [10, 20, 30])
        // Only pictures: no empty text and no SIM, as desktop KDE Connect sends it.
        #expect(body["messageBody"] == nil)
        #expect(body["subID"] == nil)
    }

    @Test func aGroupMessageListsEveryone() throws {
        let body = MMSAttachments.requestBody(text: "Dinner at 8?", addresses: ["+1", "+2", "+3"], subId: nil)
        let addresses = try #require(body["addresses"] as? [[String: String]])
        #expect(addresses.map { $0["address"] } == ["+1", "+2", "+3"])
        #expect(body["attachments"] == nil)
        #expect(body["messageBody"] as? String == "Dinner at 8?")
    }

    @Test func attachmentsAreNamedAndTypedByTheirFile() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Trip.jpeg")
        try Data([9, 9]).write(to: url)
        let attachment = try OutgoingAttachment(contentsOf: url)
        #expect(attachment.fileName == "Trip.jpeg")
        #expect(attachment.mimeType == "image/jpeg")
        #expect(attachment.isImage)

        let other = directory.appendingPathComponent("data.unknownextension")
        try Data([1]).write(to: other)
        #expect(try OutgoingAttachment(contentsOf: other).mimeType == "application/octet-stream")
    }

    // MARK: - Fitting under the limit

    @Test func smallPicturesGoAsTheyAre() throws {
        let png = noisyImage(width: 64, height: 48)
        let picture = OutgoingAttachment(fileName: "small.png", mimeType: "image/png", data: png)
        #expect(try MMSAttachments.fitted([picture]) == [picture])
    }

    @Test func aLargePhotoIsShrunkUnderTheLimit() throws {
        let png = noisyImage(width: 3000, height: 2000)
        #expect(png.count > MMSAttachments.messageByteLimit)
        let photo = OutgoingAttachment(fileName: "IMG_0042.png", mimeType: "image/png", data: png)

        let fitted = try MMSAttachments.fitted([photo], text: "Here it is")
        #expect(fitted.count == 1)
        #expect(fitted[0].id == photo.id)
        #expect(fitted[0].mimeType == "image/jpeg")
        #expect(fitted[0].fileName == "IMG_0042.jpg")
        #expect(fitted[0].data.count + "Here it is".utf8.count <= MMSAttachments.messageByteLimit)
        let size = try #require(MMSAttachments.pixelSize(of: fitted[0].data))
        #expect(max(size.width, size.height) <= CGFloat(MMSAttachments.maxImagePixels))
        // Shrunk, not squashed.
        #expect(abs(size.width / size.height - 1.5) < 0.01)
    }

    @Test func picturesShareWhatIsLeft() throws {
        let photos = (0..<3).map { OutgoingAttachment(fileName: "p\($0).png", mimeType: "image/png",
                                                      data: noisyImage(width: 1200, height: 900)) }
        let pdf = file("plan.pdf", "application/pdf", bytes: 100_000)
        let fitted = try MMSAttachments.fitted(photos + [pdf])
        let total = fitted.reduce(0) { $0 + $1.data.count }
        #expect(total <= MMSAttachments.messageByteLimit)
        // The file that isn't a picture goes untouched.
        #expect(fitted.last == pdf)
        #expect(fitted.dropLast().allSatisfy { $0.data.count <= (MMSAttachments.messageByteLimit - 100_000) / 3 })
    }

    @Test func picturesPhonesCantShowAreSentAsJPEG() throws {
        let tiff = noisyImage(width: 80, height: 60, as: .tiff)
        let picture = OutgoingAttachment(fileName: "scan.tiff", mimeType: "image/tiff", data: tiff)
        let fitted = try MMSAttachments.fitted([picture])
        #expect(fitted[0].mimeType == "image/jpeg")
        #expect(fitted[0].fileName == "scan.jpg")
    }

    @Test func picturesTallerThanTheLimitAreShrunkEvenWhenSmallInBytes() throws {
        // A plain picture compresses to almost nothing but is still huge.
        let png = noisyImage(width: 3000, height: 10)
        let picture = OutgoingAttachment(fileName: "strip.png", mimeType: "image/png", data: png)
        let fitted = try MMSAttachments.fitted([picture])
        let size = try #require(MMSAttachments.pixelSize(of: fitted[0].data))
        #expect(size.width <= CGFloat(MMSAttachments.maxImagePixels))
    }

    @Test func filesThatCantShrinkAreRefusedOverTheLimit() {
        let video = file("clip.mp4", "video/mp4", bytes: MMSAttachments.messageByteLimit + 1)
        #expect(throws: MMSAttachments.FitError.tooLarge) { try MMSAttachments.fitted([video]) }
        let justUnder = file("clip.mp4", "video/mp4", bytes: MMSAttachments.messageByteLimit - 10)
        #expect(throws: MMSAttachments.FitError.tooLarge) { try MMSAttachments.fitted([justUnder], text: String(repeating: "a", count: 11)) }
    }

    @Test func somethingThatIsntReallyAPictureIsReported() {
        let broken = file("broken.heic", "image/heic", bytes: 100)
        #expect(throws: MMSAttachments.FitError.unreadableImage("broken.heic")) { try MMSAttachments.fitted([broken]) }
    }

    @Test func downscalingKeepsToTheBytesAndPixelsAsked() throws {
        let png = noisyImage(width: 1600, height: 1200)
        let jpeg = try #require(MMSAttachments.downscaledJPEG(png, maxBytes: 150_000, maxPixels: 1024))
        #expect(jpeg.count <= 150_000)
        let size = try #require(MMSAttachments.pixelSize(of: jpeg))
        #expect(max(size.width, size.height) <= 1024)
        // Nothing fits in nothing.
        #expect(MMSAttachments.downscaledJPEG(png, maxBytes: 0) == nil)
        #expect(MMSAttachments.downscaledJPEG(Data([1, 2, 3]), maxBytes: 1000) == nil)
    }

    @Test func jpegNamesKeepTheirBase() {
        #expect(MMSAttachments.jpegName("IMG_0042.HEIC") == "IMG_0042.jpg")
        #expect(MMSAttachments.jpegName("photo") == "photo.jpg")
    }

    // MARK: - The copy shown while sending

    @Test func theSendingCopyShowsItsPictures() throws {
        let photo = OutgoingAttachment(fileName: "a.png", mimeType: "image/png", data: noisyImage(width: 900, height: 600))
        let pdf = file("b.pdf", "application/pdf", bytes: 10)
        let message = SMSMessage.sending("", to: ["+1", "+2"], threadId: 9, subId: 4, attachments: [photo, pdf])
        #expect(message.isOutgoing && !message.isFailed)
        #expect(message.assignedId?.hasPrefix("local-") == true)
        #expect(message.subId == 4)
        #expect(message.attachments.count == 2)
        #expect(message.attachments.allSatisfy { $0.partId < 0 })
        let thumbnail = try #require(message.attachments[0].encodedThumbnail.flatMap { Data(base64Encoded: $0) })
        let size = try #require(MMSAttachments.pixelSize(of: thumbnail))
        #expect(max(size.width, size.height) <= 400)
        #expect(message.attachments[1].encodedThumbnail == nil)
        #expect(message.attachments[1].mimeType == "application/pdf")
    }

    @Test func aFailedMMSIsRetriedOnlyWhileItsFilesAreHeld() {
        var failed = SMSMessage.sending("", to: ["+1"], threadId: 9,
                                        attachments: [file("a.pdf", "application/pdf", bytes: 1)])
        failed = SMSMessage(body: failed.body, addresses: failed.addresses, date: failed.date, type: 5, threadId: 9,
                            read: true, attachments: failed.attachments, assignedId: failed.assignedId)
        #expect(!SMSPlugin.canRetry(failed))
        #expect(SMSPlugin.canRetry(failed, hasFiles: true))
    }

    // MARK: - Groups

    @Test func groupConversationsAreFoundByEveryone() {
        let group = SMSConversation(threadId: 1, addresses: ["+33 6 12 34 56 78", "+33698765432"])
        let withMe = SMSConversation(threadId: 2, addresses: ["+33612345678", "+33698765432", "+33611111111"])
        let pair = ["+33612345678", "+33698765432"]
        let single = SMSConversation(threadId: 3, addresses: ["+33612345678"])

        #expect(group.isWith(["06 12 34 56 78", "+33698765432"]))
        #expect(group.isWith(["+33698765432", "+33612345678"]))
        // A group can also list this phone's own number, but any other
        // extra address is a third person.
        #expect(withMe.isWith(pair, ownNumber: "06 11 11 11 11"))
        #expect(!withMe.isWith(pair))
        #expect(!withMe.isWith(pair, ownNumber: "+33622222222"))
        // One person is never a group they're in.
        #expect(!group.isWith(["+33612345678"]))
        #expect(single.isWith(["+33612345678"]))
        #expect(!single.isWith(["+33612345678", "+33698765432"]))
        #expect(!group.isWith([]))
        // The same person twice is one person.
        #expect(single.isWith(["+33612345678", "06 12 34 56 78"]))
    }

    private func thread(_ id: Int64, _ addresses: String..., from sender: String? = nil) -> SMSConversation {
        SMSConversation(threadId: id, addresses: addresses, messages: sender.map {
            [SMSMessage(body: "Hi", addresses: [$0], date: .now, type: 1, threadId: id, read: true)]
        } ?? [])
    }

    private var pair: [String] { ["+15550000001", "+15550000002"] }

    @Test func aTextToTwoPeopleNeverGoesToAGroupWithAThird() {
        let three = thread(1, "+15550000001", "+15550000002", "+15550000003")
        // Alone, nothing says whose the third number is.
        #expect(SMSConversation.thread(with: pair, in: [three]) == nil)
        // The thread with just them wins wherever it is in the list.
        let two = thread(2, "+15550000002", "(555) 000-0001")
        #expect(SMSConversation.thread(with: pair, in: [three, two])?.threadId == 2)
        // A third person who isn't in the other group isn't this phone.
        let other = thread(3, "+15550000004", "+15550000005")
        #expect(SMSConversation.thread(with: pair, in: [three, other]) == nil)
        #expect(SMSConversation.thread(with: [], in: [three, two]) == nil)
        #expect(SMSConversation.thread(with: ["+15550000001"], in: [two, three]) == nil)
    }

    @Test func aGroupListingThisPhonesNumberIsFound() {
        let group = thread(1, "+15550000001", "+15550000002", "+15550000009")
        let other = thread(2, "+15550000003", "+15550000009", "+15550000004")
        #expect(SMSConversation.ownNumber(in: [group, other]) == "+15550000009")
        #expect(SMSConversation.thread(with: pair, in: [group, other])?.threadId == 1)

        // Someone in every group who has written, or has a thread of their
        // own, is a person.
        #expect(SMSConversation.thread(with: pair, in: [group, other, thread(3, "+15550000009")]) == nil)
        let wrote = thread(2, "+15550000003", "+15550000009", from: "+15550000009")
        #expect(SMSConversation.thread(with: pair, in: [group, wrote]) == nil)
        // Two numbers in every group: either could be a friend.
        let friends = thread(2, "+15550000001", "+15550000009", "+15550000004")
        #expect(SMSConversation.ownNumber(in: [group, friends]) == nil)
    }

    @Test func anRCSChatIsNeverPickedForAText() {
        var chat = thread(-5, "+15550000001")
        chat.rcsTitle = "+1 555 000 0001"
        #expect(SMSConversation.thread(with: ["+15550000001"], in: [chat]) == nil)
        #expect(SMSConversation.thread(with: ["+15550000001"], in: [chat, thread(7, "+15550000001")])?.threadId == 7)
    }
}
