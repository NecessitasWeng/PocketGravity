import Foundation
import UIKit

/// Stores Vision image attachments as binary files on disk instead of inline Base64 inside session JSON,
/// uses reference-checked deletion so forked/shared sessions never lose images,
/// and provides an in-memory `NSCache` for fast, stutter-free thumbnail rendering on iOS 15.
final class AttachmentStore {
    static let shared = AttachmentStore()

    private let attachmentsDir: URL
    private let fm = FileManager.default
    private let thumbnailCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 48
        cache.totalCostLimit = 24 * 1024 * 1024 // ~24 MB cap for older iPhones
        return cache
    }()

    private init() {
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        let dir = appSupport.appendingPathComponent("PocketGravity/Attachments", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        self.attachmentsDir = dir
    }

    func fileURL(forRelativePath relativePath: String) -> URL {
        attachmentsDir.appendingPathComponent(relativePath)
    }

    func saveImageData(_ data: Data, id: UUID, fileExtension: String = "jpg") -> String? {
        let filename = "\(id.uuidString).\(fileExtension)"
        let url = attachmentsDir.appendingPathComponent(filename)
        do {
            try data.write(to: url, options: .atomic)
            if let img = UIImage(data: data) {
                cacheImage(img, forKey: filename)
            }
            return filename
        } catch {
            return nil
        }
    }

    /// Migrates legacy inline-Base64 attachments to external binary files, shrinking session JSON dramatically.
    func offloadLegacyBase64(_ attachment: MessageAttachment) -> MessageAttachment {
        guard attachment.localRelativePath == nil,
              !attachment.base64Data.isEmpty,
              let decoded = Data(base64Encoded: attachment.base64Data) else {
            return attachment
        }
        let ext = attachment.mimeType.contains("png") ? "png" : "jpg"
        if let saved = saveImageData(decoded, id: attachment.id, fileExtension: ext) {
            var copy = attachment
            copy.localRelativePath = saved
            copy.base64Data = ""
            return copy
        }
        return attachment
    }

    /// Loads Base64 string on demand ONLY when serializing an outgoing Vision API request.
    func loadBase64Data(for attachment: MessageAttachment) -> String? {
        if let rel = attachment.localRelativePath, !rel.isEmpty {
            let url = fileURL(forRelativePath: rel)
            if let data = try? Data(contentsOf: url), !data.isEmpty {
                return data.base64EncodedString()
            }
        }
        return attachment.base64Data.isEmpty ? nil : attachment.base64Data
    }

    /// Returns a cached `UIImage` for UI bubbles without repeated Base64/disk decoding during scroll.
    func cachedImage(for attachment: MessageAttachment) -> UIImage? {
        let cacheKey = (attachment.localRelativePath?.isEmpty == false ? attachment.localRelativePath! : attachment.id.uuidString) as NSString
        if let hit = thumbnailCache.object(forKey: cacheKey) {
            return hit
        }

        let rawData: Data?
        if let rel = attachment.localRelativePath, !rel.isEmpty {
            rawData = try? Data(contentsOf: fileURL(forRelativePath: rel))
        } else if !attachment.base64Data.isEmpty {
            rawData = Data(base64Encoded: attachment.base64Data)
        } else {
            rawData = nil
        }

        guard let data = rawData, let image = UIImage(data: data) else { return nil }
        let thumb = downscaleForThumbnail(image, maxDimension: 360)
        cacheImage(thumb, forKey: cacheKey as String)
        return thumb
    }

    /// Reference-safe cleanup: ONLY removes attachment files on disk when NO remaining session,
    /// draft, or queued prompt still references the same `localRelativePath`.
    func deleteUnreferencedAttachments(
        in removedSession: ConversationSession,
        keeping remainingSessions: [ConversationSession],
        extraRetainedAttachments: [MessageAttachment] = []
    ) {
        var retainedPaths = Set<String>()
        for session in remainingSessions {
            for msg in session.messages {
                for att in msg.attachments {
                    if let rel = att.localRelativePath, !rel.isEmpty {
                        retainedPaths.insert(rel)
                    }
                }
            }
        }
        for att in extraRetainedAttachments {
            if let rel = att.localRelativePath, !rel.isEmpty {
                retainedPaths.insert(rel)
            }
        }

        let candidatePaths = Set(
            removedSession.messages
                .flatMap { $0.attachments }
                .compactMap { $0.localRelativePath }
                .filter { !$0.isEmpty }
        )

        for rel in candidatePaths where !retainedPaths.contains(rel) {
            let url = fileURL(forRelativePath: rel)
            try? fm.removeItem(at: url)
            thumbnailCache.removeObject(forKey: rel as NSString)
        }
    }

    private func cacheImage(_ image: UIImage, forKey key: String) {
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        thumbnailCache.setObject(image, forKey: key as NSString, cost: max(1, cost))
    }

    private func downscaleForThumbnail(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let size = image.size
        let maxSide = max(size.width, size.height)
        guard maxSide > maxDimension else { return image }
        let scale = maxDimension / maxSide
        let target = CGSize(width: size.width * scale, height: size.height * scale)
        let renderer = UIGraphicsImageRenderer(size: target)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }
}
