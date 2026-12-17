import Foundation
import Testing
@testable import ShooootCore

/// Plays the computer for a phone on another network. Set SHOOOOT_TEST_FAR to a file that gets the
/// pairing link, then open it on the phone. Passes once something has gone each way.
@Suite struct FarTests {
    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SHOOOOT_TEST_FAR"] != nil), .timeLimit(.minutes(8)))
    func meetsAPhoneOnAnotherNetwork() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let shelf = try Shelf(root: folder.appending(path: "in")), outgoing = try Shelf(root: folder.appending(path: "out"))
        let key = PairKey()
        let engine = SyncEngine(shelf: shelf, outgoing: outgoing, key: key, isOpenToFar: true)
        var met: String?, arrived: [ShelfItem] = [], delivered = 0
        let start = Date.now
        func log(_ text: String) { print("FAR \(String(format: "%6.1f", Date.now.timeIntervalSince(start)))s \(text)") }
        engine.onDevice = { met = $0; log("said hello: \($0)") }
        engine.onArrival = { arrived.append($0); log("arrived: \($0.meta.kind) \($0.meta.name) \($0.meta.size) bytes") }
        engine.onDelivery = { log("phone has: \($0.name) kept=\($1)"); delivered += 1 }
        engine.start()
        defer { engine.stop() }
        while engine.port == nil { try await Task.sleep(for: .milliseconds(50)) }
        // An address nobody has, so that there is only the long way.
        let link = key.pairLink(macName: "Far Mac", hosts: ["192.0.2.1"], port: engine.port!)
        try Data(link.utf8).write(to: URL(filePath: ProcessInfo.processInfo.environment["SHOOOOT_TEST_FAR"]!))
        let expected = Int(ProcessInfo.processInfo.environment["SHOOOOT_TEST_FAR_ITEMS"] ?? "1")!
        while met == nil || arrived.count < expected { try await Task.sleep(for: .milliseconds(100)) }
        let words = Data("hello from far away".utf8)
        try await engine.send(ItemMeta(kind: .file, name: "far.txt", mime: "text/plain", size: words.count, from: "Far Mac", sentAt: Int64(Date.now.timeIntervalSince1970 * 1000)), words)
        while delivered < 1 { try await Task.sleep(for: .milliseconds(100)) }
    }
}
