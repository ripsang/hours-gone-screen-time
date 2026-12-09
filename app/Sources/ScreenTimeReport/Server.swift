import Foundation
import Network

struct Request {
    let method: String
    let path: String
    let headers: [String: String]  // names in lower case
    let body: Data
}

struct Response {
    var status = 200
    var type = "text/html; charset=utf-8"
    var body: Data

    init(status: Int = 200, type: String = "text/html; charset=utf-8", body: String = "") {
        self.status = status
        self.type = type
        self.body = Data(body.utf8)
    }
}

/// A minimal HTTP/1.1 server for 127.0.0.1.
final class Server {
    private let handler: (Request) -> Response
    private var listener: NWListener?

    init(handler: @escaping (Request) -> Response) {
        self.handler = handler
    }

    /// Listen on the first free port from `port`. Returns the port, or nil if none is free.
    func start(port: UInt16, tries: Int = 20) -> UInt16? {
        for candidate in port..<(port + UInt16(tries)) {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(
                host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: candidate)!
            )
            guard let listener = try? NWListener(using: parameters) else { continue }
            let ready = DispatchSemaphore(value: 0)
            var ok = false
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: ok = true; ready.signal()
                case .failed, .cancelled: ready.signal()
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in self?.serve(connection, received: Data()) }
            listener.start(queue: .global())
            ready.wait()
            if ok {
                self.listener = listener
                return candidate
            }
            listener.cancel()
        }
        return nil
    }

    /// Read until the whole request has arrived: the head, then `Content-Length` bytes of body.
    private func serve(_ connection: NWConnection, received: Data) {
        if received.isEmpty { connection.start(queue: .global()) }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, _, _ in
            guard let self, let data else { connection.cancel(); return }
            let buffer = received + data
            switch Server.parse(buffer) {
            case .some(let request): self.respond(to: request, on: connection)
            case .none where buffer.count < 1_000_000: self.serve(connection, received: buffer)
            case .none: connection.cancel()
            }
        }
    }

    /// The request, or nil when more bytes must arrive.
    static func parse(_ buffer: Data) -> Request? {
        guard let split = buffer.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: buffer[..<split.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let line = head[0].split(separator: " ")
        guard line.count >= 2 else { return Request(method: "", path: "", headers: [:], body: Data()) }
        var headers: [String: String] = [:]
        for field in head.dropFirst() {
            if let colon = field.firstIndex(of: ":") {
                headers[field[..<colon].lowercased()] = field[field.index(after: colon)...]
                    .trimmingCharacters(in: .whitespaces)
            }
        }
        let body = buffer[split.upperBound...]
        guard body.count >= (Int(headers["content-length"] ?? "") ?? 0) else { return nil }
        return Request(method: String(line[0]), path: String(line[1]).components(separatedBy: "?")[0],
                       headers: headers, body: Data(body))
    }

    private func respond(to request: Request, on connection: NWConnection) {
        let response = handler(request)
        let head = "HTTP/1.1 \(response.status) OK\r\nContent-Type: \(response.type)\r\n"
            + "Content-Length: \(response.body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + response.body, contentContext: .finalMessage,
                        isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
    }
}
