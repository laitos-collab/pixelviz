import Foundation
import Network

/// All listener and peer state lives on one serial queue.
final class Server {
    static let port: UInt16 = 8765
    private let queue = DispatchQueue(label: "pixelviz.http")
    private let listener: NWListener
    private let feed: Feed
    private var peers: [UUID: Peer] = [:]

    init(feed: Feed) throws {
        let options = NWProtocolTCP.Options()
        options.noDelay = true
        listener = try NWListener(using: NWParameters(tls: nil, tcp: options), on: NWEndpoint.Port(rawValue: Self.port)!)
        self.feed = feed
    }

    func start(status: @escaping (NWListener.State) -> Void) {
        listener.stateUpdateHandler = status
        listener.newConnectionHandler = { [weak self] connection in
            guard let self, self.peers.count < 8 else { connection.cancel(); return }
            let id = UUID()
            let peer = Peer(connection, queue: self.queue, feed: self.feed) { [weak self] in
                self?.peers.removeValue(forKey: id)
            }
            self.peers[id] = peer
            peer.start()
        }
        listener.start(queue: queue)
    }

    func stop() {
        queue.async {
            self.listener.cancel()
            for peer in Array(self.peers.values) { peer.close() }
        }
    }
}

enum FrameCadence {
    static let interval: UInt64 = 1_000_000_000 / 30

    // Keep a 30 Hz clock even when send completions have jitter. Skip missed slots
    // instead of sending bursts if a client or the network falls behind.
    static func next(after scheduled: UInt64, now: UInt64) -> UInt64 {
        let late = now > scheduled ? now - scheduled : 0
        return scheduled + (late / interval + 1) * interval
    }
}

private final class Peer {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let feed: Feed
    private let closed: () -> Void
    private var done = false
    private var header = Data()
    private var lastTrack: String?
    private var trackSentAt: UInt64 = 0

    init(_ connection: NWConnection, queue: DispatchQueue, feed: Feed, closed: @escaping () -> Void) {
        self.connection = connection
        self.queue = queue
        self.feed = feed
        self.closed = closed
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: self?.read()
            case .failed, .cancelled: self?.close()
            default: break
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 65) { [weak self] in self?.close() }
        queue.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, !self.done, self.header.range(of: Data("\r\n\r\n".utf8)) == nil else { return }
            self.close()
        }
    }

    private func read() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 2048) { [weak self] data, _, complete, error in
            guard let self, !self.done else { return }
            if let data { self.header.append(data) }
            if self.header.count > 8192 {
                self.send(Wire.response("431 Request Header Fields Too Large", "Request header too large\n"), final: true)
            } else if self.header.range(of: Data("\r\n\r\n".utf8)) != nil {
                self.respond()
            } else if complete || error != nil {
                self.close()
            } else {
                self.read()
            }
        }
    }

    private func respond() {
        switch Wire.route(header) {
        case .snapshot: send(Wire.response("200 OK", feed.frame().lines(includeTrack: true)), final: true)
        case .notFound: send(Wire.response("404 Not Found", "Use / or /stream?s=3\n"), final: true)
        case .badRequest: send(Wire.response("400 Bad Request", "Expected a GET request\n"), final: true)
        case let .stream(seconds):
            let deadline = DispatchTime.now() + .seconds(seconds)
            send(Wire.streamHeader) { [weak self] in
                self?.stream(until: deadline, scheduled: DispatchTime.now().uptimeNanoseconds)
            }
        }
    }

    private func stream(until deadline: DispatchTime, scheduled: UInt64) {
        guard !done else { return }
        if DispatchTime.now() >= deadline {
            send(Wire.end, final: true)
            return
        }
        let frame = feed.frame()
        let track = frame.title + "\t" + frame.state
        let now = DispatchTime.now().uptimeNanoseconds
        let needsTrack = lastTrack != track || now - trackSentAt >= 2_000_000_000
        if needsTrack {
            lastTrack = track
            trackSentAt = now
        }
        send(Wire.chunk(frame.lines(includeTrack: needsTrack))) { [weak self] in
            guard let self else { return }
            let next = min(deadline.uptimeNanoseconds,
                           FrameCadence.next(after: scheduled, now: DispatchTime.now().uptimeNanoseconds))
            self.queue.asyncAfter(deadline: DispatchTime(uptimeNanoseconds: next)) { [weak self] in
                self?.stream(until: deadline, scheduled: next)
            }
        }
    }

    private func send(_ bytes: Data, final: Bool = false, next: (() -> Void)? = nil) {
        // Wait for each send before scheduling the next frame. Slow clients cannot queue audio.
        // Complete each default context. A separate final context can otherwise stall
        // behind the unfinished default context, leaving the HTTP terminator queued.
        connection.send(content: bytes, contentContext: .defaultMessage,
                        isComplete: true, completion: .contentProcessed { [weak self] error in
            guard let self, !self.done else { return }
            if error != nil { self.close() }
            else if final { self.finish() }
            else { next?() }
        })
    }

    private func finish() {
        // The HTTP terminator is already sent. Half-close TCP, then give the
        // peer time to read the response and close its side.
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { [weak self] error in
            guard let self, !self.done else { return }
            if error != nil { self.close(); return }
            self.connection.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] _, _, _, _ in
                self?.close()
            }
        })
        queue.asyncAfter(deadline: .now() + 2) { [weak self] in self?.close() }
    }

    func close() {
        guard !done else { return }
        done = true
        connection.stateUpdateHandler = nil
        connection.cancel()
        closed()
    }
}
