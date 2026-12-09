import Foundation

struct Frame {
    let levels: [Int]
    let title: String
    let state: String
    static let silent = Frame(levels: Spectrum.silence, title: "", state: "none")

    func lines(includeTrack: Bool) -> String {
        let bytes: [UInt8] = [76] + levels.prefix(Spectrum.bandCount).map { UInt8(65 + min(16, max(0, $0))) }
        let cleanedTitle = String(title.unicodeScalars.prefix(80).map {
            (32...126).contains($0.value) ? Character($0) : " "
        })
        return String(decoding: bytes, as: UTF8.self) + "\n" +
            (includeTrack ? "T\(cleanedTitle)\t\t\(state)\n" : "")
    }
}

enum Wire {
    enum Route: Equatable { case snapshot, stream(Int), notFound, badRequest }
    static let streamHeader = Data(("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n" +
        "Cache-Control: no-cache\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n").utf8)
    static let end = Data("0\r\n\r\n".utf8)

    static func route(_ request: Data) -> Route {
        guard let lineEnd = request.range(of: Data("\r\n".utf8))?.lowerBound,
              let line = String(data: request.prefix(upTo: lineEnd), encoding: .ascii) else { return .badRequest }
        let fields = line.split(separator: " ")
        guard fields.count == 3, fields[0] == "GET",
              fields[2] == "HTTP/1.1" || fields[2] == "HTTP/1.0",
              let url = URLComponents(string: String(fields[1])),
              url.host == nil, url.scheme == nil else { return .badRequest }
        switch url.path {
        case "/": return .snapshot
        case "/stream":
            let seconds = url.queryItems?.first { $0.name == "s" }?.value.flatMap(Int.init) ?? 3
            return .stream(min(60, max(1, seconds)))
        default: return .notFound
        }
    }

    static func chunk(_ text: String) -> Data {
        Data("\(String(text.utf8.count, radix: 16, uppercase: true))\r\n\(text)\r\n".utf8)
    }

    static func response(_ status: String, _ text: String) -> Data {
        Data(("HTTP/1.1 \(status)\r\nContent-Type: text/plain\r\n" +
            "Content-Length: \(text.utf8.count)\r\nConnection: close\r\n\r\n" + text).utf8)
    }
}
