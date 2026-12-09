import Foundation

@main struct Checks {
    static func main() async throws {
        for hz in [100.0, 1_000.0, 8_000.0] {
            let samples = (0..<Spectrum.windowSize).map { i in
                Float(0.6 * sin(2 * Double.pi * hz * Double(i) / 48_000))
            }
            let spectrum = Spectrum()
            let levels = samples.withUnsafeBufferPointer { spectrum.append($0, sampleRate: 48_000)! }
            let band = levels.firstIndex(of: levels.max()!)!
            let expected = Int(log(hz / 40) / log(400) * 18)
            precondition(abs(band - expected) <= 1 && levels[band] == 16, "Incorrect spectral peak at \(hz) Hz")
        }
        let hop = FrameCadence.interval
        precondition(abs(Double(hop) * 30 - 1_000_000_000) < 31)
        precondition(FrameCadence.next(after: hop, now: hop + 10) == 2 * hop)
        precondition(FrameCadence.next(after: hop, now: 4 * hop + 1) == 5 * hop)
        let audioClock = Spectrum()
        let buffer = [Float](repeating: 0, count: 1024)
        var audioUpdates = 0
        for _ in 0..<48 {
            if buffer.withUnsafeBufferPointer({ audioClock.append($0, sampleRate: 48_000) }) != nil {
                audioUpdates += 1
            }
        }
        precondition((27...30).contains(audioUpdates))
        let zeros = [Float](repeating: 0, count: Spectrum.windowSize)
        let spectrum = Spectrum()
        precondition(zeros.withUnsafeBufferPointer { spectrum.append($0, sampleRate: 48_000) } == Spectrum.silence)
        let feed = Feed()
        precondition(feed.frame().levels == Spectrum.silence)
        let full = [Int](repeating: 16, count: 18)
        feed.publish(full)
        precondition(feed.frame().levels == full)
        try await Task.sleep(nanoseconds: 300_000_000)
        precondition(feed.frame().levels == Spectrum.silence)
        precondition(Feed(demo: true).frame().title == "PixelViz test")

        let frame = Frame(levels: [0, 16] + [Int](repeating: 1, count: 16), title: "test\n♪", state: "playing")
        let text = "LAQ" + String(repeating: "B", count: 16) + "\nTtest  \t\tplaying\n"
        precondition(frame.lines(includeTrack: true) == text)
        precondition(frame.lines(includeTrack: false).utf8.count == 20)
        let chunk = String(decoding: Wire.chunk(text), as: UTF8.self)
        precondition(chunk == String(text.utf8.count, radix: 16, uppercase: true) + "\r\n" + text + "\r\n")
        precondition(String(decoding: Wire.end, as: UTF8.self) == "0\r\n\r\n")
        precondition(String(decoding: Wire.response("200 OK", text), as: UTF8.self).contains("Content-Length: \(text.utf8.count)\r\n"))
        func route(_ line: String) -> Wire.Route { Wire.route(Data("\(line)\r\nHost: localhost\r\n\r\n".utf8)) }
        precondition(route("GET /stream?s=3 HTTP/1.1") == .stream(3))
        precondition(route("GET /stream?s=900 HTTP/1.1") == .stream(60))
        precondition(route("GET / HTTP/1.1") == .snapshot)
        precondition(route("GET /other HTTP/1.1") == .notFound)
        precondition(route("POST /stream HTTP/1.1") == .badRequest)
        print("Passed: spectral peaks, silence, audio and stream cadence, stale capture, test feed, HTTP framing and routes")
        if CommandLine.arguments.contains("--network") {
            try await checkHTTP()
        }
    }

    static func waitForListener(_ server: Server) throws {
        let ready = DispatchSemaphore(value: 0)
        server.start { state in
            if case .ready = state { ready.signal() }
        }
        guard ready.wait(timeout: .now() + 2) == .success else {
            throw NSError(domain: "PixelViz listener did not start on TCP 8765 (check port and sandbox)", code: 1)
        }
    }

    static func checkHTTP() async throws {
        let server = try Server(feed: Feed(demo: true))
        defer { server.stop() }
        try waitForListener(server)
        for path in ["/", "/stream?s=3", "/stream?s=1"] {
            let url = URL(string: "http://127.0.0.1:8765" + path)!
            let request = URLRequest(url: url, timeoutInterval: 5)
            // Receiving the first frames alone is not enough: the entire request must finish.
            let (body, response) = try await URLSession.shared.data(for: request)
            precondition((response as? HTTPURLResponse)?.statusCode == 200)
            let lines = String(decoding: body, as: UTF8.self).split(separator: "\n")
            let frames = lines.filter { $0.first == "L" }
            precondition(!frames.isEmpty && frames.allSatisfy { $0.count == 19 })
            precondition(lines.contains("TPixelViz test\t\tplaying"))
            if path.contains("s=3") { precondition((75...91).contains(frames.count)) }
        }
        print("Passed: HTTP snapshot, complete chunked responses, and reconnect")
    }
}
