import AppKit
import Combine
import Foundation
import Network
import os.log

private let bridgeLogger = Logger(subsystem: "com.vocalflow.app", category: "meet-extension")

/// The local link to the AgentPanda browser extension (`extension/` in this repo): a WebSocket server
/// on this Mac only (127.0.0.1 / ::1, never the network). The extension's service worker connects
/// and reports what it sees in Google Meet: who's in the call and when Meet shows each of them
/// speaking (timing only, never captions or audio). That goes into `timeline` for `SpeakerNamer`.
/// AgentPanda answers with whether it's recording, which the extension's popup shows.
///
/// Only the extension may connect: the handshake's `Origin` must be its `chrome-extension://` id.
/// Browsers always send a page's real origin with a WebSocket, so no website can talk to AgentPanda
/// through here. (Another program on this Mac could fake the header, but such a program can
/// already read everything AgentPanda can.) Network.framework doesn't close a refused handshake (the
/// socket just hangs, and even reports ready), so a connection only counts once it has said
/// hello, and one that hasn't within `helloSeconds` is closed.
@MainActor
final class MeetExtensionBridge: ObservableObject {
    /// The extension's fixed id (from the `key` in extension/manifest.json, so "Load unpacked"
    /// gives every copy the same id). Add the Chrome Web Store id here once it's published.
    /// The app's bridge (`AppDelegate` starts it; Settings shows its status).
    static let shared = MeetExtensionBridge()

    /// The unpacked developer copy (its id pinned by the manifest's `key`) and the Chrome Web Store
    /// item (id assigned by the store on 2026-12-19, publisher EazyReach).
    nonisolated static let extensionOrigins: Set<String> = [
        "chrome-extension://jegnofpmgnfllifpdpkhcokaopeocpbb",
        "chrome-extension://bmggdmojkdnlndlfmjafmjhbbplmlnlo",
    ]
    /// Must match `PANDA_PORT` in extension/background.js.
    nonisolated static let defaultPort: UInt16 = 47823
    /// The extension's Chrome Web Store page. The listing is unlisted, so only this link finds it.
    /// By id alone: the store redirects to the page whatever the name in its URL (it went from
    /// "panda-for-google-meet" to AgentPanda's).
    nonisolated static let webStoreURL = URL(string: "https://chromewebstore.google.com/detail/bmggdmojkdnlndlfmjafmjhbbplmlnlo")!

    /// "Add to Chrome": opens the Web Store page in Chrome, which is where it installs, or in the
    /// default browser when Chrome isn't on this Mac (the page then offers to get Chrome).
    static func openWebStore() {
        let workspace = NSWorkspace.shared
        if let chrome = workspace.urlForApplication(withBundleIdentifier: "com.google.Chrome") {
            workspace.open([webStoreURL], withApplicationAt: chrome, configuration: NSWorkspace.OpenConfiguration())
        } else {
            workspace.open(webStoreURL)
        }
    }
    /// Anything bigger isn't one of the extension's messages.
    private static let maximumMessageBytes = 64 * 1024
    /// What the popup may ask for.
    static let commands: Set<String> = ["start", "stop"]
    /// How much of Meet's history to keep.
    private static let historySeconds: TimeInterval = 6 * 60 * 60

    @Published private(set) var connectionCount = 0
    @Published private(set) var inMeeting = false
    @Published private(set) var meetingTitle: String?
    @Published private(set) var participantCount = 0
    @Published private(set) var lastMessageAt: Date?
    /// The extension's version, from its hello.
    @Published private(set) var extensionVersion: String?
    /// The port it actually listens on (the default unless a test asked for any free port).
    @Published private(set) var port: UInt16?
    /// A call has started in the browser (its code and title, when Meet shows them).
    var onMeetingJoined: ((_ code: String?, _ title: String?, _ source: CallSource) -> Void)?
    /// The extension's popup asked to start or stop taking notes ("start" / "stop"). Only these two
    /// commands exist, they come only from the greeted extension, and only on the user's click.
    var onCommand: ((_ action: String) -> Void)?
    var isConnected: Bool { connectionCount > 0 }
    /// Which app the call is in.
    @Published private(set) var source: CallSource = .meet
    /// The call comes from the Zoom or Teams app (`DesktopCallReader`), not the extension.
    @Published private(set) var isDesktopCall = false
    /// Names are coming in for a call right now.
    var hasCall: Bool { inMeeting && (isConnected || isDesktopCall) }

    private(set) var timeline = MeetTimeline()

    private let requestedPort: UInt16
    private let allowedOrigins: Set<String>
    private var listener: NWListener?
    /// Every open socket, greeted or not.
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    /// Sockets whose extension said hello: the only ones that are listened to.
    private var greeted: Set<ObjectIdentifier> = []
    private static let helloSeconds: TimeInterval = 5
    private var recording = false
    private var pruneTimer: Timer?
    /// When the extension last said something about a call.
    private var lastCallMessageAt = Date.distantPast
    /// How long a call may go unheard after the extension's connection drops (Chrome quit, the
    /// extension reloaded) before it counts as over. A live page is back well within it.
    private let callGoneSeconds: TimeInterval

    init(port: UInt16 = MeetExtensionBridge.defaultPort,
         allowedOrigins: Set<String> = MeetExtensionBridge.extensionOrigins, callGoneSeconds: TimeInterval = 45) {
        self.callGoneSeconds = callGoneSeconds
        self.requestedPort = port
        self.allowedOrigins = allowedOrigins
    }

    // MARK: - Server

    func start() {
        guard listener == nil else { return }
        let websocket = NWProtocolWebSocket.Options()
        websocket.autoReplyPing = true
        websocket.maximumMessageSize = Self.maximumMessageBytes
        let origins = allowedOrigins
        websocket.setClientRequestHandler(DispatchQueue(label: "com.vocalflow.meet-extension.handshake")) { _, headers in
            let origin = headers.first { $0.name.caseInsensitiveCompare("Origin") == .orderedSame }?.value
            guard let origin, origins.contains(origin) else {
                bridgeLogger.notice("Refused a connection from origin \(origin ?? "none", privacy: .public)")
                return NWProtocolWebSocket.Response(status: .reject, subprotocol: nil)
            }
            return NWProtocolWebSocket.Response(status: .accept, subprotocol: nil)
        }

        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(websocket, at: 0)
        parameters.requiredInterfaceType = .loopback // this Mac only
        parameters.allowLocalEndpointReuse = true

        do {
            let port = requestedPort == 0 ? NWEndpoint.Port.any : NWEndpoint.Port(rawValue: requestedPort) ?? .any
            // Bound to 127.0.0.1 itself, not every address: a listener on `*` made macOS ask for
            // "Local Network" access again after every rebuild (it keys that on the binary).
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
            let listener = try NWListener(using: parameters)
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in self?.listenerChanged(state) }
            }
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in self?.accept(connection) }
            }
            listener.start(queue: .main)
            self.listener = listener
        } catch {
            bridgeLogger.error("Couldn't start the extension server: \(error.localizedDescription, privacy: .public)")
        }

        pruneTimer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.timeline.prune(before: Date().timeIntervalSince1970 - Self.historySeconds)
            }
        }
    }

    func stop() {
        pruneTimer?.invalidate()
        pruneTimer = nil
        for connection in connections.values { connection.cancel() }
        connections = [:]
        greeted = []
        connectionCount = 0
        listener?.cancel()
        listener = nil
        port = nil
    }

    /// Tells the extension whether AgentPanda is recording a meeting (its popup shows it).
    func setRecording(_ isRecording: Bool) {
        recording = isRecording
        for (id, connection) in connections where greeted.contains(id) {
            send(["type": "status", "recording": isRecording], on: connection)
        }
    }

    private func listenerChanged(_ state: NWListener.State) {
        switch state {
        case .ready:
            port = listener?.port?.rawValue
            bridgeLogger.info("Extension server listening on 127.0.0.1:\(self.port ?? 0)")
        case .failed(let error):
            bridgeLogger.error("Extension server failed: \(error.localizedDescription, privacy: .public)")
            listener?.cancel()
            listener = nil
            port = nil
        default:
            break
        }
    }

    private func accept(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            Task { @MainActor in
                guard let self, let connection else { return }
                switch state {
                case .ready:
                    self.connections[id] = connection
                    // No hello in time: a refused handshake or not the extension.
                    DispatchQueue.main.asyncAfter(deadline: .now() + Self.helloSeconds) { [weak self, weak connection] in
                        MainActor.assumeIsolated {
                            guard let self, let connection, !self.greeted.contains(id) else { return }
                            connection.cancel()
                        }
                    }
                case .failed, .cancelled:
                    self.connections.removeValue(forKey: id)
                    if self.greeted.remove(id) != nil {
                        self.connectionCount = self.greeted.count
                        bridgeLogger.notice("Extension disconnected")
                        if self.greeted.isEmpty { self.endCallUnlessHeard(since: Date()) }
                    }
                default:
                    break
                }
            }
        }
        connection.start(queue: .main)
        receive(on: connection)
    }

    /// Without this a call whose browser went away would go on for ever, its people in the next
    /// recording's list.
    private func endCallUnlessHeard(since gone: Date) {
        guard inMeeting, !isDesktopCall else { return }
        Task { @MainActor [weak self, callGoneSeconds] in
            try? await Task.sleep(nanoseconds: UInt64(callGoneSeconds * 1_000_000_000))
            guard let self, self.inMeeting, !self.isDesktopCall, self.lastCallMessageAt <= gone else { return }
            self.timeline.apply(["type": "meeting", "state": "left", "at": gone.timeIntervalSince1970 * 1000])
            self.publish(fromDesktop: false)
        }
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self, weak connection] data, context, _, error in
            Task { @MainActor in
                guard let self, let connection else { return }
                if let error {
                    bridgeLogger.debug("Extension connection ended: \(error.localizedDescription, privacy: .public)")
                    connection.cancel()
                    return
                }
                let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
                    as? NWProtocolWebSocket.Metadata
                if metadata?.opcode == .close {
                    connection.cancel()
                    return
                }
                if metadata?.opcode == .text, let data { self.received(data, from: connection) }
                self.receive(on: connection)
            }
        }
    }

    /// A text message on a socket: a hello greets it; anything else counts only once greeted.
    private func received(_ data: Data, from connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        guard let message = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        let type = message["type"] as? String
        if type == "hello", !greeted.contains(id) {
            greeted.insert(id)
            connectionCount = greeted.count
            send(["type": "welcome", "v": 1, "app": "AgentPanda", "recording": recording], on: connection)
            bridgeLogger.notice("Extension connected (version \(message["version"] as? String ?? "?", privacy: .public))")
        }
        guard greeted.contains(id) else { return }
        handle(message, from: connection)
    }

    /// Applies one message from `DesktopCallReader`. A call the extension is already reporting wins.
    func handleDesktop(_ message: [String: Any]) {
        if !isDesktopCall {
            guard !(inMeeting && isConnected), message["state"] as? String == "joined" else { return }
            isDesktopCall = true
        }
        if timeline.apply(message) { publish(fromDesktop: true) }
        if message["state"] as? String == "left" { isDesktopCall = false }
    }

    /// Applies one message from the extension.
    func handle(_ message: [String: Any], from connection: NWConnection? = nil) {
        let type = message["type"] as? String
        if type == "command" {
            lastMessageAt = Date()
            guard let action = message["action"] as? String, Self.commands.contains(action) else {
                bridgeLogger.debug("Ignored an unknown command from the extension")
                return
            }
            bridgeLogger.notice("The extension asked to \(action, privacy: .public) notes")
            onCommand?(action)
            return
        }
        // While the Zoom or Teams app's call is being read, another call in the browser waits.
        if isDesktopCall, type != "hello", type != "ping" { return }
        guard timeline.apply(message) else {
            bridgeLogger.debug("Ignored an extension message of type \(type ?? "?", privacy: .public)")
            return
        }
        lastMessageAt = Date()
        if type == "meeting" || type == "roster" { lastCallMessageAt = Date() }
        switch type {
        case "hello":
            extensionVersion = message["version"] as? String
        case "ping":
            if let connection { send(["type": "pong"], on: connection) }
        default:
            break
        }
        publish(fromDesktop: false)
    }

    private func publish(fromDesktop: Bool) {
        if source != timeline.source { source = timeline.source }
        if inMeeting != timeline.inMeeting {
            inMeeting = timeline.inMeeting
            // Kept on disk (notice), so a meeting whose names didn't come can be looked into later.
            bridgeLogger.notice("\(self.source.name, privacy: .public) call \(self.inMeeting ? "joined" : "left", privacy: .public) (\(self.timeline.people.count) others listed)")
            if inMeeting, !fromDesktop { onMeetingJoined?(timeline.meetingCode, timeline.meetingTitle, timeline.source) }
        }
        if meetingTitle != timeline.meetingTitle { meetingTitle = timeline.meetingTitle }
        if participantCount != timeline.people.count { participantCount = timeline.people.count }
    }

    private func send(_ object: [String: Any], on connection: NWConnection) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "message", metadata: [metadata])
        connection.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
    }
}
