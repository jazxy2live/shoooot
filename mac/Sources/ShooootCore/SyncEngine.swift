import Foundation
import Network
import Observation
import os

/// Takes in whatever phones send: straight over the LAN, and through a relay if there is one.
@MainActor @Observable
public final class SyncEngine {
    public enum Status: Equatable, Sendable {
        case connecting
        case online
        case offline(String)
    }

    public private(set) var status = Status.connecting
    /// Where phones can reach this Mac, for the pairing code.
    public private(set) var hosts: [String] = []
    public private(set) var port: UInt16?
    /// Whether phones on other networks can get here too.
    public private(set) var isReachableFromAfar = false

    /// The phone that is listening right now, if one is.
    public private(set) var phone: String?
    /// What is going the other way, until the phone has it.
    public let outgoing: Shelf

    /// Something reached the phone, or couldn't be kept there.
    @ObservationIgnored public var onDelivery: (ItemMeta, _ kept: Bool) -> Void = { _, _ in }
    /// Something is on its way.
    @ObservationIgnored public var onIncoming: () -> Void = {}
    /// Something is here. Its file may still be coming, if it's coming through the relay.
    @ObservationIgnored public var onArrival: (ShelfItem) -> Void = { _ in }
    @ObservationIgnored public var onDevice: (String) -> Void = { _ in }

    @ObservationIgnored private let shelf: Shelf
    @ObservationIgnored private let key: PairKey
    @ObservationIgnored private let site: URL?
    @ObservationIgnored private let isOpenToFar: Bool
    @ObservationIgnored private let relay: Relay?
    @ObservationIgnored private var receiver: LANReceiver?
    @ObservationIgnored private var far: FarDoor?
    @ObservationIgnored private var line: PhoneLine?
    @ObservationIgnored private var errand: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var socket: URLSessionWebSocketTask?
    @ObservationIgnored private var lastHeard = Date.now
    @ObservationIgnored private var downloads: Set<String> = []
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var napping: Task<Void, Never>?
    @ObservationIgnored private let monitor = NWPathMonitor()
    private static let log = Logger(subsystem: "com.shoooot.mac", category: "sync")

    public init(shelf: Shelf, outgoing: Shelf, key: PairKey, site: URL? = nil, relay: URL? = nil, isOpenToFar: Bool = false) {
        self.isOpenToFar = isOpenToFar
        self.shelf = shelf
        self.outgoing = outgoing
        self.key = key
        self.site = site
        self.relay = relay.map { Relay(base: $0, key: key) }
    }

    public var hasRelay: Bool { relay != nil }

    /// Why nothing can get here right now, if that's so. One way in is enough.
    public var problem: String? {
        if port != nil, !hosts.isEmpty { return nil }
        if case .offline(let reason) = status { return reason }
        return nil
    }

    public func start() {
        hosts = LocalNetwork.addresses()
        tasks.append(Task { await listen() })
        if let relay { tasks.append(Task { await stayConnected(to: relay) }) }
        tasks.append(Task { [shelf, outgoing] in
            while !Task.isCancelled {
                shelf.prune()
                outgoing.prune()
                try? await Task.sleep(for: .seconds(30))
            }
        })
        monitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor in self?.networkChanged() }
        }
        monitor.start(queue: .global())
    }

    public func stop() {
        monitor.cancel()
        for task in tasks { task.cancel() }
        tasks = []
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        napping?.cancel()
        line?.hangUp()
        if let receiver { Task { await receiver.stop() } }
        far?.close()
        far = nil
    }

    /// Reconnects now instead of waiting. Call after the Mac wakes.
    public func reconnect() {
        socket?.cancel(with: .goingAway, reason: nil)
        napping?.cancel()
    }

    public func remove(_ ids: [String]) {
        shelf.remove(ids)
        guard let relay else { return }
        // If this fails, reconciling sees the ids were removed and tries again.
        Task { for id in ids { try? await relay.remove(id) } }
    }

    /// Deletes everything this pairing has on the relay.
    public func deleteChannel() async throws {
        guard let relay else { return }
        do {
            try await relay.deleteChannel()
        } catch RelayError.status(404, _) {}
    }

    // LAN

    private func listen() async {
        let receiver = LANReceiver(
            key: key,
            site: site,
            onDevice: { [weak self] name in await self?.meet(name) },
            onPhone: { [weak self] line in await self?.serve(line) },
            onOffer: { [weak self] offer in await self?.consider(offer) ?? .no },
            onBlob: { [weak self] offer, box in await self?.take(offer, box) ?? false }
        )
        do {
            port = try await receiver.start()
            guard !Task.isCancelled else { return await receiver.stop() }
            self.receiver = receiver
            checkNetwork()
            await openFarDoor()
        } catch {
            Self.log.error("LAN receiver didn't start: \(error)")
            if relay == nil { status = .offline("Something is stopping Shoooot from listening for your phone.") }
        }
    }

    /// Lets phones in from other networks too. They arrive at the same port as the ones on this one.
    private func openFarDoor() async {
        guard isOpenToFar, let port else { return }
        guard let far = await FarDoor.open(key: key, port: port) else {
            return Self.log.error("Phones on other networks can't get here")
        }
        guard !Task.isCancelled else { return far.close() }
        self.far = far
        while !Task.isCancelled {
            isReachableFromAfar = await far.isReachable()
            try? await Task.sleep(for: .seconds(isReachableFromAfar ? 30 : 3))
        }
    }

    private func meet(_ name: String) { onDevice(name) }

    // To the phone

    /// Sends something to the phone now, or as soon as it's around.
    public func send(_ meta: ItemMeta, _ file: Data?) async throws {
        let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        outgoing.accept(id: id, meta: meta, thumb: nil, arrivedAt: .now, expiresAt: .now + Shelf.lifetime)
        if let file { _ = try await outgoing.store(file, for: id) }
        wake()
    }

    /// Runs for as long as a phone stays on the line.
    private func serve(_ line: PhoneLine) async {
        // The same phone calling again, usually after changing networks.
        self.line?.hangUp()
        self.line = line
        phone = line.name
        wake()
        let ear = Task {
            await line.listen()
            // Finds out below that the line is dead.
            if self.line === line { wake() }
        }
        defer {
            line.hangUp()
            ear.cancel()
            if self.line === line {
                self.line = nil
                phone = nil
            }
        }
        while self.line === line {
            do {
                if let item = outgoing.items.last(where: \.isReady) {
                    let file = item.hasFile ? try await Self.read(outgoing.fileURL(for: item)) : nil
                    let kept = try await line.send(item.id, item.meta, file)
                    outgoing.drop([item.id])
                    onDelivery(item.meta, kept)
                } else {
                    // A line that isn't used looks the same as one that is dead.
                    if await isIdle(for: 45) { try await line.ping() }
                }
            } catch {
                Self.log.info("The phone hung up: \(error)")
                return
            }
        }
    }

    /// Waits for something to send. Returns true if nothing turned up.
    private func isIdle(for seconds: Double) async -> Bool {
        let timer = Task {
            try await Task.sleep(for: .seconds(seconds))
            wake()
        }
        await withCheckedContinuation { continuation in
            errand?.resume()
            errand = continuation
        }
        timer.cancel()
        return !outgoing.items.contains(where: \.isReady)
    }

    private func wake() {
        errand?.resume()
        errand = nil
    }

    private nonisolated static func read(_ url: URL) async throws -> Data { try Data(contentsOf: url) }

    private func consider(_ offer: LANReceiver.Offer) -> LANReceiver.Answer {
        guard let (meta, thumb) = unseal(offer.id, offer.meta, offer.thumb) else { return .no }
        // Removed here already: say we have it, so the phone stops sending.
        if shelf.wasRemoved(offer.id) || shelf.item(offer.id)?.isReady == true { return .have }
        onIncoming()
        if meta.kind == .image || meta.kind == .file { return .go }
        guard let item = put(offer, meta, thumb) else { return .no }
        onArrival(item)
        return .have
    }

    private func take(_ offer: LANReceiver.Offer, _ box: Data) async -> Bool {
        guard let (meta, thumb) = unseal(offer.id, offer.meta, offer.thumb),
            let plain = try? await Self.open(box, id: offer.id, key: key)
        else { return false }
        // Over the relay first, or a second try: the print is out already.
        let wasAnnounced = shelf.item(offer.id) != nil
        guard put(offer, meta, thumb) != nil else { return shelf.wasRemoved(offer.id) }
        return await store(plain, for: offer.id, wasAnnounced: wasAnnounced)
    }

    private func put(_ offer: LANReceiver.Offer, _ meta: ItemMeta, _ thumb: Data?) -> ShelfItem? {
        shelf.accept(id: offer.id, meta: meta, thumb: thumb, arrivedAt: .now, expiresAt: .now + Shelf.lifetime)
    }

    private func networkChanged() {
        let now = LocalNetwork.addresses()
        guard now != hosts else { return }
        hosts = now
        checkNetwork()
        reconnect()
    }

    /// Without a relay, being on a network is all there is to being online.
    private func checkNetwork() {
        guard relay == nil, port != nil else { return }
        status = hosts.isEmpty ? .offline("Connect this Mac to Wi-Fi to receive things.") : .online
    }

    // Relay

    private func stayConnected(to relay: Relay) async {
        var failures = 0
        while !Task.isCancelled {
            do {
                try await connect(to: relay) { failures = 0 }
            } catch is CancellationError {
                return
            } catch {
                if Task.isCancelled { return }
                Self.log.info("Relay connection ended: \(error)")
                // One drop is routine. Only a second failure in a row is worth mentioning.
                status = failures == 0 ? .connecting : .offline(Self.describe(error))
            }
            failures += 1
            let pause = min(30, pow(2, Double(failures - 1)) / 2)
            let nap = Task { _ = try? await Task.sleep(for: .seconds(pause)) }
            napping = nap
            await nap.value
        }
    }

    private func connect(to relay: Relay, onOnline: () -> Void) async throws {
        try await relay.createChannel()
        let socket = relay.socket()
        self.socket = socket
        defer {
            socket.cancel(with: .goingAway, reason: nil)
            if self.socket === socket { self.socket = nil }
        }
        socket.resume()

        // The socket is open before we list, so nothing can fall between the two.
        for item in try await reconcile(with: relay) { handle(item) }
        status = .online
        onOnline()
        lastHeard = .now

        let heartbeat = Task {
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(20))
                if lastHeard.timeIntervalSinceNow < -50 { socket.cancel(with: .goingAway, reason: nil) }
                try? await socket.send(.string("ping"))
            }
        }
        defer { heartbeat.cancel() }

        while true {
            let message = try await socket.receive()
            lastHeard = .now
            if case .string(let text) = message, text != "pong" { receive(Data(text.utf8)) }
        }
    }

    private func reconcile(with relay: Relay) async throws -> [RemoteItem] {
        let remote = try await relay.items()
        let ids = Set(remote.map(\.id))
        // Still waiting for bytes that the relay has never heard of: they aren't coming.
        shelf.drop(shelf.items.filter { !$0.isReady && !ids.contains($0.id) }.map(\.id))
        return remote
    }

    private func receive(_ data: Data) {
        struct Message: Decodable {
            let type: String
            let item: RemoteItem?
            let ids: [String]?
            let device: Data?
        }
        guard let message = try? JSONDecoder().decode(Message.self, from: data) else { return }
        switch message.type {
        case "item":
            if let item = message.item { handle(item) }
        case "removed":
            if let ids = message.ids { shelf.drop(ids) }
        case "device":
            struct Device: Decodable { let name: String }
            if let box = message.device, let plain = try? key.open(box, .device, key.channel),
                let device = try? JSONDecoder().decode(Device.self, from: plain)
            {
                onDevice(device.name)
            }
        default:
            break
        }
    }

    private func handle(_ remote: RemoteItem) {
        if shelf.wasRemoved(remote.id) {
            Task { try? await relay?.remove(remote.id) }
            return
        }
        guard let (meta, thumb) = unseal(remote.id, remote.meta, remote.thumb) else { return }
        let isNew = shelf.item(remote.id) == nil
        let arrived = min(Date(timeIntervalSince1970: remote.createdAt / 1000), .now)
        let item = shelf.accept(
            id: remote.id, meta: meta, thumb: thumb, arrivedAt: arrived, expiresAt: arrived + remote.lifetime)
        guard let item else { return }
        if isNew {
            onIncoming()
            onArrival(item)
        }
        if !item.isReady { download(remote) }
    }

    /// Starts as soon as the phone does, so the two halves of the journey overlap.
    private func download(_ remote: RemoteItem) {
        let id = remote.id
        guard let relay, downloads.insert(id).inserted else { return }
        Task {
            defer { downloads.remove(id) }
            for pause in [0, 0.5, 2, 8] {
                try? await Task.sleep(for: .seconds(pause))
                guard shelf.item(id)?.isReady == false else { return }
                do {
                    let box = try await relay.blob(id, size: remote.size) { [weak self] done in
                        Task { @MainActor in self?.show(done, for: id) }
                    }
                    if await store(try await Self.open(box, id: id, key: key), for: id) { return }
                } catch RelayError.status(404, _) {
                    // The phone lost its connection. The relay says so when it tries again.
                    return shelf.progress[id] = nil
                } catch {
                    Self.log.info("Download of \(id) failed: \(error)")
                }
            }
        }
    }

    private func show(_ progress: Double, for id: String) {
        if shelf.item(id)?.isReady == false { shelf.progress[id] = progress }
    }

    // Sealed things

    /// `wasAnnounced` is false for things off the LAN, which only count as here once their file is.
    private func store(_ plain: Data, for id: String, wasAnnounced: Bool = true) async -> Bool {
        do {
            guard try await shelf.store(plain, for: id), let item = shelf.item(id) else { return false }
            if !wasAnnounced { onArrival(item) }
            return true
        } catch {
            Self.log.error("Couldn't store \(id): \(error)")
            return false
        }
    }

    private nonisolated static func open(_ box: Data, id: String, key: PairKey) async throws -> Data {
        try key.open(box, .blob, id)
    }

    private func unseal(_ id: String, _ meta: Data, _ thumb: Data?) -> (ItemMeta, Data?)? {
        guard let plain = try? key.open(meta, .meta, id),
            let decoded = try? JSONDecoder().decode(ItemMeta.self, from: plain)
        else { return nil }
        return (decoded, thumb.flatMap { try? key.open($0, .thumb, id) })
    }

    private static func describe(_ error: Error) -> String {
        if let error = error as? RelayError { return error.localizedDescription }
        switch (error as? URLError)?.code {
        case .notConnectedToInternet: return "This Mac is offline."
        case .cannotFindHost, .dnsLookupFailed: return "Can't find the relay. Check its address."
        default: return "Can't reach the relay. Trying again."
        }
    }
}
