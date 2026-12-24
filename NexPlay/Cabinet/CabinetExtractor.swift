import Foundation

/// 12.5.1: games packed by RPG Maker XP, VX and VX Ace ("Compress Game Data") are an .exe with a cabinet inside. Before, NexPlay
/// took them for a Windows game and showed only the packer's window that asks where to unpack. NexCab.c does the reading.
enum CabinetExtractor {
    /// Throws when the file holds one but ends too early (an unfinished download).
    static func holdsCabinet(_ url: URL) throws -> Bool {
        let place = url.path.withCString { nexcab_find($0) }
        if place == -2 { throw PipelineError.archiveFailed(url.lastPathComponent, "the file is incomplete, download it again") }
        return place >= 0
    }

    private final class Work {
        let destination: URL
        let cancel: ImportCancel
        let total: Int64
        var written: Int64 = 0
        var files = 0
        var name = ""
        var problem: Error?

        init(destination: URL, cancel: ImportCancel, total: Int64) {
            self.destination = destination
            self.cancel = cancel
            self.total = total
        }
    }

    static func extract(_ url: URL, to destination: URL, cancel: ImportCancel) throws {
        let size = ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value ?? 0
        // A cabinet doesn't say up front how big its files are together; games pack to about 90 %.
        let work = Work(destination: destination, cancel: cancel, total: max(size + size / 10, 1))
        var problem = [CChar](repeating: 0, count: 200)
        let room = Int32(problem.count)
        let context = Unmanaged.passUnretained(work).toOpaque()
        let result = withExtendedLifetime(work) {
            url.path.withCString { path in
                nexcab_extract(path, context, { context, raw, isUTF8, _, target, targetSize in
                    guard let context, let raw, let target else { return -1 }
                    return CabinetExtractor.place(Unmanaged<Work>.fromOpaque(context).takeUnretainedValue(), raw, isUTF8 != 0, target, Int(targetSize))
                }, { context, bytes in
                    guard let context else { return 1 }
                    let work = Unmanaged<Work>.fromOpaque(context).takeUnretainedValue()
                    if work.cancel.isCancelled { return 1 }
                    work.written += Int64(bytes)
                    work.cancel.report(.extracting, "\(work.name) · \(work.files) files", min(Double(work.written) / Double(work.total), 0.99))
                    return 0
                }, &problem, room)
            }
        }
        if let error = work.problem { throw error }
        switch result {
        case 0: return
        case 3: throw PipelineError.cancelled
        case 4: throw PipelineError.outOfSpace
        case 1: throw PipelineError.archiveFailed(url.lastPathComponent, "no files inside")
        default: throw PipelineError.archiveFailed(url.lastPathComponent, String(cString: problem))
        }
    }

    /// The target of one file: 0 = written to `target`, 1 = left out, -1 = stop.
    private static func place(_ work: Work, _ raw: UnsafePointer<CChar>, _ isUTF8: Bool, _ target: UnsafeMutablePointer<CChar>, _ room: Int) -> Int32 {
        if work.cancel.isCancelled {
            work.problem = PipelineError.cancelled
            return -1
        }
        let bytes = Data(bytes: raw, count: strlen(raw))
        // Names are in the packing PC's code page; Japanese ones can hold a "\" inside a letter, so decode before splitting.
        let name = String(data: bytes, encoding: .utf8) ?? String(data: bytes, encoding: .shiftJIS)
            ?? String(data: bytes, encoding: .windowsCP1252) ?? String(decoding: bytes, as: UTF8.self)
        let pieces = name.split(whereSeparator: { $0 == "\\" || $0 == "/" }).map(String.init).filter { $0 != "." }
        guard let last = pieces.last else { return 1 }
        if pieces.contains("..") {
            work.problem = PipelineError.unsafePath(name)
            return -1
        }
        var url = work.destination
        for piece in pieces { url.appendPathComponent(piece) }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            work.problem = error
            return -1
        }
        guard strlen(url.path) < room else { return 1 }
        _ = url.path.withCString { strcpy(target, $0) }
        work.name = last
        work.files += 1
        return 0
    }
}
