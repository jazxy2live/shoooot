import Foundation

public struct ItemMeta: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case image, file, text, link
    }

    public var kind: Kind
    public var name: String
    public var mime: String
    public var size: Int
    public var text: String?
    public var from: String
    /// Milliseconds since 1970, by the phone's clock.
    public var sentAt: Int64

    public init(kind: Kind, name: String, mime: String, size: Int, text: String? = nil, from: String, sentAt: Int64) {
        self.kind = kind
        self.name = name
        self.mime = mime
        self.size = size
        self.text = text
        self.from = from
        self.sentAt = sentAt
    }
}

/// An item as the relay describes it: sealed, apart from its size and timing.
public struct RemoteItem: Decodable, Sendable {
    public enum State: String, Decodable, Sendable {
        case uploading, ready
    }

    public let id: String
    public let meta: Data
    public let thumb: Data?
    public let size: Int
    public let state: State
    public let createdAt: Double
    public let expiresAt: Double

    /// Timed by the relay, so a Mac with a wrong clock still keeps things for a full day.
    var lifetime: TimeInterval { (expiresAt - createdAt) / 1000 }
}

public struct ShelfItem: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let meta: ItemMeta
    public var arrivedAt: Date
    public var expiresAt: Date
    /// False while the bytes are still on their way.
    public var isReady: Bool
    /// A small picture of an image, kept in its own file.
    public var thumb: Data?
    /// Width over height, once there is a thumb.
    public var aspect: Double?

    private enum CodingKeys: String, CodingKey {
        case id, meta, arrivedAt, expiresAt, isReady, aspect
    }

    public init(id: String, meta: ItemMeta, arrivedAt: Date, expiresAt: Date, isReady: Bool, thumb: Data?) {
        self.id = id
        self.meta = meta
        self.arrivedAt = arrivedAt
        self.expiresAt = expiresAt
        self.isReady = isReady
        self.thumb = thumb
    }

    /// Text and links live in `meta`; images and files live on disk.
    public var hasFile: Bool { meta.kind == .image || meta.kind == .file }

    public var link: URL? { meta.kind == .link ? meta.text.flatMap { URL(string: $0) } : nil }

    /// The first web address in a note. Many apps share a link with a few words around it.
    public var linkInText: URL? {
        guard meta.kind == .text, let text = meta.text?.prefix(5000),
            let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        else { return nil }
        let string = String(text)
        return detector.matches(in: string, range: NSRange(string.startIndex..., in: string))
            .lazy.compactMap(\.url).first { $0.scheme == "https" || $0.scheme == "http" }
    }
}
