import XCTest
import AVFoundation
import Network
@testable import VocalFlow

/// A local stand-in for AgentPanda's `/panda/listen`: counts each connection's audio bytes and, on
/// `CloseStream`, answers "bytes N" as a final result and closes the socket, like Deepgram.
private final class FakeListenServer {
    /// `answer`: the result comes on CloseStream, then the socket closes. `finalizeFirst`: like
    /// Deepgram, `Finalize` gets the last result marked `from_finalize`, and the close comes late.
    enum Mode { case answer, interimOnly, finalizeFirst }

    private var listener: NWListener!
    private let queue = DispatchQueue(label: "fake-listen")
    private let lock = NSLock()
    private var connections: [NWConnection] = []
    private var _handshakes = 0
    /// Network.framework answers a refused handshake "400" but leaves the socket open; a real
    /// server closes it. These refused sockets get closed once they're up.
    private var refusedToClose = 0
    var openDelay: TimeInterval = 0
    var rejectHandshakes = 0
    var mode = Mode.answer
    var handshakes: Int { lock.withLock { _handshakes } }
    private(set) var port: UInt16 = 0

    init() throws {
        let websocket = NWProtocolWebSocket.Options()
        websocket.autoReplyPing = true
        websocket.setClientRequestHandler(queue) { [weak self] _, _ in
            guard let self else { return .init(status: .reject, subprotocol: nil) }
            let (reject, delay) = self.lock.withLock { () -> (Bool, TimeInterval) in
                self._handshakes += 1
                let reject = self._handshakes <= self.rejectHandshakes
                if reject { self.refusedToClose += 1 }
                return (reject, self.openDelay)
            }
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
            return .init(status: reject ? .reject : .accept, subprotocol: nil)
        }
        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(websocket, at: 0)
        parameters.requiredInterfaceType = .loopback
        listener = try NWListener(using: parameters, on: .any)
        listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }

        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.signal() }
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success, let port = listener.port?.rawValue else {
            throw NSError(domain: "FakeListenServer", code: 1)
        }
        self.port = port
    }

    func stop() {
        listener.cancel()
        lock.withLock { connections }.forEach { $0.cancel() }
    }

    private final class Count { var bytes = 0 }

    private func serve(_ connection: NWConnection) {
        lock.withLock { connections.append(connection) }
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection, case .ready = state else { return }
            let refused = self.lock.withLock { () -> Bool in
                guard self.refusedToClose > 0 else { return false }
                self.refusedToClose -= 1
                return true
            }
            if refused { connection.cancel() }
        }
        connection.start(queue: queue)
        receive(connection, Count())
    }

    private func receive(_ connection: NWConnection, _ count: Count) {
        connection.receiveMessage { [weak self] data, context, _, error in
            guard let self else { return }
            let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            switch metadata?.opcode {
            case .binary:
                count.bytes += data?.count ?? 0
            case .text where self.mode == .finalizeFirst
                    && data.map({ String(decoding: $0, as: UTF8.self) }) == #"{"type":"Finalize"}"#:
                self.send(connection, #"{"channel":{"alternatives":[{"transcript":"bytes \#(count.bytes)"}]},"is_final":true,"from_finalize":true}"#, thenClose: false)
            case .text where data.map({ String(decoding: $0, as: UTF8.self) }) == #"{"type":"CloseStream"}"#:
                switch self.mode {
                case .finalizeFirst:
                    // Deepgram's close comes ~0.5 s after the finalized result; make it slow here.
                    self.queue.asyncAfter(deadline: .now() + 3) {
                        self.send(connection, #"{"type":"Metadata"}"#, thenClose: true)
                    }
                case .answer:
                    self.send(connection, #"{"channel":{"alternatives":[{"transcript":"bytes \#(count.bytes)"}]},"is_final":true,"speech_final":true}"#, thenClose: true)
                case .interimOnly:
                    self.send(connection, #"{"channel":{"alternatives":[{"transcript":"a last guess"}]},"is_final":false}"#, thenClose: false)
                }
            default:
                break
            }
            if error == nil { self.receive(connection, count) }
        }
    }

    private func send(_ connection: NWConnection, _ json: String, thenClose: Bool) {
        let text = NWProtocolWebSocket.Metadata(opcode: .text)
        connection.send(content: Data(json.utf8), contentContext: .init(identifier: "result", metadata: [text]),
                        isComplete: true, completion: .contentProcessed { _ in
            guard thenClose else { return }
            let close = NWProtocolWebSocket.Metadata(opcode: .close)
            close.closeCode = .protocolCode(.normalClosure)
            connection.send(content: nil, contentContext: .init(identifier: "close", metadata: [close]),
                            isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
        })
    }
}

final class DictationStreamTests: XCTestCase {
    private var server: FakeListenServer!
    private var service: DeepgramService!
    private var errors: [String] = []
    private let savedFinish = DeepgramService.finishTimeout
    private let savedConnect = DeepgramService.connectTimeout

    override func setUpWithError() throws {
        server = try FakeListenServer()
        service = DeepgramService(backend: PandaBackend(baseURL: URL(string: "http://127.0.0.1:\(server.port)")!))
        errors = []
        service.onConnectionError = { [weak self] in self?.errors.append($0) }
    }

    override func tearDown() {
        server.stop()
        DeepgramService.finishTimeout = savedFinish
        DeepgramService.connectTimeout = savedConnect
    }

    /// 0.1 s of 16-kHz mono Int16 audio: 3,200 bytes.
    private func chunk() -> AVAudioPCMBuffer {
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1_600)!
        buffer.frameLength = 1_600
        return buffer
    }

    private func press(chunks: Int) -> DictationStream {
        let stream = service.beginSession()
        service.connect(stream, token: "token", model: "nova-3", language: "en")
        for _ in 0..<chunks { service.sendAudio(chunk(), to: stream) }
        return stream
    }

    /// Releases the key and waits for the words.
    private func release(_ stream: DictationStream, timeout: TimeInterval = 10) -> String? {
        let done = expectation(description: "words")
        var words: String?
        Task {
            words = await service.closeStream(stream)
            done.fulfill()
        }
        wait(for: [done], timeout: timeout)
        return words
    }

    func testReleasingBeforeTheSocketOpensKeepsEveryWord() {
        server.openDelay = 0.8 // the server's sign-in check is slow
        let stream = press(chunks: 10)
        // All 32,000 bytes reach the server before the close signal, not after it.
        XCTAssertEqual(release(stream), "bytes 32000")
        XCTAssertEqual(errors, [])
    }

    func testAudioDuringAnOpenSocketAlsoArrives() {
        let stream = press(chunks: 3)
        Thread.sleep(forTimeInterval: 0.5) // open by now
        for _ in 0..<2 { service.sendAudio(chunk(), to: stream) }
        XCTAssertEqual(release(stream), "bytes 16000")
    }

    func testAFailedHandshakeIsRetriedWithTheBufferedAudio() {
        server.rejectHandshakes = 1
        let stream = press(chunks: 5)
        XCTAssertEqual(release(stream), "bytes 16000")
        XCTAssertEqual(server.handshakes, 2)
        XCTAssertEqual(errors, [])
    }

    func testGivesUpAfterOneRetryAndSaysSo() {
        server.rejectHandshakes = 10
        let stream = press(chunks: 5)
        XCTAssertEqual(release(stream), "")
        XCTAssertEqual(server.handshakes, DeepgramService.maxAttempts)
        let reported = expectation(description: "error shown")
        DispatchQueue.main.async { reported.fulfill() }
        wait(for: [reported], timeout: 2)
        XCTAssertEqual(errors.count, 1)
    }

    func testANewPressDoesntCutOffTheOneStillFinishing() {
        server.openDelay = 0.5
        let first = press(chunks: 5)
        let firstDone = expectation(description: "first words")
        var firstWords: String?
        Task {
            firstWords = await service.closeStream(first)
            firstDone.fulfill()
        }
        Thread.sleep(forTimeInterval: 0.05) // the key-up runs before the next key-down
        let second = press(chunks: 3) // pressed again while the first is still on its way
        XCTAssertEqual(release(second), "bytes 9600")
        wait(for: [firstDone], timeout: 10)
        XCTAssertEqual(firstWords, "bytes 16000")
    }

    func testCancelEndsAWaitingRelease() {
        server.openDelay = 1.5
        let stream = press(chunks: 2)
        let done = expectation(description: "released")
        var words: String?
        Task {
            words = await service.closeStream(stream)
            done.fulfill()
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { self.service.cancel(stream) }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(words, "")
    }

    func testTheFinalizedResultIsDeliveredWithoutWaitingForTheClose() {
        server.mode = .finalizeFirst
        let stream = press(chunks: 4)
        Thread.sleep(forTimeInterval: 0.4) // open by now
        let started = Date()
        XCTAssertEqual(release(stream), "bytes 12800")
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.5, "the 3 s close is not waited for")
    }

    func testAHungSocketStillDeliversTheLastGuess() {
        DeepgramService.finishTimeout = 0.6
        server.mode = .interimOnly
        let stream = press(chunks: 2)
        Thread.sleep(forTimeInterval: 0.4) // open by now
        XCTAssertEqual(release(stream, timeout: 5), "a last guess")
    }
}
