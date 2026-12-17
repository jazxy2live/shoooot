import AppKit
import Observation
import ShooootCore

/// Settings, pairing, and the pieces that depend on them.
@MainActor @Observable
final class AppModel {
    let shelf: Shelf
    /// On its way to the phone.
    let outgoing: Shelf
    private(set) var engine: SyncEngine?
    private(set) var key: PairKey
    /// Names of phones that have paired, newest last.
    private(set) var phones: [String]
    /// Set for as long as the pairing window should celebrate a new phone.
    var justPaired: String?

    /// Arrivals nobody has looked at yet.
    var unseen = 0
    var selection: Set<String> = []

    @ObservationIgnored var onIncoming: () -> Void = {}
    @ObservationIgnored var onArrival: (ShelfItem) -> Void = { _ in }
    @ObservationIgnored var onDelivery: (ItemMeta, _ kept: Bool) -> Void = { _, _ in }

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private let keyFile: URL

    /// Put there by scripts/build-app.sh once relay/deploy.sh has run.
    static let relay = (Bundle.main.object(forInfoDictionaryKey: "ShooootRelay") as? String).flatMap(RelayAddress.parse)

    nonisolated static let macName = Host.current().localizedName ?? "Mac"

    init() throws {
        let files = FileManager.default
        let support = try files.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appending(path: "Shoooot")
        // Caches rather than /tmp: private to this user, survives a restart, and has no spaces in
        // its path, which keeps files easy to drop into a terminal.
        let caches = try files.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appending(path: "Shoooot")
        try files.createDirectory(at: support, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        keyFile = support.appending(path: "pair.key")
        shelf = try Shelf(root: caches)
        outgoing = try Shelf(root: caches.appending(path: "outgoing"))
        if let saved = (try? Data(contentsOf: keyFile)).flatMap(PairKey.init(bytes:)) {
            key = saved
        } else {
            let fresh = PairKey()
            try Self.save(fresh, to: keyFile)
            key = fresh
        }
        phones = defaults.stringArray(forKey: "phones") ?? []
        startEngine()
    }

    var isPaired: Bool { !phones.isEmpty || isPhoneListening }

    /// What to call the phone things go to.
    var phoneName: String { engine?.phone ?? phones.last ?? "your phone" }
    var isPhoneListening: Bool { engine?.phone != nil }

    func send(_ parcel: Parcel) async throws { try await engine?.send(parcel.meta, parcel.file) }

    /// The setup page that works from any network. Without internet, this Mac has one of its own.
    private static let site = "https://jazxy2live.github.io/shoooot/app/"

    /// Nil until this Mac is on a network and listening.
    var pairLink: String? {
        guard let engine, let port = engine.port, !engine.hosts.isEmpty || engine.isReachableFromAfar else { return nil }
        return key.pairLink(
            macName: Self.macName, hosts: engine.hosts + [LocalNetwork.name].compactMap(\.self), port: port,
            site: engine.isReachableFromAfar ? Self.site : nil, relay: Self.relay)
    }

    /// Forgets every phone, makes a new key, and empties the shelf.
    func resetPairing() throws {
        if let engine {
            engine.stop()
            // If the relay can't be reached, what's there expires by itself within a day.
            Task { try? await engine.deleteChannel() }
        }
        key = PairKey()
        try Self.save(key, to: keyFile)
        setPhones([])
        shelf.clear()
        outgoing.clear()
        startEngine()
    }

    func remove(_ items: [ShelfItem]) {
        let ids = items.map(\.id)
        selection.subtract(ids)
        if let engine { engine.remove(ids) } else { shelf.remove(ids) }
    }

    private func startEngine() {
        engine?.stop()
        engine = nil
        let engine = SyncEngine(
            shelf: shelf, outgoing: outgoing, key: key, site: Bundle.main.url(forResource: "web", withExtension: nil), relay: Self.relay,
            isOpenToFar: true)
        engine.onIncoming = { [weak self] in self?.onIncoming() }
        engine.onArrival = { [weak self] item in
            self?.unseen += 1
            self?.onArrival(item)
        }
        engine.onDelivery = { [weak self] in self?.onDelivery($0, $1) }
        engine.onDevice = { [weak self] name in
            guard let self else { return }
            setPhones(phones.filter { $0 != name } + [name])
            justPaired = name
        }
        engine.start()
        self.engine = engine
    }

    private func setPhones(_ names: [String]) {
        phones = names
        defaults.set(names, forKey: "phones")
    }

    private static func save(_ key: PairKey, to url: URL) throws {
        try key.bytes.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
