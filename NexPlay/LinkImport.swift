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
    /// Downloads `text` (a URL) and imports the file.
    func importFromLink(_ text: String) async {
        guard !isImporting else {
            importMessage = "Another import is running. Download the link when it has finished."
            return
        }
        guard let pasted = LinkNormalizer.firstLink(in: text) else {
            importMessage = LinkError.badLink.errorDescription
            return
        }
        if let site = LinkNormalizer.appOnlySite(pasted) {
            importMessage = LinkError.needsApp(site).errorDescription
            return
        }
        // 10.0.0: share links of Google Drive, Dropbox, OneDrive and GitHub become their direct download links.
        let url = LinkNormalizer.direct(pasted)
        if url != pasted { AppLog.log("download link: \(pasted.host ?? "") share link → direct download") }
        isImporting = true
        isDownloading = true
        importProgress = ImportProgress(stage: .downloading, detail: url.host ?? "", fraction: nil, item: 1, itemCount: 1,
                                        itemName: url.lastPathComponent)
        // 10.0.0: speed and time left next to the size.
        let meter = DownloadMeter()
        let progress: (Int64, Int64, String) -> Void = { [weak self] done, total, name in
            Task { @MainActor in
                guard let self, self.isImporting else { return }
                let size = ByteCountFormatter.string(fromByteCount: done, countStyle: .file)
                let pace = meter.describe(done: done, total: total)
                if total > 0 {
                    let whole = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
                    self.importProgress.detail = "\(name) · \(size) of \(whole)" + pace
                    self.importProgress.fraction = min(1, Double(done) / Double(total))
                } else {
                    self.importProgress.detail = "\(name) · \(size)" + pace
                }
            }
        }
        do {
            let file = try await LinkDownloader.download(url, progress: progress) { [weak self] task in
                Task { @MainActor in self?.downloadTask = task }
            }
            downloadTask = nil
            isDownloading = false
            isImporting = false
            AppLog.log("downloaded \(file.lastPathComponent) from \(url.host ?? "a link")")
            // The downloaded copy is deleted by the import queue when it is done with it.
            await importItems([file])
        } catch {
            downloadTask = nil
            isDownloading = false
            isImporting = false
            // Items picked while the download ran start now.
            Task { await self.runQueue() }
            let ns = error as NSError
            if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled {
                importMessage = "The download was cancelled."
            } else {
                importMessage = "Couldn't download the game: \(error.localizedDescription)"
                AppLog.log("download failed for \(url.host ?? "a link"): \(error.localizedDescription)")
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

    static func download(_ url: URL, progress: @escaping (Int64, Int64, String) -> Void,
                         started: @escaping (URLSessionTask) -> Void) async throws -> URL {
        let delegate = LinkDownloader(name: url.lastPathComponent.isEmpty ? "download" : url.lastPathComponent, progress: progress)
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 60
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
            delegate.continuation = continuation
            let task = session.downloadTask(with: url)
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
            if mime.hasPrefix("text/html") && !["html", "htm"].contains(ext) { throw LinkError.webPage }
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

    func describe(done: Int64, total: Int64) -> String {
        let now = Date()
        let elapsed = now.timeIntervalSince(lastTime)
        guard elapsed >= 0.5 else { return text }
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
