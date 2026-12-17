import Foundation
import Network
import SystemConfiguration

/// Takes items straight from a phone on the same network. See "LAN transfer" in PROTOCOL.md.
actor LANReceiver {
    struct Offer: Codable, Sendable {
        let id: String
        let meta: Data
        let thumb: Data?
        let size: Int
    }

    enum Answer: String, Codable, Sendable {
        case go, have, no, ok
    }

    static let maxBlob = 10 * 1024 * 1024 + 28
    /// Kept stable so a phone can still find us when the relay can't be reached.
    private static let usualPort: UInt16 = 47240
    private static let maxFrame = 2 * 1024 * 1024
    private static let maxConnections = 24
    /// How long one item may take. From afar and through a relay, a big one needs minutes.
    static let patience = 600.0

    private let key: PairKey
    /// The folder with the setup page and the phone app, for browsers.
    private let site: URL?
    /// What a phone can open with.
    private enum Opening: Decodable {
        case device(String)
        /// Stays on the line, for things going the other way.
        case listen(String, nonce: String)
        case item(Offer)

        private enum Keys: CodingKey { case device, listen, nonce }

        init(from decoder: Decoder) throws {
            let keys = try decoder.container(keyedBy: Keys.self)
            if let name = try keys.decodeIfPresent(String.self, forKey: .device) {
                self = .device(String(name.prefix(80)))
            } else if let name = try keys.decodeIfPresent(String.self, forKey: .listen) {
                self = .listen(String(name.prefix(80)), nonce: try keys.decode(String.self, forKey: .nonce))
            } else {
                self = .item(try Offer(from: decoder))
            }
        }
    }

    private let onDevice: @Sendable (String) async -> Void
    /// Keeps the line for as long as it lasts.
    private let onPhone: @Sendable (PhoneLine) async -> Void
    private let onOffer: @Sendable (Offer) async -> Answer
    private let onBlob: @Sendable (Offer, Data) async -> Bool
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    init(
        key: PairKey,
        site: URL?,
        onDevice: @escaping @Sendable (String) async -> Void,
        onPhone: @escaping @Sendable (PhoneLine) async -> Void,
        onOffer: @escaping @Sendable (Offer) async -> Answer,
        onBlob: @escaping @Sendable (Offer, Data) async -> Bool
    ) {
        self.key = key
        self.site = site
        self.onDevice = onDevice
        self.onPhone = onPhone
        self.onOffer = onOffer
        self.onBlob = onBlob
    }

    /// Starts listening and returns the port.
    func start() async throws -> UInt16 {
        do {
            return try await listen(on: NWEndpoint.Port(rawValue: Self.usualPort)!)
        } catch {
            return try await listen(on: .any)
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        for connection in connections.values { connection.cancel() }
        connections = [:]
    }

    private func listen(on port: NWEndpoint.Port) async throws -> UInt16 {
        let listener = try NWListener(using: .tcp, on: port)
        listener.newConnectionHandler = { connection in
            Task { await self.serve(connection) }
        }
        let (states, continuation) = AsyncStream<NWListener.State>.makeStream()
        listener.stateUpdateHandler = { continuation.yield($0) }
        listener.start(queue: .global(qos: .userInitiated))
        for await state in states {
            switch state {
            case .ready:
                self.listener = listener
                return listener.port!.rawValue
            case .failed(let error), .waiting(let error):
                listener.cancel()
                throw error
            case .cancelled:
                throw CancellationError()
            default:
                continue
            }
        }
        throw CancellationError()
    }

    private func serve(_ connection: NWConnection) async {
        guard connections.count < Self.maxConnections else { return connection.cancel() }
        connections[ObjectIdentifier(connection)] = connection
        defer {
            connections[ObjectIdentifier(connection)] = nil
            connection.cancel()
        }
        connection.start(queue: .global(qos: .userInitiated))
        do {
            let greeting = try await withDeadline(5, on: connection) { try await connection.read(4) }
            if greeting == Data("GET ".utf8) {
                return try await withDeadline(120, on: connection) { try await self.answerBrowser(connection) }
            }
            guard greeting == Data("SHT1".utf8) else { return }
            let opening = try await withDeadline(5, on: connection) { try await self.readOpening(connection) }
            let offer: Offer
            switch opening {
            case .device(let name):
                try await reply(.ok, to: "hello", on: connection)
                return await onDevice(name)
            case .listen(let name, let nonce):
                try await reply(.ok, to: nonce, on: connection)
                return await onPhone(PhoneLine(name: name, nonce: nonce, key: key, connection: connection))
            case .item(let item):
                offer = item
            }
            let answer = await onOffer(offer)
            try await reply(answer, to: offer.id, on: connection)
            guard answer == .go else { return }

            let blob = try await withDeadline(Self.patience, on: connection) { try await connection.read(offer.size) }
            let stored = await onBlob(offer, blob)
            try await reply(stored ? .ok : .no, to: offer.id, on: connection)
        } catch {
            // A stranger, or a phone that dropped out. A real phone will try again.
        }
    }

    private func readOpening(_ connection: NWConnection) async throws -> Opening {
        let length = try await connection.read(4).reduce(0) { $0 << 8 | Int($1) }
        guard (28...Self.maxFrame).contains(length) else { throw POSIXError(.EMSGSIZE) }
        let plain = try key.open(try await connection.read(length), .offer, "direct")
        let opening = try JSONDecoder().decode(Opening.self, from: plain)
        if case .item(let offer) = opening {
            guard offer.id.wholeMatch(of: /[0-9a-f]{32}/) != nil, (0...Self.maxBlob).contains(offer.size) else {
                throw POSIXError(.EPROTO)
            }
        }
        return opening
    }

    private func answerBrowser(_ connection: NWConnection) async throws {
        let request = try await connection.readLine(limit: 2048)
        let path = request.split(separator: " ").first.map(String.init) ?? "/"
        // Only these, by name: nothing a stranger types reaches the disk.
        let pages = [
            "/": ("index.html", "text/html; charset=utf-8"),
            "/car.png": ("car.png", "image/png"),
            "/personalize.js": ("personalize.js", "text/javascript"),
            "/shoooot.apk": ("shoooot.apk", "application/vnd.android.package-archive"),
        ]
        var (status, type, body) = ("404 Not Found", "text/plain", Data("Nothing here".utf8))
        if let (name, kind) = pages[path], let data = site.flatMap({ try? Data(contentsOf: $0.appending(path: name)) }) {
            (status, type, body) = ("200 OK", kind, data)
        }
        let head = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\n"
            + "Cache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n"
        try await connection.write(Data(head.utf8) + body)
        // Lets the last bytes go out before the connection is cancelled.
        _ = try? await connection.read(1 << 20)
    }

    private func reply(_ answer: Answer, to context: String, on connection: NWConnection) async throws {
        try await connection.writeFrame(key.seal(JSONEncoder().encode(["status": answer]), .reply, context))
    }

    /// Cancels the connection if `work` takes too long, which makes its pending read throw.
    private func withDeadline<T: Sendable>(
        _ seconds: Double, on connection: NWConnection, _ work: @Sendable () async throws -> T
    ) async throws -> T {
        let timer = Task {
            try await Task.sleep(for: .seconds(seconds))
            connection.cancel()
        }
        defer { timer.cancel() }
        return try await work()
    }
}

/// A phone that is listening. One thing at a time goes down it, and each is answered.
public final class PhoneLine: Sendable {
    public let name: String
    /// Chosen by the phone for this call, so nothing recorded from another one can be replayed.
    private let nonce: String
    private let key: PairKey
    private let connection: NWConnection
    private let mail = Mailbox()

    init(name: String, nonce: String, key: PairKey, connection: NWConnection) {
        self.name = name
        self.nonce = nonce
        self.key = key
        self.connection = connection
    }

    /// Reads everything the phone says, so that its hanging up is noticed at once. Returns when it does.
    func listen() async {
        do {
            while true {
                let length = try await connection.read(4).reduce(0) { $0 << 8 | Int($1) }
                guard (28...4096).contains(length) else { break }
                await mail.put(try await connection.read(length))
            }
        } catch {
            // Gone.
        }
        await mail.close()
    }

    private struct Push: Encodable {
        var ping: Bool?
        var id: String?
        var meta: ItemMeta?
        var size: Int?
    }

    /// Returns whether the phone kept it. Throws if the line is dead.
    func send(_ id: String, _ meta: ItemMeta, _ file: Data?) async throws -> Bool {
        let blob = try file.map { try key.seal($0, .blob, id) } ?? Data()
        try await push(Push(id: id, meta: meta, size: blob.count))
        if !blob.isEmpty { try await connection.write(blob) }
        return try await answer(id, within: LANReceiver.patience)
    }

    func ping() async throws {
        try await push(Push(ping: true))
        _ = try await answer(nonce, within: 10)
    }

    func hangUp() { connection.cancel() }

    private func push(_ push: Push) async throws {
        try await connection.writeFrame(key.seal(JSONEncoder().encode(push), .push, nonce))
    }

    private func answer(_ context: String, within seconds: Double) async throws -> Bool {
        let timer = Task { [connection] in
            try await Task.sleep(for: .seconds(seconds))
            connection.cancel()
        }
        defer { timer.cancel() }
        let plain = try key.open(try await mail.next(), .reply, context)
        return try JSONDecoder().decode([String: String].self, from: plain)["status"] == "ok"
    }
}

/// Answers that have come in, for whoever is waiting for one.
private actor Mailbox {
    private var letters: [Data] = []
    private var waiting: CheckedContinuation<Data, Error>?
    private var isClosed = false

    func put(_ letter: Data) {
        if let waiting {
            self.waiting = nil
            waiting.resume(returning: letter)
        } else {
            letters.append(letter)
        }
    }

    func close() {
        isClosed = true
        waiting?.resume(throwing: POSIXError(.ECONNRESET))
        waiting = nil
    }

    /// Only one caller waits at a time.
    func next() async throws -> Data {
        if !letters.isEmpty { return letters.removeFirst() }
        if isClosed { throw POSIXError(.ECONNRESET) }
        return try await withCheckedThrowingContinuation { waiting = $0 }
    }
}

extension NWConnection {
    fileprivate func writeFrame(_ box: Data) async throws {
        try await write(withUnsafeBytes(of: UInt32(box.count).bigEndian) { Data($0) } + box)
    }

    /// Reads exactly `count` bytes.
    fileprivate func read(_ count: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                if let data, data.count == count {
                    continuation.resume(returning: data)
                } else {
                    continuation.resume(throwing: error ?? .posix(.ECONNRESET))
                }
            }
        }
    }

    /// Reads up to the end of the request's first line. The rest of the request doesn't matter here.
    fileprivate func readLine(limit: Int) async throws -> String {
        var line = Data()
        while line.count < limit {
            let byte = try await read(1)
            if byte == Data("\r".utf8) || byte == Data("\n".utf8) { return String(decoding: line, as: UTF8.self) }
            line += byte
        }
        throw POSIXError(.EMSGSIZE)
    }

    fileprivate func write(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }
}

public enum LocalNetwork {
    /// The name this Mac answers to on the local network, whatever its address becomes.
    public static var name: String? { SCDynamicStoreCopyLocalHostName(nil).map { "\($0).local" } }

    /// This Mac's IPv4 addresses on Wi-Fi and Ethernet. VPN tunnels don't count.
    static func addresses() -> [String] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return [] }
        defer { freeifaddrs(first) }

        var found: [String] = []
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = entry.pointee
            guard let address = interface.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                interface.ifa_flags & UInt32(IFF_UP | IFF_RUNNING) == UInt32(IFF_UP | IFF_RUNNING),
                String(cString: interface.ifa_name).hasPrefix("en")
            else { continue }
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(
                address, socklen_t(address.pointee.sa_len), &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0
            else { continue }
            let host = String(decoding: text.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            if !host.hasPrefix("169.254.") { found.append(host) }
        }
        return Array(found.prefix(4))
    }
}
