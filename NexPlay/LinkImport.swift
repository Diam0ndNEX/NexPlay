import Foundation

/// Imports a game from a direct download link: downloads it with progress on the import card, then imports the
/// file like one picked in Files. Pages (HTML that is not a game file) are refused with a hint.
enum LinkError: LocalizedError {
    case badLink
    case webPage
    case status(Int)
    case needsApp(String)

    var errorDescription: String? {
        switch self {
        case .badLink:
            return "That isn't a web link. Paste a link that starts with https://."
        case .webPage:
            return "The link opens a web page, not a file. Copy the direct download link (the one that starts the download in Safari)."
        case .status(let code):
            return "The server answered \(code). The link may have expired or need a login."
        case .needsApp(let site):
            return "\(site) links only download in \(site)'s own app or page. Download the file there, then add it with + > Game File."
        }
    }
}

extension LibraryStore {
    /// Downloads every link in `text` and imports each file when it is there. 11.1.0: up to three at the same time, next
    /// to a running import (DownloadCenter); before, everything ran one after the other.
    func importFromLink(_ text: String) {
        let links = LinkNormalizer.links(in: text)
        guard !links.isEmpty else {
            importMessage = LinkError.badLink.errorDescription
            return
        }
        var refused: [String] = []
        for link in links {
            if let site = LinkNormalizer.appOnlySite(link) {
                refused.append(LinkError.needsApp(site).errorDescription ?? "")
                continue
            }
            // 10.0.0: share links of Google Drive, Dropbox, OneDrive and GitHub become their direct download links.
            let url = LinkNormalizer.direct(link)
            if url != link { AppLog.log("download link: \(link.host ?? "") share link → direct download") }
            downloads.add(url)
        }
        if !refused.isEmpty { importMessage = Set(refused).sorted().joined(separator: "\n\n") }
    }
}

/// One link being downloaded, waiting or failed.
@MainActor
final class DownloadItem: ObservableObject, Identifiable {
    enum State: Equatable { case waiting, running, failed(String) }

    let id = UUID()
    let url: URL
    @Published var name: String
    @Published var state: State = .waiting
    @Published var detail = "Waiting"
    /// nil = the server didn't say how big the file is.
    @Published var fraction: Double?
    var resume: Data?
    var task: URLSessionTask?
    var cancelled = false

    init(url: URL) {
        self.url = url
        let last = url.lastPathComponent
        name = last.isEmpty || last == "/" ? (url.host ?? "Download") : last
    }
}

/// 11.1.0: the downloads. Three run at the same time; a finished file goes to the import queue, a failed one stays in the
/// list with Try Again. Nothing here publishes through the library store.
@MainActor
final class DownloadCenter: ObservableObject {
    static let limit = 3
    @Published private(set) var items: [DownloadItem] = []
    /// Imports a finished file (deletes the copy itself).
    var finished: (URL) -> Void = { _ in }

    func add(_ url: URL) {
        // The same link again: only when the first try failed.
        if let old = items.first(where: { $0.url == url }) {
            if case .failed = old.state { retry(old) }
            return
        }
        items.append(DownloadItem(url: url))
        fill()
    }

    func retry(_ item: DownloadItem) {
        guard case .failed = item.state else { return }
        item.state = .waiting
        item.detail = "Waiting"
        item.cancelled = false
        fill()
    }

    func remove(_ item: DownloadItem) {
        item.cancelled = true
        item.task?.cancel()
        items.removeAll { $0.id == item.id }
        fill()
    }

    private func fill() {
        let running = items.filter { $0.state == .running }.count
        for item in items.filter({ $0.state == .waiting }).prefix(max(0, Self.limit - running)) {
            item.state = .running
            item.detail = "Connecting…"
            Task { await run(item) }
        }
    }

    private func run(_ item: DownloadItem) async {
        let meter = DownloadMeter()
        let progress: (Int64, Int64, String) -> Void = { [weak item] done, total, name in
            Task { @MainActor in
                guard let item, item.state == .running else { return }
                if item.name != name { item.name = name }
                // The text changes at most twice a second; the server's packets come far more often.
                guard let pace = meter.next(done: done, total: total) else { return }
                let size = ByteCountFormatter.string(fromByteCount: done, countStyle: .file)
                if total > 0 {
                    item.detail = "\(size) of \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))" + pace
                    item.fraction = min(1, Double(done) / Double(total))
                } else {
                    item.detail = size + pace
                }
            }
        }
        // 11.0.0: a connection that drops goes on where it stopped, up to five times.
        var tries = 0
        while !item.cancelled {
            do {
                let file = try await LinkDownloader.download(item.url, resume: item.resume, progress: progress) { [weak item] task in
                    Task { @MainActor in
                        item?.task = task
                        if item?.cancelled == true { task.cancel() }
                    }
                }
                AppLog.log("downloaded \(file.lastPathComponent) from \(item.url.host ?? "a link")")
                items.removeAll { $0.id == item.id }
                fill()
                if item.cancelled { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) } else { finished(file) }
                return
            } catch {
                item.task = nil
                if item.cancelled { return }
                if let lost = error as? URLError, LinkDownloader.canRetry(lost), tries < 5 {
                    tries += 1
                    item.resume = lost.downloadTaskResumeData
                    item.detail = "Connection lost, trying again…"
                    AppLog.log("download: connection lost (\(lost.localizedDescription)), try \(tries), \(item.resume == nil ? "from the start" : "going on")")
                    try? await Task.sleep(nanoseconds: UInt64(tries) * 2_000_000_000)
                    continue
                }
                AppLog.log("download failed for \(item.url.host ?? "a link"): \(error.localizedDescription)")
                item.resume = (error as? URLError)?.downloadTaskResumeData
                item.state = .failed(error.localizedDescription)
                item.detail = error.localizedDescription
                fill()
                return
            }
        }
    }
}

/// One download with progress, into its own temporary folder, keeping the server's file name.
final class LinkDownloader: NSObject, URLSessionDownloadDelegate {
    private let progress: (Int64, Int64, String) -> Void
    private var continuation: CheckedContinuation<URL, Error>?
    private var name: String
    private var result: Result<URL, Error>?

    private init(name: String, progress: @escaping (Int64, Int64, String) -> Void) {
        self.name = name
        self.progress = progress
    }

    static func canRetry(_ error: URLError) -> Bool {
        [.networkConnectionLost, .timedOut, .notConnectedToInternet, .cannotConnectToHost, .dataNotAllowed].contains(error.code)
    }

    static func download(_ url: URL, resume: Data? = nil, progress: @escaping (Int64, Int64, String) -> Void,
                         started: @escaping (URLSessionTask) -> Void) async throws -> URL {
        let delegate = LinkDownloader(name: url.lastPathComponent.isEmpty ? "download" : url.lastPathComponent, progress: progress)
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 60
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
            delegate.continuation = continuation
            let task = resume.map { session.downloadTask(withResumeData: $0) } ?? session.downloadTask(with: url)
            started(task)
            task.resume()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if let suggested = downloadTask.response?.suggestedFilename, !suggested.isEmpty { name = suggested }
        progress(totalBytesWritten, max(totalBytesExpectedToWrite, 0), name)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The file at `location` is removed when this method returns, so it is moved now.
        do {
            let response = downloadTask.response as? HTTPURLResponse
            if let code = response?.statusCode, !(200...299).contains(code) { throw LinkError.status(code) }
            var fileName = Paths.safeName(downloadTask.response?.suggestedFilename ?? name)
            let mime = (response?.mimeType ?? "").lowercased()
            let ext = (fileName as NSString).pathExtension.lowercased()
            // 11.1.0: iOS names a page "something.html" by itself, so the name says nothing: only a link to an .html file, or a
            // server that sends the page as a file, is a game. Every other page was imported as one.
            let asked = (downloadTask.originalRequest?.url?.pathExtension ?? "").lowercased()
            let sentAsFile = (response?.value(forHTTPHeaderField: "Content-Disposition") ?? "").lowercased().contains("filename")
            if mime.hasPrefix("text/html") && !["html", "htm"].contains(asked) && !sentAsFile { throw LinkError.webPage }
            if ext.isEmpty, mime.contains("zip") { fileName += ".zip" }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LinkImport-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let target = folder.appendingPathComponent(fileName)
            try FileManager.default.moveItem(at: location, to: target)
            result = .success(target)
        } catch {
            result = .failure(error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let outcome: Result<URL, Error>
        if let error {
            outcome = .failure(error)
        } else {
            outcome = result ?? .failure(URLError(.cannotCreateFile))
        }
        continuation?.resume(with: outcome)
        continuation = nil
    }
}

/// 10.0.0: speed and time left of a download (smoothed, updated at most twice a second).
@MainActor
final class DownloadMeter {
    private var lastTime = Date()
    private var lastBytes: Int64 = 0
    private var speed: Double = 0
    private var text = ""

    /// nil = the last text is less than half a second old (the first and last bytes always count).
    func next(done: Int64, total: Int64) -> String? {
        guard Date().timeIntervalSince(lastTime) >= 0.5 || (total > 0 && done >= total) else { return nil }
        return describe(done: done, total: total)
    }

    private func describe(done: Int64, total: Int64) -> String {
        let now = Date()
        let elapsed = max(0.05, now.timeIntervalSince(lastTime))
        let current = Double(max(0, done - lastBytes)) / elapsed
        speed = speed == 0 ? current : speed * 0.7 + current * 0.3
        lastTime = now
        lastBytes = done
        guard speed > 1 else {
            text = ""
            return text
        }
        var line = " · " + ByteCountFormatter.string(fromByteCount: Int64(speed), countStyle: .file) + "/s"
        if total > done {
            let seconds = Int(Double(total - done) / speed)
            if seconds < 60 {
                line += " · \(max(1, seconds)) s left"
            } else if seconds < 3600 {
                line += " · \(seconds / 60) min left"
            } else {
                line += " · \(seconds / 3600) h \((seconds % 3600) / 60) min left"
            }
        }
        text = line
        return text
    }
}

/// 10.0.0: turns what was pasted into a link NexPlay can download.
enum LinkNormalizer {
    /// The first http(s) link in the text (pasted messages often carry words around the link).
    static func firstLink(in text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
           url.host != nil {
            return url
        }
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        for match in detector.matches(in: trimmed, range: range) {
            if let url = match.url, let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" {
                return url
            }
        }
        return nil
    }

    /// Every http(s) link in the text, once each, in order.
    static func links(in text: String) -> [URL] {
        guard let first = firstLink(in: text) else { return [] }
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [first] }
        var found: [URL] = []
        for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let url = match.url, let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { continue }
            if !found.contains(url) { found.append(url) }
        }
        return found.count > 1 ? found : [first]
    }

    /// Sites whose files can't be fetched with a plain request (encrypted or behind their own page).
    static func appOnlySite(_ url: URL) -> String? {
        let host = (url.host ?? "").lowercased()
        if host == "mega.nz" || host.hasSuffix(".mega.nz") || host == "mega.io" { return "MEGA" }
        return nil
    }

    /// Share links to direct download links.
    static func direct(_ url: URL) -> URL {
        let host = (url.host ?? "").lowercased()
        let parts = url.pathComponents
        // Google Drive: /file/d/<id>/view, /open?id=<id>, /uc?id=<id>. The usercontent address skips the
        // "can't scan for viruses" page of big files.
        if host == "drive.google.com" || host == "docs.google.com" {
            var id: String?
            if let index = parts.firstIndex(of: "d"), index + 1 < parts.count { id = parts[index + 1] }
            if id == nil { id = query(url, "id") }
            if let id, !id.isEmpty,
               let made = URL(string: "https://drive.usercontent.google.com/download?id=\(id)&export=download&confirm=t") {
                return made
            }
        }
        // Dropbox: dl=0 shows a page, dl=1 sends the file.
        if host.hasSuffix("dropbox.com"), var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            var items = (components.queryItems ?? []).filter { $0.name != "dl" && $0.name != "raw" }
            items.append(URLQueryItem(name: "dl", value: "1"))
            components.queryItems = items
            if let made = components.url { return made }
        }
        // OneDrive short links: download=1.
        if host == "1drv.ms" || host.hasSuffix("onedrive.live.com"),
           var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            var items = (components.queryItems ?? []).filter { $0.name != "download" }
            items.append(URLQueryItem(name: "download", value: "1"))
            components.queryItems = items
            if let made = components.url { return made }
        }
        // GitHub: a file's page (/owner/repo/blob/branch/path) to its raw file.
        if host == "github.com", parts.count > 4, parts[3] == "blob" {
            let rest = parts.dropFirst(1).enumerated().filter { $0.offset != 2 }.map { $0.element }.joined(separator: "/")
            if let made = URL(string: "https://raw.githubusercontent.com/" + rest) { return made }
        }
        return url
    }

    private static func query(_ url: URL, _ name: String) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == name })?.value
    }
}
