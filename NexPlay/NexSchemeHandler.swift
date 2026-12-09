import Foundation
import WebKit

// The file lookup (case-insensitive names, symlink-safe root check, background reads) and the write methods
// (PUT, DELETE, MKCOL, MOVE, directory listing, kind and mtime headers) are adapted from Empo's MvmzFileServer.
// Empo, Copyright (C) 2026 Mateo M., https://github.com/mateo-m/empo-app and
// https://github.com/mateo-m/mvmz-apple-mobile (GPL-3.0-only with additional terms).

/// Serves a game's files at nexplay://<game-id>/<path>.
/// Each game has its own host, so every game gets its own web origin (separate localStorage, IndexedDB, cookies).
///
/// Besides GET it answers what the NW.js shim needs to keep saves as files:
/// HEAD (stat), PUT (write, atomic), DELETE, MKCOL (mkdir), MOVE (rename, header `Destination`),
/// and GET with header `X-Nex-List: 1` on a folder (JSON array of names).
/// Answers carry `X-Nex-Kind` (`file`/`directory`) and `X-Nex-Mtime` (ms since 1970).
/// The game folder and the folder of the entry page can't be written, deleted or moved.
final class NexSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "nexplay"

    private struct Answer {
        let response: HTTPURLResponse
        let body: Data
    }

    private struct Request {
        let url: URL
        let method: String
        let range: String?
        let list: Bool
        /// 10.5.5: `X-Nex-List: 2` = entries as [name, "d"/"f", size, mtime ms].
        let detailed: Bool
        let destination: String?
        let body: Data?
    }

    private let rootPath: String
    private let protectedPaths: Set<String>
    /// 8.18.0: concurrent. Reads (GET/HEAD) run side by side (a menu asks for many pictures and sounds at once,
    /// one after the other they waited in line); writes, deletes and moves run alone (barrier), in order.
    private let queue = DispatchQueue(label: "nexplay.files", qos: .userInitiated, attributes: .concurrent)
    /// Tasks WebKit has stopped. Answering a stopped task throws, so they are skipped. Main thread only.
    private let stopped = NSHashTable<AnyObject>.weakObjects()
    /// Optional replacement content for a path relative to the game folder (lowercased), for example a generated
    /// js/plugins.js. Called on the file queue.
    var fileOverride: ((String) -> Data?)?
    /// Optional replacement file (absolute path) for a path relative to the game folder (lowercased): mods.
    /// Wins over `fileOverride`, so a mod that ships its own js/plugins.js is used as it is.
    var overlay: ((String) -> String?)?
    /// 10.2.2: told about every file the game writes, deletes or moves (lowercased, relative to the game folder),
    /// so a mod's copy of that file stops hiding the game's changes.
    var onWrite: ((String) -> Void)?
    /// 10.2.4: game log lines about files the game writes (empty pictures, the first large writes).
    var log: ((String) -> Void)?
    private var largeWritesLogged = 0

    init(rootDirectory: URL, protectedDirectories: [URL] = []) {
        let standard = rootDirectory.standardizedFileURL.path
        let root = NexSchemeHandler.realPath(standard) ?? standard
        rootPath = root
        var protected: Set<String> = [root]
        for dir in protectedDirectories {
            let path = dir.standardizedFileURL.path
            protected.insert(NexSchemeHandler.realPath(path) ?? path)
        }
        protectedPaths = protected
        super.init()
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        let request = urlSchemeTask.request
        guard let url = request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        let info = Request(
            url: url,
            method: (request.httpMethod ?? "GET").uppercased(),
            range: request.value(forHTTPHeaderField: "Range"),
            list: ["1", "2"].contains(request.value(forHTTPHeaderField: "X-Nex-List") ?? ""),
            detailed: request.value(forHTTPHeaderField: "X-Nex-List") == "2",
            destination: request.value(forHTTPHeaderField: "Destination"),
            body: NexSchemeHandler.body(of: request)
        )

        let readOnly = info.method == "GET" || info.method == "HEAD"
        queue.async(flags: readOnly ? [] : .barrier) { [weak self] in
            guard let self else { return }
            let answer = self.answer(info)
            DispatchQueue.main.async {
                if self.stopped.contains(urlSchemeTask as AnyObject) { return }
                urlSchemeTask.didReceive(answer.response)
                if !answer.body.isEmpty { urlSchemeTask.didReceive(answer.body) }
                urlSchemeTask.didFinish()
            }
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        stopped.add(urlSchemeTask as AnyObject)
    }

    /// Request bodies arrive in httpBody, or as a stream for larger bodies.
    private static func body(of request: URLRequest) -> Data? {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return nil }
        var data = Data()
        stream.open()
        defer { stream.close() }
        let size = 64 * 1024
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
        defer { buffer.deallocate() }
        // 10.2.4: read until the stream says it has ended (read returns 0) or fails. hasBytesAvailable can be false
        // for a moment in the middle of a large body (FastCutIns sprite sheets of several MB), which cut files short.
        while true {
            let read = stream.read(buffer, maxLength: size)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }

    // MARK: - Lookup

    private static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// The file a URL path names, or nil when it leaves the game folder.
    /// Games made on Windows often use other capitals than the file on disk has, and iOS tells them apart,
    /// so a name that is missing is looked up again without case. Symlinks must stay inside the game folder.
    private func resolve(_ urlPath: String) -> String? {
        let fm = FileManager.default
        var path = rootPath
        // 9.2.0: Windows games also write "\" between folders, and names from ZIPs made on a Mac can be stored
        // decomposed (NFD) while the game asks for them composed (NFC): both are matched like on a PC.
        for part in urlPath.split(whereSeparator: { $0 == "/" || $0 == "\\" }).map(String.init) {
            if part == "." || part == ".." { return nil }
            var next = (path as NSString).appendingPathComponent(part)
            if !fm.fileExists(atPath: next),
               let names = try? fm.contentsOfDirectory(atPath: path) {
                let wanted = part.precomposedStringWithCanonicalMapping
                if let match = names.first(where: { $0.caseInsensitiveCompare(part) == .orderedSame })
                    ?? names.first(where: {
                        $0.precomposedStringWithCanonicalMapping.caseInsensitiveCompare(wanted) == .orderedSame
                    }) {
                    next = (path as NSString).appendingPathComponent(match)
                }
            }
            if fm.fileExists(atPath: next) {
                guard let real = NexSchemeHandler.realPath(next),
                      real == rootPath || real.hasPrefix(rootPath + "/")
                else { return nil }
            }
            path = next
        }
        return path
    }

    /// True for the game folder and the entry folder, which must never be changed as a whole.
    private func isProtected(_ path: String) -> Bool {
        let standard = (path as NSString).standardizingPath
        let real = NexSchemeHandler.realPath(standard) ?? standard
        return protectedPaths.contains(real) || protectedPaths.contains(standard)
    }

    private func relative(_ path: String) -> String {
        guard path.hasPrefix(rootPath) else { return path }
        var rel = String(path.dropFirst(rootPath.count))
        while rel.hasPrefix("/") { rel.removeFirst() }
        return rel
    }

    // MARK: - Answers

    private func answer(_ request: Request) -> Answer {
        let url = request.url
        let urlPath = url.path
        guard let path = resolve(urlPath) else { return failure(url, 403) }

        switch request.method {
        case "GET", "HEAD":
            return read(request, path: path)
        case "PUT":
            onWrite?(relative(path).lowercased())
            return put(request, path: path)
        case "MKCOL":
            if isProtected(path) { return failure(url, 403) }
            do {
                try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
                return empty(url, 204)
            } catch {
                return failure(url, 500, error.localizedDescription)
            }
        case "DELETE":
            if isProtected(path) { return failure(url, 403) }
            onWrite?(relative(path).lowercased())
            guard FileManager.default.fileExists(atPath: path) else { return failure(url, 404) }
            do {
                try FileManager.default.removeItem(atPath: path)
                return empty(url, 204)
            } catch {
                return failure(url, 500, error.localizedDescription)
            }
        case "MOVE":
            onWrite?(relative(path).lowercased())
            return move(request, path: path)
        default:
            return failure(url, 405)
        }
    }

    private func put(_ request: Request, path: String) -> Answer {
        let url = request.url
        if isProtected(path) { return failure(url, 403) }
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
            return failure(url, 409, "is a directory")
        }
        do {
            let folder = (path as NSString).deletingLastPathComponent
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            let data = request.body ?? Data()
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
            let ext = (path as NSString).pathExtension.lowercased()
            let name = relative(path)
            if ["png", "webp", "jpg", "jpeg", "rpgmvp", "png_"].contains(ext) {
                let magicOK = data.count >= 4 && (data.starts(with: [0x89, 0x50, 0x4E, 0x47]) || data.starts(with: [0x52, 0x49, 0x46, 0x46])
                    || data.starts(with: [0xFF, 0xD8]) || data.starts(with: [0x52, 0x50, 0x47, 0x4D]))
                if !magicOK {
                    log?("game wrote a picture that isn't one: \(name), \(data.count) bytes, starts \(String(decoding: data.prefix(16), as: UTF8.self).debugDescription)")
                } else if data.count > 512_000, largeWritesLogged < 5 {
                    largeWritesLogged += 1
                    log?("game wrote \(name): \(data.count / 1024) KB")
                }
            }
            return empty(url, 204)
        } catch {
            return failure(url, 500, error.localizedDescription)
        }
    }

    private func move(_ request: Request, path: String) -> Answer {
        let url = request.url
        guard let destinationString = request.destination,
              let destinationURL = URL(string: destinationString),
              let target = resolve(destinationURL.path)
        else { return failure(url, 403) }
        if isProtected(path) || isProtected(target) { return failure(url, 403) }
        onWrite?(relative(target).lowercased())
        let fm = FileManager.default
        guard fm.fileExists(atPath: path) else { return failure(url, 404) }
        do {
            // Node's rename replaces the file at the destination.
            if fm.fileExists(atPath: target) { try fm.removeItem(atPath: target) }
            try fm.createDirectory(atPath: (target as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try fm.moveItem(atPath: path, toPath: target)
            return empty(url, 204)
        } catch {
            return failure(url, 500, error.localizedDescription)
        }
    }

    private func read(_ request: Request, path startPath: String) -> Answer {
        let url = request.url
        let fm = FileManager.default
        var path = startPath
        var isDirectory: ObjCBool = false
        let exists = fm.fileExists(atPath: path, isDirectory: &isDirectory)

        if exists && isDirectory.boolValue {
            // HEAD (stat) and listings describe the folder itself; a plain GET serves its index.html.
            if request.method == "HEAD" || request.list {
                var headers = baseHeaders()
                headers["X-Nex-Kind"] = "directory"
                headers["X-Nex-Mtime"] = mtime(of: path)
                var body = Data()
                if request.list {
                    let listing: Any = request.detailed ? NexSchemeHandler.detailedListing(path) : ((try? fm.contentsOfDirectory(atPath: path)) ?? [])
                    body = (try? JSONSerialization.data(withJSONObject: listing)) ?? Data("[]".utf8)
                    headers["Content-Type"] = "application/json; charset=utf-8"
                }
                headers["Content-Length"] = String(body.count)
                if request.method == "HEAD" { body = Data() }
                return make(url, 200, headers, body)
            }
            guard let index = resolve(url.path + "/index.html") else { return failure(url, 403) }
            path = index
        }

        let fileURL = URL(fileURLWithPath: path)
        let data: Data
        let key = relative(path).lowercased()
        if let modFile = overlay?(key), let contents = try? Data(contentsOf: URL(fileURLWithPath: modFile), options: .mappedIfSafe) {
            data = contents
        } else if let replaced = fileOverride?(key) {
            data = replaced
        } else {
            guard fm.fileExists(atPath: path),
                  let contents = try? Data(contentsOf: fileURL, options: .mappedIfSafe)
            else { return failure(url, 404) }
            data = contents
        }

        let size = Int64(data.count)
        var headers = baseHeaders()
        headers["Content-Type"] = MIME.type(for: fileURL)
        headers["Accept-Ranges"] = "bytes"
        headers["X-Nex-Kind"] = "file"
        headers["X-Nex-Mtime"] = mtime(of: path)

        var status = 200
        var body = data
        // Media elements ask for byte ranges; honour them so audio and video can seek.
        if let rangeHeader = request.range, let range = NexSchemeHandler.parseRange(rangeHeader, fileSize: size) {
            status = 206
            body = data.subdata(in: Int(range.lowerBound)..<(Int(range.upperBound) + 1))
            headers["Content-Range"] = "bytes \(range.lowerBound)-\(range.upperBound)/\(size)"
        }
        headers["Content-Length"] = String(body.count)
        if request.method == "HEAD" { body = Data() }
        return make(url, status, headers, body)
    }

    /// One request instead of a stat per entry: [name, "d" or "f", size, modification time in ms].
    static func detailedListing(_ path: String) -> [[Any]] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        guard let urls = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: []) else { return [] }
        var out: [[Any]] = []
        out.reserveCapacity(urls.count)
        for url in urls {
            let values = try? url.resourceValues(forKeys: Set(keys))
            var isDirectory = values?.isDirectory ?? false
            if values?.isSymbolicLink == true {
                var flag: ObjCBool = false
                if fm.fileExists(atPath: url.path, isDirectory: &flag) { isDirectory = flag.boolValue }
            }
            let size = isDirectory ? 0 : (values?.fileSize ?? 0)
            let date = values?.contentModificationDate ?? Date(timeIntervalSince1970: 0)
            out.append([url.lastPathComponent, isDirectory ? "d" : "f", size, Int64(date.timeIntervalSince1970 * 1000)])
        }
        return out
    }

    private func mtime(of path: String) -> String {
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        let date = attributes?[.modificationDate] as? Date ?? Date(timeIntervalSince1970: 0)
        return String(Int64(date.timeIntervalSince1970 * 1000))
    }

    private func baseHeaders() -> [String: String] {
        [
            "Access-Control-Allow-Origin": "*",
            "Access-Control-Expose-Headers": "X-Nex-Kind, X-Nex-Mtime, Content-Length",
            "Cache-Control": "no-cache",
        ]
    }

    private func make(_ url: URL, _ status: Int, _ headers: [String: String], _ body: Data) -> Answer {
        // The status code and header values are always valid, so this initialiser cannot return nil.
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        return Answer(response: response, body: body)
    }

    private func empty(_ url: URL, _ status: Int) -> Answer {
        var headers = baseHeaders()
        headers["Content-Length"] = "0"
        return make(url, status, headers, Data())
    }

    private func failure(_ url: URL, _ status: Int, _ message: String? = nil) -> Answer {
        let body = Data((message.map { "\(status) \($0)" } ?? "\(status)").utf8)
        var headers = baseHeaders()
        headers["Content-Type"] = "text/plain"
        headers["Content-Length"] = String(body.count)
        return make(url, status, headers, body)
    }

    /// Parses "bytes=start-end", "bytes=start-" and "bytes=-suffix".
    private static func parseRange(_ header: String, fileSize: Int64) -> ClosedRange<Int64>? {
        guard header.lowercased().hasPrefix("bytes="), fileSize > 0 else { return nil }
        let spec = header.dropFirst(6).split(separator: ",").first.map(String.init) ?? ""
        let parts = spec.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 else { return nil }

        if parts[0].isEmpty {
            guard let suffix = Int64(parts[1]), suffix > 0 else { return nil }
            return max(0, fileSize - suffix)...(fileSize - 1)
        }
        guard let first = Int64(parts[0]), first < fileSize else { return nil }
        let last = Int64(parts[1]).map { min($0, fileSize - 1) } ?? (fileSize - 1)
        return last >= first ? first...last : nil
    }
}
