import CryptoKit
import Foundation

/// The secret a Mac shares with its phones. Everything else derives from it; see PROTOCOL.md.
public struct PairKey: Equatable, Sendable {
    public enum Purpose: String, Sendable {
        case meta, thumb, blob, device, offer, reply, push
    }

    public let bytes: Data
    /// Names the channel on the relay.
    public let channel: String
    /// Proves to the relay that we belong to the channel.
    public let token: String
    private let sealKey: SymmetricKey

    public init() {
        self.init(bytes: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })!
    }

    public init?(bytes: Data) {
        guard bytes.count == 32 else { return nil }
        let input = SymmetricKey(data: bytes)
        func derive(_ info: String, _ count: Int) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: input, info: Data("shoooot/v1/\(info)".utf8), outputByteCount: count)
        }
        self.bytes = bytes
        channel = derive("channel", 16).withUnsafeBytes { $0.map { String(format: "%02x", $0) }.joined() }
        token = derive("token", 32).withUnsafeBytes { Data($0) }.base64URL
        sealKey = derive("seal", 32)
    }

    public func seal(_ plaintext: Data, _ purpose: Purpose, _ context: String) throws -> Data {
        try AES.GCM.seal(plaintext, using: sealKey, authenticating: Self.label(purpose, context)).combined!
    }

    public func open(_ box: Data, _ purpose: Purpose, _ context: String) throws -> Data {
        try AES.GCM.open(.init(combined: box), using: sealKey, authenticating: Self.label(purpose, context))
    }

    private static func label(_ purpose: Purpose, _ context: String) -> Data {
        Data("shoooot/v1/\(purpose.rawValue)/\(context)".utf8)
    }

    /// The address shown as a QR code. Any camera can open it: the relay, or this Mac if there is
    /// none, answers with a page for installing the app and pairing. The key is after the `#`,
    /// which browsers never send.
    public func pairLink(macName: String, hosts: [String], port: UInt16, relay: URL? = nil) -> String {
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        func encode(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: plain) ?? "" }
        let page = relay?.absoluteString ?? "http://\(hosts.first ?? "localhost"):\(port)"
        return "\(page)/#v=1&k=\(bytes.base64URL)&h=\(encode(hosts.joined(separator: ",")))&p=\(port)"
            + "&n=\(encode(macName))" + (relay.map { "&r=\(encode($0.absoluteString))" } ?? "")
    }
}

extension Data {
    public var base64URL: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
