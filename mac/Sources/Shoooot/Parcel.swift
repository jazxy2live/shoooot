import AppKit
import ShooootCore
import UniformTypeIdentifiers

/// Something to send to the phone, taken from a drop or the clipboard.
struct Parcel: Sendable {
    let meta: ItemMeta
    let file: Data?

    static let maxFile = 10 * 1024 * 1024
    private static let maxInlineText = 256 * 1024

    enum Refusal: Error {
        case nothing, tooBig, folder
    }

    /// What can be dropped on the car.
    static let dropTypes: [NSPasteboard.PasteboardType] =
        [.fileURL, .URL, .string, .png, .tiff] + NSFilePromiseReceiver.readableDraggedTypes.map { .init($0) }

    /// Something that can be turned into a parcel when its turn comes, so that a big pile of files
    /// isn't in memory all at once.
    typealias Source = @Sendable () throws -> Parcel

    @MainActor
    static func unpack(_ board: NSPasteboard) async throws -> [Source] {
        let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !files.isEmpty { return sources(files) }

        // Photos and browsers hand over a promise to write the file instead of the file.
        let promises = board.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver] ?? []
        if !promises.isEmpty { return try await keep(promises).map { parcel in { parcel } } }

        if let link = board.string(forType: .URL) ?? board.string(forType: .string), isLink(link) {
            let parcel = make(.link, text: link.trimmingCharacters(in: .whitespacesAndNewlines))
            return [{ parcel }]
        }
        if let text = board.string(forType: .string), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let parcel = text.utf8.count <= maxInlineText
                ? make(.text, text: text) : try make(.file, "Text.txt", "text/plain", Data(text.utf8))
            return [{ parcel }]
        }
        if let image = board.data(forType: .png)
            ?? board.data(forType: .tiff).flatMap({ NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) })
        {
            let time = Date.now.formatted(.verbatim(
                "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) at \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)",
                timeZone: .current, calendar: .current))
            let parcel = try make(.image, "From Mac \(time).png", "image/png", image)
            return [{ parcel }]
        }
        throw Refusal.nothing
    }

    static func sources(_ files: [URL]) -> [Source] { files.map { file in { try read(file) } } }

    private static func isLink(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return (text.hasPrefix("https://") || text.hasPrefix("http://")) && !text.contains(where: \.isWhitespace)
            && URL(string: text) != nil
    }

    private static func read(_ url: URL) throws -> Parcel {
        let facts = try url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentTypeKey])
        // Apps and some documents are folders underneath.
        if facts.isDirectory == true { throw Refusal.folder }
        if facts.fileSize ?? 0 > maxFile { throw Refusal.tooBig }
        let type = facts.contentType ?? .data
        return try make(
            type.conforms(to: .image) ? .image : .file, url.lastPathComponent,
            type.preferredMIMEType ?? "application/octet-stream", Data(contentsOf: url))
    }

    @MainActor
    private static func keep(_ promises: [NSFilePromiseReceiver]) async throws -> [Parcel] {
        let folder = FileManager.default.temporaryDirectory.appending(path: "shoooot-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var parcels: [Parcel] = []
        for promise in promises {
            let url = try await withCheckedThrowingContinuation { (next: CheckedContinuation<URL, Error>) in
                promise.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: .init()) { url, error in
                    if let error { next.resume(throwing: error) } else { next.resume(returning: url) }
                }
            }
            parcels.append(try read(url))
        }
        return parcels
    }

    private static func make(_ kind: ItemMeta.Kind, _ name: String, _ mime: String, _ data: Data) throws -> Parcel {
        if data.count > maxFile { throw Refusal.tooBig }
        return Parcel(
            meta: ItemMeta(kind: kind, name: name, mime: mime, size: data.count, from: AppModel.macName, sentAt: now), file: data)
    }

    private static func make(_ kind: ItemMeta.Kind, text: String) -> Parcel {
        Parcel(
            meta: ItemMeta(
                kind: kind, name: "", mime: "text/plain", size: text.utf8.count, text: text, from: AppModel.macName, sentAt: now),
            file: nil)
    }

    private static var now: Int64 { Int64(Date.now.timeIntervalSince1970 * 1000) }
}
