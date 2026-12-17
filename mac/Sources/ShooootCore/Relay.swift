import Foundation

public enum RelayError: Error, Equatable, LocalizedError {
    case status(Int, String)
    case notShoooot

    public var errorDescription: String? {
        switch self {
        case .status(401, _): "The relay doesn't recognise this Mac. Reset pairing to start fresh."
        case .status(429, _): "The relay is busy. Trying again shortly."
        case .status(let code, _): "The relay answered with an error (\(code))."
        case .notShoooot: "That address isn't a Shoooot relay."
        }
    }
}

public enum RelayAddress {
    /// Accepts what people type. Plain http is only for a relay on this machine or network.
    public static func parse(_ text: String) -> URL? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return nil }
        if !text.contains("://") { text = (isLocal(text) ? "http://" : "https://") + text }
        guard let parts = URLComponents(string: text), let host = parts.host, !host.isEmpty else { return nil }
        guard parts.scheme == "https" || (parts.scheme == "http" && isLocal(host)) else { return nil }
        var origin = URLComponents()
        origin.scheme = parts.scheme
        origin.host = host
        origin.port = parts.port
        return origin.url
    }

    private static func isLocal(_ address: String) -> Bool {
        let host = address.split(separator: ":").first.map(String.init) ?? address
        if host == "localhost" || host.hasSuffix(".local") { return true }
        let octets = host.split(separator: ".").compactMap { UInt8($0) }
        guard octets.count == 4 else { return false }
        return octets[0] == 10 || octets[0] == 127 || (octets[0] == 192 && octets[1] == 168)
            || (octets[0] == 172 && (16...31).contains(octets[1]))
    }
}

/// The relay's HTTP API, as the Mac uses it.
struct Relay: Sendable {
    let base: URL
    let key: PairKey
    let session: URLSession

    init(base: URL, key: PairKey) {
        self.base = base
        self.key = key
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration)
    }

    func createChannel() async throws { _ = try await send("PUT", "") }
    func deleteChannel() async throws { _ = try await send("DELETE", "") }
    func remove(_ id: String) async throws { _ = try await send("DELETE", "/items/\(id)") }

    /// Downloads an item's sealed bytes, which may still be on their way up from the phone.
    func blob(_ id: String, size: Int, progress: @escaping @Sendable (Double) -> Void) async throws -> Data {
        var request = request("GET", "/items/\(id)/blob")
        // The pace is set by the phone's signal, so allow for a long gap.
        request.timeoutInterval = 60
        let task = session.dataTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                task.delegate = Download(size: size, progress: progress) { result in continuation.resume(with: result) }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func items() async throws -> [RemoteItem] {
        struct List: Decodable { let items: [RemoteItem] }
        return try JSONDecoder().decode(List.self, from: try await send("GET", "/items")).items
    }

    func socket() -> URLSessionWebSocketTask {
        var request = request("GET", "/socket")
        var parts = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
        parts.scheme = parts.scheme == "http" ? "ws" : "wss"
        request.url = parts.url
        // For a socket this is an idle limit. The heartbeat is well inside it.
        request.timeoutInterval = 90
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = 2 * 1024 * 1024
        return task
    }

    private func request(_ method: String, _ path: String) -> URLRequest {
        var request = URLRequest(url: URL(string: "\(base.absoluteString)/v1/channels/\(key.channel)\(path)")!)
        request.httpMethod = method
        request.setValue("Bearer \(key.token)", forHTTPHeaderField: "Authorization")
        return request
    }

    private func send(_ method: String, _ path: String) async throws -> Data {
        let (data, response) = try await session.data(for: request(method, path))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            struct Failure: Decodable { let error: String }
            guard let failure = try? JSONDecoder().decode(Failure.self, from: data) else {
                throw status >= 500 ? RelayError.status(status, "") : RelayError.notShoooot
            }
            throw RelayError.status(status, failure.error)
        }
        return data
    }
}

/// Collects one response as it arrives. URLSession calls it on one queue, one call at a time.
private final class Download: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let size: Int
    private let progress: @Sendable (Double) -> Void
    private let finish: (Result<Data, Error>) -> Void
    private var data = Data()
    private var reported = 0.0

    init(size: Int, progress: @escaping @Sendable (Double) -> Void, finish: @escaping (Result<Data, Error>) -> Void) {
        self.size = size
        self.progress = progress
        self.finish = finish
        data.reserveCapacity(size)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        self.data.append(data)
        let now = Double(self.data.count) / Double(max(size, 1))
        if now - reported >= 0.03 {
            reported = now
            progress(now)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        if let error {
            finish(.failure(error))
        } else if status != 200 {
            finish(.failure(RelayError.status(status, "")))
        } else if data.count != size {
            finish(.failure(URLError(.networkConnectionLost)))
        } else {
            finish(.success(data))
        }
    }
}
