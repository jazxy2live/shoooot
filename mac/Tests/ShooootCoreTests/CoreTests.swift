import AppKit
import Foundation
import Testing

@testable import ShooootCore

struct Vectors: Decodable {
    struct Box: Decodable { let purpose, context, plaintext: String; let sealed: Data }
    let pairKey, macName, pairLink, siteLink, awayLink, channel, token, farSecret, farPass: String
    let hosts: [String]
    let port: UInt16
    let boxes: [Box]

    static let shared: Vectors = {
        let url = URL(filePath: #filePath).appending(path: "../../../../protocol/vectors.json").standardized
        return try! JSONDecoder().decode(Vectors.self, from: Data(contentsOf: url))
    }()

    static let key = PairKey(bytes: Data((0..<32).map(UInt8.init)))!
}

@Suite struct PairKeyTests {
    @Test func matchesTheSharedVectors() throws {
        let vectors = Vectors.shared
        #expect(Vectors.key.bytes.base64URL == vectors.pairKey)
        #expect(Vectors.key.channel == vectors.channel)
        #expect(Vectors.key.token == vectors.token)
        #expect(Vectors.key.farSecret.base64URL == vectors.farSecret)
        #expect(Vectors.key.farPass.base64URL == vectors.farPass)
        let link = Vectors.key.pairLink(macName: vectors.macName, hosts: vectors.hosts, port: vectors.port)
        #expect(link == vectors.pairLink)
        let site = Vectors.key.pairLink(
            macName: vectors.macName, hosts: vectors.hosts, port: vectors.port, site: "https://example.com/app/")
        #expect(site == vectors.siteLink)
        let away = Vectors.key.pairLink(
            macName: vectors.macName, hosts: vectors.hosts, port: vectors.port, relay: URL(string: "https://relay.example.com"))
        #expect(away == vectors.awayLink)
        for box in vectors.boxes {
            let plain = try Vectors.key.open(box.sealed, .init(rawValue: box.purpose)!, box.context)
            #expect(String(decoding: plain, as: UTF8.self) == box.plaintext)
        }
    }

    @Test func aBoxOnlyOpensForItsOwnPurposeItemAndKey() throws {
        let key = PairKey()
        let box = try key.seal(Data("hi".utf8), .blob, "a")
        #expect(try key.open(box, .blob, "a") == Data("hi".utf8))
        #expect(throws: (any Error).self) { try key.open(box, .meta, "a") }
        #expect(throws: (any Error).self) { try key.open(box, .blob, "b") }
        #expect(throws: (any Error).self) { try PairKey().open(box, .blob, "a") }
    }
}

@Suite struct AddressTests {
    @Test(arguments: [
        ("relay.example.com", "https://relay.example.com"),
        (" https://relay.example.com/some/path?x=1 ", "https://relay.example.com"),
        ("localhost:8787", "http://localhost:8787"),
        ("192.168.1.9:8787", "http://192.168.1.9:8787"),
        ("http://10.0.0.4:8787/", "http://10.0.0.4:8787"),
    ])
    func accepts(_ typed: String, _ expected: String) {
        #expect(RelayAddress.parse(typed)?.absoluteString == expected)
    }

    @Test(arguments: ["", "   ", "http://relay.example.com", "ftp://x.com", "http://8.8.8.8"])
    func refuses(_ typed: String) {
        #expect(RelayAddress.parse(typed) == nil)
    }
}

@Suite struct FileNameTests {
    @Test(arguments: [
        ("Screenshot_2026.png", "image/png", "Screenshot_2026.png"),
        ("../../../etc/passwd", "text/plain", "passwd.txt"),
        ("..", "image/jpeg", "File.jpeg"),
        (".zshrc", "application/octet-stream", "zshrc"),
        ("a:b\u{0}c\n.pdf", "application/pdf", "a-b-c-.pdf"),
        ("", "image/png", "File.png"),
    ])
    func isSafe(_ name: String, _ mime: String, _ expected: String) {
        #expect(FileName.safe(name, mime: mime) == expected)
    }

    @Test func fitsTheFileSystem() {
        let name = FileName.safe(String(repeating: "é", count: 400) + ".png", mime: "image/png")
        #expect(name.utf8.count < 200)
        #expect(name.hasSuffix(".png"))
    }
}

func temporaryFolder() -> URL {
    FileManager.default.temporaryDirectory.appending(path: "shoooot-tests-\(UUID().uuidString)")
}

func newID() -> String {
    UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
}

func meta(_ kind: ItemMeta.Kind, _ name: String = "a.png", text: String? = nil) -> ItemMeta {
    ItemMeta(kind: kind, name: name, mime: kind == .image ? "image/png" : "text/plain", size: 3, text: text,
             from: "Pixel", sentAt: Int64(Date.now.timeIntervalSince1970 * 1000))
}

@Suite struct LinkTests {
    @Test(arguments: [
        ("Check this out https://youtu.be/abc123?t=4 so good", "https://youtu.be/abc123?t=4"),
        ("two: http://a.com and https://b.com", "http://a.com"),
        ("no links here, just 4:30 and v2.0", nil),
        ("mail me at sam@example.com", nil),
    ])
    func findsTheLinkInAMessage(_ text: String, _ expected: String?) {
        let item = ShelfItem(
            id: "a", meta: meta(.text, text: text), arrivedAt: .now, expiresAt: .now + 60, isReady: true, thumb: nil)
        #expect(item.linkInText?.absoluteString == expected)
    }
}

@MainActor @Suite struct ShelfTests {
    @Test func keepsItemsAndFilesAcrossLaunches() async throws {
        let root = temporaryFolder()
        let shelf = try Shelf(root: root)
        let (image, note) = (newID(), newID())
        shelf.accept(id: image, meta: meta(.image), thumb: Data([1]), arrivedAt: .now, expiresAt: .now + 60)
        shelf.accept(id: note, meta: meta(.text, text: "hi"), thumb: nil, arrivedAt: .now + 1, expiresAt: .now + 60)
        #expect(shelf.item(image)?.isReady == false)
        #expect(shelf.item(note)?.isReady == true)
        #expect(try await shelf.store(Data("png".utf8), for: image))

        let again = try Shelf(root: root)
        #expect(again.items.map(\.id) == [note, image])
        let item = try #require(again.item(image))
        #expect(item.isReady && item.thumb == Data([1]))
        #expect(try Data(contentsOf: again.fileURL(for: item)) == Data("png".utf8))
    }

    @Test func expiredItemsLeaveWithTheirFiles() async throws {
        let root = temporaryFolder()
        let shelf = try Shelf(root: root)
        let id = newID()
        shelf.accept(id: id, meta: meta(.image), thumb: nil, arrivedAt: .now, expiresAt: .now + 60)
        _ = try await shelf.store(Data([1]), for: id)
        let file = shelf.fileURL(for: shelf.item(id)!)
        shelf.prune(now: .now + 59)
        #expect(shelf.items.count == 1)
        shelf.prune(now: .now + 61)
        #expect(shelf.items.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func removedItemsStayRemoved() throws {
        let root = temporaryFolder()
        let shelf = try Shelf(root: root)
        let id = newID()
        shelf.accept(id: id, meta: meta(.text, text: "x"), thumb: nil, arrivedAt: .now, expiresAt: .now + 60)
        shelf.remove([id])
        let again = try Shelf(root: root)
        #expect(again.accept(id: id, meta: meta(.text), thumb: nil, arrivedAt: .now, expiresAt: .now + 60) == nil)
        #expect(again.items.isEmpty)
    }

    @Test func asksAgainForFilesMacOSCleared() async throws {
        let root = temporaryFolder()
        let shelf = try Shelf(root: root)
        let id = newID()
        shelf.accept(id: id, meta: meta(.image), thumb: nil, arrivedAt: .now, expiresAt: .now + 60)
        _ = try await shelf.store(Data([1]), for: id)
        try FileManager.default.removeItem(at: shelf.fileURL(for: shelf.item(id)!))
        #expect(try Shelf(root: root).item(id)?.isReady == false)
    }

    @Test func drawsAPreviewOfImages() async throws {
        let context = CGContext(
            data: nil, width: 1080, height: 2400, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let png = NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
        let shelf = try Shelf(root: temporaryFolder())
        let id = newID()
        shelf.accept(id: id, meta: meta(.image), thumb: nil, arrivedAt: .now, expiresAt: .now + 60)
        _ = try await shelf.store(png, for: id)
        let item = try #require(shelf.item(id))
        #expect(abs(item.aspect! - 0.45) < 0.01)
        #expect(NSBitmapImageRep(data: item.thumb!)?.pixelsHigh == 640)
    }

    @Test func groupsItemsThatArrivedTogether() {
        let now = Date.now
        let items = [0, 30, 140, 1000, 1010].map { (ago: Double) in
            ShelfItem(id: "\(Int(ago))", meta: meta(.image), arrivedAt: now - ago, expiresAt: now + 60, isReady: true, thumb: nil)
        }
        #expect(Shelf.groups(of: items).map { $0.map(\.id) } == [["0", "30", "140"], ["1000", "1010"]])
    }
}
