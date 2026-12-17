import Foundation
import ImageIO
import Observation
import UniformTypeIdentifiers

/// What is on the shelf right now, and its files on disk.
@MainActor @Observable
public final class Shelf {
    public static let lifetime: TimeInterval = 24 * 60 * 60

    /// Newest first.
    public private(set) var items: [ShelfItem] = []
    /// How much of each item still on its way is here, 0 to 1.
    public internal(set) var progress: [String: Double] = [:]

    /// Ids removed by hand, kept until they would have expired so they can't come back.
    @ObservationIgnored private var removed: [String: Date] = [:]
    @ObservationIgnored private let root: URL

    private struct Index: Codable {
        var items: [ShelfItem]
        var removed: [String: Date]
    }

    public init(root: URL) throws {
        self.root = root
        try FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if let data = try? Data(contentsOf: indexURL), let index = try? JSONDecoder().decode(Index.self, from: data) {
            removed = index.removed
            items = index.items.map { item in
                var item = item
                item.thumb = try? Data(contentsOf: thumbURL(item.id))
                // macOS may clear caches while we aren't running. The relay can send the file again.
                if item.hasFile, !FileManager.default.fileExists(atPath: fileURL(for: item).path) { item.isReady = false }
                return item
            }
        }
        prune()
        deleteStrays()
    }

    // Reading

    public func item(_ id: String) -> ShelfItem? { items.first { $0.id == id } }

    public func wasRemoved(_ id: String) -> Bool { removed[id] != nil }

    public func fileURL(for item: ShelfItem) -> URL {
        folder(item.id).appending(path: FileName.safe(item.meta.name, mime: item.meta.mime))
    }

    /// Runs of items that arrived together, newest run first. A gap of two minutes starts a new run.
    public var groups: [[ShelfItem]] { Self.groups(of: items) }

    public nonisolated static func groups(of items: [ShelfItem], gap: TimeInterval = 120) -> [[ShelfItem]] {
        items.reduce(into: []) { groups, item in
            if let previous = groups.last?.last, previous.arrivedAt.timeIntervalSince(item.arrivedAt) <= gap {
                groups[groups.count - 1].append(item)
            } else {
                groups.append([item])
            }
        }
    }

    // Changing

    /// Puts an item on the shelf if it isn't there. Returns nil if it was removed or has expired.
    @discardableResult
    public func accept(id: String, meta: ItemMeta, thumb: Data?, arrivedAt: Date, expiresAt: Date) -> ShelfItem? {
        guard !wasRemoved(id), expiresAt > .now else { return nil }
        if let existing = item(id) { return existing }

        let hasFile = meta.kind == .image || meta.kind == .file
        var item = ShelfItem(
            id: id, meta: meta, arrivedAt: arrivedAt, expiresAt: expiresAt, isReady: !hasFile, thumb: thumb)
        item.aspect = thumb.flatMap(Preview.aspect)
        try? FileManager.default.createDirectory(at: folder(id), withIntermediateDirectories: true)
        if let thumb { try? thumb.write(to: thumbURL(id)) }
        items.append(item)
        items.sort { ($0.arrivedAt, $0.meta.sentAt) > ($1.arrivedAt, $1.meta.sentAt) }
        save()
        return item
    }

    /// Stores an item's file. Returns false if the item left the shelf in the meantime.
    public func store(_ data: Data, for id: String) async throws -> Bool {
        guard let item = item(id) else { return false }
        try await Self.write(data, to: fileURL(for: item))
        var preview: Preview?
        if item.meta.kind == .image { preview = await Preview.make(from: data) }
        guard let index = items.firstIndex(where: { $0.id == id }) else {
            try? FileManager.default.removeItem(at: folder(id))
            return false
        }
        if let preview {
            try? preview.data.write(to: thumbURL(id))
            items[index].thumb = preview.data
            items[index].aspect = preview.aspect
        }
        items[index].isReady = true
        progress[id] = nil
        save()
        return true
    }

    private nonisolated static func write(_ data: Data, to url: URL) async throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    /// Takes items off the shelf for good.
    public func remove(_ ids: [String]) {
        for item in items where ids.contains(item.id) { removed[item.id] = item.expiresAt }
        drop(ids)
    }

    /// Takes items off the shelf because they are gone elsewhere.
    public func drop(_ ids: [String]) {
        guard items.contains(where: { ids.contains($0.id) }) else { return }
        items.removeAll { ids.contains($0.id) }
        for id in ids { progress[id] = nil }
        for id in ids { try? FileManager.default.removeItem(at: folder(id)) }
        save()
    }

    public func clear() {
        drop(items.map(\.id))
        removed = [:]
        save()
    }

    public func prune(now: Date = .now) {
        removed = removed.filter { $0.value > now }
        drop(items.filter { $0.expiresAt <= now }.map(\.id))
    }

    // Disk

    private var indexURL: URL { root.appending(path: "index.json") }
    private func folder(_ id: String) -> URL { root.appending(path: id, directoryHint: .isDirectory) }
    private func thumbURL(_ id: String) -> URL { folder(id).appending(path: ".preview.jpg") }

    private func save() {
        guard let data = try? JSONEncoder().encode(Index(items: items, removed: removed)) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }

    private func deleteStrays() {
        let known = Set(items.map(\.id))
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        for name in names where name.count == 32 && !known.contains(name) {
            try? FileManager.default.removeItem(at: root.appending(path: name))
        }
    }
}

/// A picture small enough to draw on the shelf without loading the original.
struct Preview: Sendable {
    let data: Data
    let aspect: Double

    static func aspect(of image: Data) -> Double? {
        guard let source = CGImageSourceCreateWithData(image as CFData, nil),
            let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = facts[kCGImagePropertyPixelWidth] as? Double,
            let height = facts[kCGImagePropertyPixelHeight] as? Double, height > 0
        else { return nil }
        return width / height
    }

    static func make(from image: Data) async -> Preview? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 640,
        ]
        guard let source = CGImageSourceCreateWithData(image as CFData, nil),
            let small = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary), small.height > 0
        else { return nil }

        let hasAlpha = ![.none, .noneSkipFirst, .noneSkipLast].contains(small.alphaInfo)
        let output = NSMutableData()
        let type = (hasAlpha ? UTType.png : .jpeg).identifier as CFString
        guard let destination = CGImageDestinationCreateWithData(output, type, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, small, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return Preview(data: output as Data, aspect: Double(small.width) / Double(small.height))
    }
}

enum FileName {
    /// A name from another device, made safe to use as a single path component.
    static func safe(_ name: String, mime: String) -> String {
        let last = name.components(separatedBy: CharacterSet(charactersIn: "/\\")).last ?? ""
        var clean = String(String.UnicodeScalarView(last.unicodeScalars.map { scalar in
            CharacterSet.controlCharacters.contains(scalar) || scalar == ":" ? "-" : scalar
        })).trimmingCharacters(in: .whitespaces)
        while clean.hasPrefix(".") { clean.removeFirst() }

        var ext = (clean as NSString).pathExtension
        var stem = (clean as NSString).deletingPathExtension
        if ext.isEmpty { ext = UTType(mimeType: mime)?.preferredFilenameExtension ?? "" }
        if stem.isEmpty { stem = "File" }
        // APFS allows 255 bytes. Leave room for the extension and for Finder's " copy 2".
        while stem.utf8.count > 180 { stem.removeLast() }
        ext = String(ext.prefix(16))
        return ext.isEmpty ? stem : "\(stem).\(ext)"
    }
}
