import Foundation
import Network
import Testing

@testable import ShooootCore

/// Speaks the phone's side of PROTOCOL.md.
struct FakePhone {
    let key: PairKey
    var relay: URL?

    struct Sealed { let id: String; let meta: Data; let blob: Data }

    func seal(_ meta: ItemMeta, _ bytes: Data?) throws -> Sealed {
        let id = newID()
        return Sealed(
            id: id, meta: try key.seal(JSONEncoder().encode(meta), .meta, id),
            blob: try bytes.map { try key.seal($0, .blob, id) } ?? Data())
    }

    func call(_ method: String, _ path: String, _ body: Data? = nil) async throws -> (Int, [String: Any]) {
        var request = URLRequest(url: URL(string: "\(relay!.absoluteString)/v1/channels/\(key.channel)\(path)")!)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("Bearer \(key.token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return ((response as! HTTPURLResponse).statusCode, json ?? [:])
    }

    /// What the phone sends the relay: length, offer, blob.
    func frame(_ item: Sealed, thumb: Data? = nil) throws -> Data {
        var offer: [String: Any] = ["meta": item.meta.base64EncodedString(), "size": item.blob.count]
        if let thumb { offer["thumb"] = try key.seal(thumb, .thumb, item.id).base64EncodedString() }
        let head = try JSONSerialization.data(withJSONObject: offer)
        return length(head) + head + item.blob
    }

    func sendViaRelay(_ item: Sealed) async throws {
        #expect(try await call("PUT", "/items/\(item.id)", frame(item)).0 == 200)
    }

    /// Sends part of an item, and the rest only once `halfway` returns, like a slow signal would.
    @MainActor func sendSlowly(_ item: Sealed, thumb: Data, halfway: @MainActor () async throws -> Void) async throws {
        let body = try frame(item, thumb: thumb)
        let connection = NWConnection(
            host: .init(relay!.host()!), port: .init(rawValue: UInt16(relay!.port!))!, using: .tcp)
        connection.start(queue: .global())
        defer { connection.cancel() }
        let head = "PUT /v1/channels/\(key.channel)/items/\(item.id) HTTP/1.1\r\nHost: relay\r\n"
            + "Authorization: Bearer \(key.token)\r\nContent-Length: \(body.count)\r\n\r\n"
        write(connection, Data(head.utf8) + body.prefix(body.count * 2 / 3))
        try await halfway()
        write(connection, body.suffix(from: body.count * 2 / 3))
        #expect(String(decoding: try await read(connection, 15), as: UTF8.self) == "HTTP/1.1 200 OK")
    }

    /// Runs the LAN handshake and returns every status the Mac sent.
    func sendDirect(_ item: Sealed, port: UInt16, signing: PairKey? = nil) async throws -> [String] {
        let connection = NWConnection(host: "127.0.0.1", port: .init(rawValue: port)!, using: .tcp)
        connection.start(queue: .global())
        defer { connection.cancel() }
        let offer = try JSONSerialization.data(withJSONObject: [
            "id": item.id, "meta": item.meta.base64EncodedString(), "size": item.blob.count,
        ])
        let box = try (signing ?? key).seal(offer, .offer, "direct")
        write(connection, Data("SHT1".utf8) + length(box) + box)
        var statuses = [try await status(connection, item.id)]
        if statuses == ["go"] {
            write(connection, item.blob)
            statuses.append(try await status(connection, item.id))
        }
        return statuses
    }

    func sayHello(_ name: String, port: UInt16) async throws -> String {
        let connection = NWConnection(host: "127.0.0.1", port: .init(rawValue: port)!, using: .tcp)
        connection.start(queue: .global())
        defer { connection.cancel() }
        let box = try key.seal(JSONEncoder().encode(["device": name]), .offer, "direct")
        write(connection, Data("SHT1".utf8) + length(box) + box)
        return try await status(connection, "hello")
    }

    struct Received: Equatable { let name: String; let text: String?; let bytes: Data? }

    /// Stays on the line like the phone's service does, until `count` things have come.
    func listen(port: UInt16, until count: Int, answering status: String = "ok") async throws -> [Received] {
        struct Push: Decodable { var ping: Bool?; var id: String?; var meta: ItemMeta?; var size: Int? }
        let connection = NWConnection(host: "127.0.0.1", port: .init(rawValue: port)!, using: .tcp)
        connection.start(queue: .global())
        defer { connection.cancel() }
        let nonce = newID()
        let hello = try key.seal(JSONEncoder().encode(["listen": "Pixel 9", "nonce": nonce]), .offer, "direct")
        write(connection, Data("SHT1".utf8) + length(hello) + hello)
        #expect(try await self.status(connection, nonce) == "ok")

        var received: [Received] = []
        while received.count < count {
            let size = try await read(connection, 4).reduce(0) { $0 << 8 | Int($1) }
            let push = try JSONDecoder().decode(Push.self, from: key.open(try await read(connection, size), .push, nonce))
            let context = push.id ?? nonce
            if let id = push.id, let meta = push.meta, let size = push.size {
                let bytes = size > 0 ? try key.open(try await read(connection, size), .blob, id) : nil
                received.append(Received(name: meta.name, text: meta.text, bytes: bytes))
            }
            let reply = try key.seal(JSONEncoder().encode(["status": status]), .reply, context)
            write(connection, length(reply) + reply)
        }
        try await Task.sleep(for: .milliseconds(100))
        return received
    }

    private func length(_ data: Data) -> Data { withUnsafeBytes(of: UInt32(data.count).bigEndian) { Data($0) } }
    private func write(_ c: NWConnection, _ data: Data) { c.send(content: data, completion: .idempotent) }

    private func read(_ c: NWConnection, _ count: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { next in
            c.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                if let data, data.count == count { next.resume(returning: data) }
                else { next.resume(throwing: error ?? .posix(.ECONNRESET)) }
            }
        }
    }

    private func status(_ c: NWConnection, _ id: String) async throws -> String {
        let count = try await read(c, 4).reduce(0) { $0 << 8 | Int($1) }
        let plain = try key.open(try await read(c, count), .reply, id)
        return try JSONDecoder().decode([String: String].self, from: plain)["status"]!
    }
}

@MainActor func eventually(_ what: Comment, within seconds: Double = 8, _ check: () -> Bool) async throws {
    let deadline = Date.now + seconds
    while !check() {
        try #require(Date.now < deadline, what)
        try await Task.sleep(for: .milliseconds(20))
    }
}

/// Straight from phone to Mac, with no relay anywhere.
@MainActor @Suite(.serialized) struct DirectTests {
    let key = PairKey()
    let root = temporaryFolder()

    func listening() async throws -> (Shelf, SyncEngine, FakePhone) {
        let shelf = try Shelf(root: root)
        let engine = SyncEngine(shelf: shelf, outgoing: try Shelf(root: root.appending(path: "outgoing")), key: key)
        engine.start()
        try await eventually("engine listens") { engine.port != nil }
        return (shelf, engine, FakePhone(key: key))
    }

    @Test func deliversABatch() async throws {
        let (shelf, engine, phone) = try await listening()
        defer { engine.stop() }
        var incoming = 0
        var arrived: [String] = []
        engine.onIncoming = { incoming += 1 }
        engine.onArrival = {
            #expect($0.isReady)
            arrived.append($0.id)
        }
        let port = engine.port!
        let items = try (0..<8).map { try phone.seal(meta(.image, "Shot \($0).png"), Data(repeating: UInt8($0), count: 900_000)) }
        try await withThrowingTaskGroup(of: [String].self) { group in
            for item in items { group.addTask { try await phone.sendDirect(item, port: port) } }
            for try await result in group { #expect(result == ["go", "ok"]) }
        }
        #expect(incoming == 8)
        #expect(Set(arrived) == Set(items.map(\.id)) && arrived.count == 8)
        #expect(shelf.items.filter(\.isReady).count == 8)
        #expect(try await phone.sendDirect(items[0], port: port) == ["have"])
    }

    @Test func textNeedsNoSecondStep() async throws {
        let (shelf, engine, phone) = try await listening()
        defer { engine.stop() }
        let note = try phone.seal(meta(.text, text: "direct"), nil)
        #expect(try await phone.sendDirect(note, port: engine.port!) == ["have"])
        #expect(shelf.item(note.id)?.meta.text == "direct")
        await #expect(throws: (any Error).self) {
            try await phone.sendDirect(note, port: engine.port!, signing: PairKey())
        }
    }

    @Test func aDroppedTransferLeavesNothingBehind() async throws {
        let (shelf, engine, phone) = try await listening()
        defer { engine.stop() }
        let item = try phone.seal(meta(.image), Data("real".utf8))
        let bad = FakePhone.Sealed(id: item.id, meta: item.meta, blob: Data(item.blob.reversed()))
        #expect(try await phone.sendDirect(bad, port: engine.port!) == ["go", "no"])
        #expect(shelf.items.isEmpty)
        #expect(try await phone.sendDirect(item, port: engine.port!) == ["go", "ok"])
    }

    @Test func sendsThingsToAListeningPhone() async throws {
        let (_, engine, phone) = try await listening()
        defer { engine.stop() }
        let port = engine.port!
        var delivered: [String] = []
        engine.onDelivery = { meta, kept in if kept { delivered.append(meta.name) } }
        async let received = phone.listen(port: port, until: 3)
        try await eventually("the phone is on the line") { engine.phone == "Pixel 9" }

        let picture = Data((0..<2_000_000).map { _ in UInt8.random(in: 0...255) })
        try await engine.send(meta(.image, "one.png"), picture)
        try await engine.send(meta(.text, "", text: "hello phone"), nil)
        try await engine.send(meta(.file, "empty.txt"), Data())
        #expect(try await received == [
            .init(name: "one.png", text: nil, bytes: picture), .init(name: "", text: "hello phone", bytes: nil),
            .init(name: "empty.txt", text: nil, bytes: Data()),
        ])
        #expect(delivered == ["one.png", "", "empty.txt"])
        #expect(engine.outgoing.items.isEmpty)
        try await eventually("notices the phone leaving") { engine.phone == nil }
    }

    @Test func keepsThingsForAPhoneThatIsAway() async throws {
        var (_, engine, phone) = try await listening()
        try await engine.send(meta(.text, "", text: "for later"), nil)
        try await engine.send(meta(.file, "later.pdf"), Data("pdf".utf8))
        engine.stop()

        // Still there after the Mac app restarts.
        (_, engine, phone) = try await listening()
        defer { engine.stop() }
        #expect(engine.outgoing.items.count == 2)
        let received = try await phone.listen(port: engine.port!, until: 2)
        #expect(received.map(\.text) == ["for later", nil])
        try await eventually("nothing left to send") { engine.outgoing.items.isEmpty }
    }

    @Test func aNewCallReplacesTheOldOne() async throws {
        let (_, engine, phone) = try await listening()
        defer { engine.stop() }
        let port = engine.port!
        let first = Task { try await phone.listen(port: port, until: 1) }
        try await eventually("first call") { engine.phone != nil }
        async let second = phone.listen(port: port, until: 1)
        try await Task.sleep(for: .milliseconds(200))
        try await engine.send(meta(.text, "", text: "once"), nil)
        #expect(try await second.map(\.text) == ["once"])
        await #expect(throws: (any Error).self) { _ = try await first.value }
        await #expect(throws: (any Error).self) { _ = try await FakePhone(key: PairKey()).listen(port: port, until: 1) }
    }

    @Test func showsBrowsersASetupPage() async throws {
        let site = temporaryFolder()
        try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
        try Data("<h1>Hi</h1>".utf8).write(to: site.appending(path: "index.html"))
        try Data(repeating: 7, count: 2_000_000).write(to: site.appending(path: "shoooot.apk"))
        try Data("secret".utf8).write(to: site.appending(path: "other.txt"))
        let engine = SyncEngine(shelf: try Shelf(root: root), outgoing: try Shelf(root: root.appending(path: "outgoing")), key: key, site: site)
        engine.start()
        defer { engine.stop() }
        try await eventually("engine listens") { engine.port != nil }

        func get(_ path: String) async throws -> (Int, Data) {
            let (data, response) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(engine.port!)\(path)")!)
            return ((response as! HTTPURLResponse).statusCode, data)
        }
        #expect(try await get("/") == (200, Data("<h1>Hi</h1>".utf8)))
        #expect(try await get("/shoooot.apk").1.count == 2_000_000)
        for path in ["/other.txt", "/index.html/../other.txt", "/etc/passwd", "/car.png"] {
            #expect(try await get(path).0 == 404)
        }
    }

    @Test func meetsANewPhone() async throws {
        let (_, engine, phone) = try await listening()
        defer { engine.stop() }
        var names: [String] = []
        engine.onDevice = { names.append($0) }
        #expect(try await phone.sayHello("Pixel 9", port: engine.port!) == "ok")
        try await eventually("name arrives") { names == ["Pixel 9"] }
        await #expect(throws: (any Error).self) {
            try await FakePhone(key: PairKey()).sayHello("Stranger", port: engine.port!)
        }
        #expect(names == ["Pixel 9"])
    }
}

/// These need a relay: `make test` starts one and sets SHOOOOT_TEST_RELAY.
@MainActor @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["SHOOOOT_TEST_RELAY"] != nil))
struct SyncTests {
    let key = PairKey()
    let relay = URL(string: ProcessInfo.processInfo.environment["SHOOOOT_TEST_RELAY"] ?? "http://localhost:8787")!
    let root = temporaryFolder()
    var phone: FakePhone { FakePhone(key: key, relay: relay) }

    func online() async throws -> (Shelf, SyncEngine) {
        let shelf = try Shelf(root: root)
        let engine = SyncEngine(shelf: shelf, outgoing: try Shelf(root: root.appending(path: "outgoing")), key: key, relay: relay)
        engine.start()
        try await eventually("engine comes online") { engine.status == .online }
        return (shelf, engine)
    }

    @Test func printsThePreviewWhileTheFileIsStillComing() async throws {
        let (shelf, engine) = try await online()
        defer { engine.stop() }
        var arrivals: [String] = []
        engine.onArrival = { arrivals.append($0.id) }

        let bytes = Data((0..<3_000_000).map { _ in UInt8.random(in: 0...255) })
        let item = try phone.seal(meta(.image, "Screenshot.png"), bytes)
        try await phone.sendSlowly(item, thumb: Data("small".utf8)) {
            try await eventually("preview shows up") { shelf.item(item.id)?.thumb == Data("small".utf8) }
            #expect(arrivals == [item.id])
            try await eventually("bytes flow before the phone is done") { (shelf.progress[item.id] ?? 0) > 0.3 }
            #expect(shelf.item(item.id)?.isReady == false)
        }
        try await eventually("file lands") { shelf.item(item.id)?.isReady == true }
        #expect(try Data(contentsOf: shelf.fileURL(for: shelf.item(item.id)!)) == bytes)
        #expect(arrivals == [item.id])
        #expect(shelf.progress.isEmpty)
    }

    @Test func recoversWhenThePhoneLosesItsSignal() async throws {
        struct SignalLost: Error {}
        let (shelf, engine) = try await online()
        defer { engine.stop() }
        let bytes = Data((0..<2_000_000).map { _ in UInt8.random(in: 0...255) })
        let item = try phone.seal(meta(.file, "report.pdf"), bytes)
        await #expect(throws: SignalLost.self) {
            try await phone.sendSlowly(item, thumb: Data()) {
                try await eventually("some of it arrives") { (shelf.progress[item.id] ?? 0) > 0.3 }
                throw SignalLost()
            }
        }
        try await Task.sleep(for: .milliseconds(300))
        #expect(shelf.item(item.id)?.isReady == false)
        try await phone.sendViaRelay(item)
        try await eventually("second try lands") { shelf.item(item.id)?.isReady == true }
        #expect(try Data(contentsOf: shelf.fileURL(for: shelf.item(item.id)!)) == bytes)
    }

    @Test func catchesUpOnWhatItMissedWhileOffline() async throws {
        var (shelf, engine) = try await online()
        let seen = try phone.seal(meta(.text, text: "seen"), nil)
        try await phone.sendViaRelay(seen)
        try await eventually("first note") { shelf.item(seen.id) != nil }
        engine.stop()

        let missed = try phone.seal(meta(.file, "notes.txt"), Data("later".utf8))
        try await phone.sendViaRelay(missed)
        shelf.remove([seen.id])

        (shelf, engine) = try await online()
        defer { engine.stop() }
        try await eventually("missed file") { shelf.item(missed.id)?.isReady == true }
        #expect(shelf.item(seen.id) == nil)
        // Removing while offline reaches the relay once we're back.
        for _ in 0..<100 where try await phone.call("GET", "/items").1.description.contains(seen.id) {
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(try await !phone.call("GET", "/items").1.description.contains(seen.id))
    }

    @Test func theSameItemBothWaysIsOnePrint() async throws {
        let (shelf, engine) = try await online()
        defer { engine.stop() }
        var arrivals = 0
        engine.onArrival = { _ in arrivals += 1 }
        let item = try phone.seal(meta(.image, "a.png"), Data(count: 400_000))
        try await phone.sendViaRelay(item)
        try await eventually("lands") { shelf.item(item.id)?.isReady == true }
        #expect(try await phone.sendDirect(item, port: engine.port!) == ["have"])
        #expect(arrivals == 1 && shelf.items.count == 1)
    }

    @Test func staysConnectedThroughQuietSpells() async throws {
        let (shelf, engine) = try await online()
        defer { engine.stop() }
        for _ in 0..<35 {
            try await Task.sleep(for: .seconds(1))
            #expect(engine.status == .online)
        }
        let note = try phone.seal(meta(.text, text: "still here?"), nil)
        try await phone.sendViaRelay(note)
        try await eventually("note after silence") { shelf.item(note.id) != nil }
    }

    @Test func hearsAboutNewPhones() async throws {
        let (_, engine) = try await online()
        defer { engine.stop() }
        var names: [String] = []
        engine.onDevice = { names.append($0) }
        let box = try key.seal(Data(#"{"name":"Pixel 9"}"#.utf8), .device, key.channel)
        _ = try await phone.call("POST", "/devices", Data(#"{"device":"\#(box.base64EncodedString())"}"#.utf8))
        try await eventually("device") { names == ["Pixel 9"] }
    }
}
