import CShoooootFar
import Foundation

/// Where phones on other networks come in. The work is done by the bridge in `far/`.
final class FarDoor: @unchecked Sendable {
    /// Only used on `queue`, so that it's never closed in the middle of something.
    private var handle: UnsafeMutableRawPointer?
    private let queue = DispatchQueue(label: "com.shoooot.far")

    /// Passes them on to `port` on this Mac. Nil if it can't.
    static func open(key: PairKey, port: UInt16) async -> FarDoor? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning: FarDoor(key: key, port: port)) }
        }
    }

    private init?(key: PairKey, port: UInt16) {
        handle = key.farSecret.withUnsafeBytes { secret in
            key.farPass.withUnsafeBytes { pass in
                shoooot_far_start(
                    secret.bindMemory(to: UInt8.self).baseAddress!, pass.bindMemory(to: UInt8.self).baseAddress!, port)
            }
        }
        if handle == nil { return nil }
    }

    /// Whether phones can find it at the moment. Takes a few seconds to say no.
    func isReachable() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.handle.map { shoooot_far_is_reachable($0, 4000) } ?? false) }
        }
    }

    func close() {
        queue.async {
            if let handle = self.handle { shoooot_far_stop(handle) }
            self.handle = nil
        }
    }
}
