import XCTest
import CryptoKit
import Network
@testable import VocalFlow

/// A stand-in for AgentPanda's `/panda/listen` that refuses the first `refusals` handshakes with a real
/// HTTP 401 (as the server does when its sign-in check can't reach the auth backend), then accepts
/// the WebSocket upgrade and sends one final transcript line.
private final class FlakyAuthServer {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "flaky-auth")
    private let lock = NSLock()
    private var _handshakes = 0
    private var connections: [NWConnection] = []
    let refusals: Int
    /// The whole HTTP response a refused handshake gets.
    let refusal: String
    var handshakes: Int { lock.withLock { _handshakes } }
    let port: UInt16

    static let unauthorized = "HTTP/1.1 401 Unauthorized\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}"

    init(refusals: Int, refusal: String = FlakyAuthServer.unauthorized) throws {
        self.refusals = refusals
        self.refusal = refusal
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        listener = try NWListener(using: parameters, on: .any)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        var serve: ((NWConnection) -> Void)?
        listener.newConnectionHandler = { serve?($0) }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success, let port = listener.port?.rawValue else {
            throw NSError(domain: "FlakyAuthServer", code: 1)
        }
        self.port = port
        serve = { [weak self] in self?.serve($0) }
    }

    func stop() {
        listener.cancel()
        lock.withLock { connections }.forEach { $0.cancel() }
    }

    private func serve(_ connection: NWConnection) {
        lock.withLock { connections.append(connection) }
        connection.start(queue: queue)
        readRequest(connection, buffer: Data())
    }

    private func readRequest(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, done, error in
            guard let self else { return }
            var request = buffer
            if let data { request.append(data) }
            guard let text = String(data: request, encoding: .utf8), text.contains("\r\n\r\n") else {
                if error == nil, !done { self.readRequest(connection, buffer: request) }
                return
            }
            let number = self.lock.withLock { () -> Int in self._handshakes += 1; return self._handshakes }
            if number <= self.refusals {
                connection.send(content: Data(self.refusal.utf8), completion: .contentProcessed { _ in connection.cancel() })
                return
            }
            let key = text.components(separatedBy: "\r\n")
                .first { $0.lowercased().hasPrefix("sec-websocket-key:") }?
                .split(separator: ":", maxSplits: 1).last?
                .trimmingCharacters(in: .whitespaces) ?? ""
            let accept = Data(Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
            let upgrade = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"
            let result = #"{"type":"Results","channel":{"alternatives":[{"transcript":"we ship on friday","words":[]}]},"is_final":true,"start":0.5,"duration":1.2}"#
            // One unmasked text frame; payloads of 126+ bytes carry a 16-bit length.
            let payload = Data(result.utf8)
            var frame = Data([0x81])
            if payload.count < 126 {
                frame.append(UInt8(payload.count))
            } else {
                frame.append(contentsOf: [126, UInt8(payload.count >> 8), UInt8(payload.count & 0xFF)])
            }
            frame.append(payload)
            connection.send(content: Data(upgrade.utf8) + frame, completion: .contentProcessed { _ in })
            self.drain(connection)
        }
    }

    /// Keeps reading what the client sends (audio, KeepAlive) until it closes.
    private func drain(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] _, _, done, error in
            if error == nil, !done { self?.drain(connection) }
        }
    }
}

final class MeetingTranscriberAuthTests: XCTestCase {
    private func transcriber(port: UInt16) -> MeetingTranscriber {
        let backend = PandaBackend(baseURL: URL(string: "http://127.0.0.1:\(port)")!)
        backend.configure(token: { "token" })
        backend.setSignedIn(true)
        return MeetingTranscriber(label: "them",
                                  options: .init(model: "nova-3", diarize: true, language: "en", keyterms: []),
                                  backend: backend)
    }

    func testARefusedSignInCheckIsRetriedAndTheMeetingKeepsItsWords() throws {
        let server = try FlakyAuthServer(refusals: 2)
        defer { server.stop() }
        let stream = transcriber(port: server.port)
        let heard = expectation(description: "a transcript line")
        var lines: [String] = []
        var errors: [String] = []
        stream.onFinal = { text, _, _, _, _ in lines.append(text); heard.fulfill() }
        stream.onError = { errors.append($0) }
        stream.start(sessionStart: Date())
        wait(for: [heard], timeout: 15)
        stream.cancel()
        XCTAssertEqual(lines, ["we ship on friday"])
        XCTAssertEqual(server.handshakes, 3, "two refusals, then the session opens")
        XCTAssertFalse(errors.contains { $0.contains("sign in") }, "no sign-in error for a passing hiccup")
    }

    func testAPersistentRefusalStopsAndAsksToSignIn() throws {
        let server = try FlakyAuthServer(refusals: 100)
        defer { server.stop() }
        let stream = transcriber(port: server.port)
        let toldToSignIn = expectation(description: "sign-in message")
        stream.onError = { if $0.contains("sign in") { toldToSignIn.fulfill() } }
        stream.start(sessionStart: Date())
        wait(for: [toldToSignIn], timeout: 20)
        stream.cancel()
        XCTAssertEqual(server.handshakes, 4, "the first try plus three retries")
    }

    /// The day's streaming is used up (429 with Retry-After): stop and say so, no reconnects.
    func testAUsedUpDayStopsWithoutRetrying() throws {
        let body = #"{"error":"daily limit reached"}"#
        let dailyLimit = "HTTP/1.1 429 Too Many Requests\r\nRetry-After: 3600\r\nContent-Type: application/json\r\n"
            + "Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        let server = try FlakyAuthServer(refusals: 100, refusal: dailyLimit)
        defer { server.stop() }
        let stream = transcriber(port: server.port)
        let told = expectation(description: "daily limit message")
        stream.onError = { if $0.contains("used up") { told.fulfill() } }
        stream.start(sessionStart: Date())
        wait(for: [told], timeout: 10)
        Thread.sleep(forTimeInterval: 2.5) // a reconnect would have come by now
        stream.cancel()
        XCTAssertEqual(server.handshakes, 1)
    }
}
