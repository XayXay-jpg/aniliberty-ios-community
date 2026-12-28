import Foundation
import Network

/// AVFoundation requests HLS over HTTP. Expose one private, fixed playlist
/// on loopback, backed by either an offline import or verified CDN segments.
final class HLSStagingServer {
    private let queue = DispatchQueue(label: "top.anilibria.hls.import", qos: .utility)
    private let listener: NWListener
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private let prefix = "/\(UUID().uuidString)/"

    private let playback: HLSPlaybackSource?

    init(playback: HLSPlaybackSource? = nil) throws {
        self.playback = playback
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws -> URL {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            connection.start(queue: self.queue)
            let timeout: Double = self.playback == nil ? 15 : 60
            self.queue.asyncAfter(deadline: .now() + timeout) { [weak connection] in connection?.cancel() }
            self.receive(connection, header: Data())
        }
        let port: NWEndpoint.Port = try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    if let port = listener.port { continuation.resume(returning: port) }
                    else { continuation.resume(throwing: URLError(.cannotConnectToHost)) }
                case .failed(let error), .waiting(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: queue)
        }
        guard let url = URL(string: "http://127.0.0.1:\(port.rawValue)\(prefix)index.m3u8") else {
            throw URLError(.badURL)
        }
        return url
    }

    deinit {
        listener.cancel()
        if let playback { Task { await playback.close() } }
        let folder = directory
        queue.async { try? FileManager.default.removeItem(at: folder) }
    }

    private func receive(_ connection: NWConnection, header: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] bytes, _, end, error in
            guard let self, error == nil, let bytes, header.count + bytes.count <= 8192 else {
                connection.cancel()
                return
            }
            let request = header + bytes
            guard let text = String(data: request, encoding: .utf8), text.contains("\r\n\r\n") else {
                if end { connection.cancel() } else { self.receive(connection, header: request) }
                return
            }
            let fields = text.split(separator: " ", maxSplits: 2)
            guard fields.count == 3, fields[0] == "GET" || fields[0] == "HEAD",
                  fields[1].hasPrefix(self.prefix) else { connection.cancel(); return }
            let name = String(fields[1].dropFirst(self.prefix.count))
            let playlist = name == "index.m3u8"
            guard playlist || (name.hasSuffix(".ts") && UInt(name.dropLast(3)) != nil) else {
                connection.cancel()
                return
            }
            let head = fields[0] == "HEAD"
            if let playback = self.playback {
                let task = Task {
                    do {
                        let data = try await playback.data(for: name)
                        try Task.checkCancellation()
                        Self.respond(connection, data: data, playlist: playlist, head: head)
                    } catch {
                        // Never invent an empty media segment or skip ahead.
                        connection.cancel()
                    }
                }
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .cancelled, .failed: task.cancel()
                    default: break
                    }
                }
            } else if let data = try? Data(contentsOf: self.directory.appendingPathComponent(name), options: .mappedIfSafe) {
                Self.respond(connection, data: data, playlist: playlist, head: head)
            } else {
                connection.cancel()
            }
        }
    }

    private static func respond(_ connection: NWConnection, data: Data, playlist: Bool, head: Bool) {
        let type = playlist ? "application/vnd.apple.mpegurl" : "video/mp2t"
        let headers = "HTTP/1.1 200 OK\r\nContent-Type: \(type)\r\nContent-Length: \(data.count)\r\nConnection: close\r\n\r\n"
        var response = Data(headers.utf8)
        if !head { response.append(data) }
        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
    }
}
