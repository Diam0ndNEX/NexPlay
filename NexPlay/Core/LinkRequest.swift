import Foundation

/// 11.2.0: the parts of Test Link (TestLink.swift) that need no iPad: reading a request, who may ask, key names.
struct LinkRequest {
    var method = ""
    var path = ""
    var query: [String: String] = [:]
    var headers: [String: String] = [:]
    var body = Data()

    static let headLimit = 16 * 1024
    static let bodyLimit = 64 * 1024

    enum Parsed { case more, bad, done(LinkRequest) }

    static func parse(_ data: Data) -> Parsed {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return data.count > headLimit ? .bad : .more }
        let lines = String(decoding: data[data.startIndex..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ").map(String.init)
        guard first.count == 3, first[1].hasPrefix("/"), first[2].hasPrefix("HTTP/1.") else { return .bad }
        var request = LinkRequest()
        request.method = first[0]
        let target = first[1].split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        request.path = target[0]
        if target.count == 2 {
            for pair in target[1].split(separator: "&") {
                let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                    .map { String($0).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? "" }
                request.query[parts[0]] = parts.count == 2 ? parts[1] : ""
            }
        }
        for line in lines.dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2 { request.headers[parts[0].lowercased()] = parts[1] }
        }
        // No chunked bodies: the page never sends any.
        if request.headers["transfer-encoding"] != nil { return .bad }
        let length: Int
        if let text = request.headers["content-length"] {
            guard let number = Int(text), number >= 0, number <= bodyLimit else { return .bad }
            length = number
        } else {
            length = 0
        }
        let have = data[end.upperBound...]
        guard have.count >= length else { return .more }
        request.body = Data(have.prefix(length))
        return .done(request)
    }

    /// The page is only served under the device's address (or name.local): a website that points its own name at this
    /// device (DNS rebinding) gets nothing.
    var hostIsDevice: Bool {
        guard var host = headers["host"]?.lowercased() else { return false }
        if host.hasPrefix("[") { return host.contains("]") }
        if let colon = host.lastIndex(of: ":") { host = String(host[..<colon]) }
        if host.hasSuffix(".local") || host == "localhost" { return true }
        return LinkRequest.ipv4(host) != nil
    }

    static func ipv4(_ text: String) -> [Int]? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) ?? -1 }
        return parts.count == 4 && parts.allSatisfy { (0...255).contains($0) } ? parts : nil
    }

    /// Only devices on the same home network (private, link-local or loopback addresses).
    static func isLocalAddress(_ address: String) -> Bool {
        var text = address.lowercased()
        if let percent = text.firstIndex(of: "%") { text = String(text[..<percent]) }
        if text.hasPrefix("::ffff:") { text = String(text.dropFirst(7)) }
        if let ip = ipv4(text) {
            switch ip[0] {
            case 10, 127: return true
            case 172: return (16...31).contains(ip[1])
            case 192: return ip[1] == 168
            case 169: return ip[1] == 254
            default: return false
            }
        }
        if text == "::1" { return true }
        return ["fe8", "fe9", "fea", "feb", "fc", "fd"].contains { text.hasPrefix($0) } && text.contains(":")
    }

    /// The same time for every wrong key.
    static func same(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count, !x.isEmpty else { return false }
        var difference: UInt8 = 0
        for i in x.indices { difference |= x[i] ^ y[i] }
        return difference == 0
    }

    /// One step of a key list: "z", "left:500" (held for 500 ms), "wait:1000".
    struct Step: Equatable {
        var code: Int
        var milliseconds: Int
    }

    private static let named: [String: Int] = [
        "left": 37, "up": 38, "right": 39, "down": 40, "shift": 16, "ctrl": 17, "alt": 18, "esc": 27, "enter": 13, "space": 32,
        "tab": 9, "backspace": 8, "pageup": 33, "pagedown": 34, "home": 36, "end": 35, "insert": 45, "delete": 46,
    ]

    /// nil when a step isn't understood; at most 200 steps of at most 10 seconds.
    static func steps(_ list: [String]) -> [Step]? {
        guard !list.isEmpty, list.count <= 200 else { return nil }
        var steps: [Step] = []
        for item in list {
            let parts = item.lowercased().split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            guard parts.count <= 2, let time = parts.count == 2 ? Int(parts[1]) : 80, (1...10_000).contains(time) else { return nil }
            let name = parts[0]
            let code: Int
            if name == "wait" {
                code = 0
            } else if let found = named[name] {
                code = found
            } else if name.count == 1, let value = name.uppercased().unicodeScalars.first?.value, (48...57).contains(value) || (65...90).contains(value) {
                code = Int(value)
            } else if name.hasPrefix("f"), let number = Int(name.dropFirst()), (1...12).contains(number) {
                code = 111 + number
            } else {
                return nil
            }
            steps.append(Step(code: code, milliseconds: time))
        }
        return steps
    }

    /// An environment line NexPlay may write for a game: NAME and a one-line value.
    static func isEnvironmentName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 64 && name.unicodeScalars.allSatisfy { ("A"..."Z").contains($0) || ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "_" }
    }
}
