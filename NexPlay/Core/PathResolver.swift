import Foundation

// 11.0.0: finds the file a game's request means. Used for every picture, sound and script by both file servers
// (NexSchemeHandler, LocalGameServer). Foundation only (tools/tests/logic checks it against the old lookup and times it).
//
// Games made on Windows ask for names with other capitals, "\\" between folders or another Unicode form than the file on
// disk has. The old lookup listed the whole folder again for each such name (a folder of 15 000 pictures: tens of
// milliseconds each time) and resolved symbolic links for every folder of every path. Here each folder's names are
// listed once and kept until the folder changes, and a folder that was checked once stays checked.
final class PathResolver: @unchecked Sendable {
    let root: String
    private let lock = NSLock()
    /// Asked-for folder path (relative, as asked) -> folder on disk. Only folders proven to be inside the root.
    private var folders: [String: String] = [:]
    private var indexes: [String: Index] = [:]

    private struct Index {
        let stamp: Stamp
        /// Folded name -> name on disk.
        let names: [String: String]
    }

    private struct Stamp: Equatable {
        let seconds: Int
        let nanoseconds: Int
    }

    private enum Kind { case missing, file, folder, link }

    /// `root` must be a resolved real path.
    init(root: String) {
        self.root = root
    }

    /// Forget everything: a file or folder was written, moved or deleted.
    func reset() {
        lock.lock(); defer { lock.unlock() }
        folders = [:]
        indexes = [:]
    }

    /// The path on disk, also when nothing is there yet (a new file); nil when it would leave the root.
    func resolve(_ urlPath: String) -> String? {
        let parts = urlPath.split(whereSeparator: { $0 == "/" || $0 == "\\" }).map(String.init)
        guard let last = parts.last else { return root }
        var folder = root
        var asked = ""
        for part in parts.dropLast() {
            if part == "." || part == ".." { return nil }
            asked += "/" + part
            if let known = knownFolder(asked) {
                folder = known
                continue
            }
            guard let (path, kind) = step(folder, part) else { return nil }
            if kind == .folder { remember(asked, path) }
            folder = path
        }
        if last == "." || last == ".." { return nil }
        return step(folder, last)?.0
    }

    /// One name inside a folder that is already known to be fine. nil = a link that leads out of the root.
    private func step(_ folder: String, _ name: String) -> (String, Kind)? {
        var path = folder + "/" + name
        var kind = PathResolver.kind(path)
        if kind == .missing, let real = lookUp(name, in: folder) {
            // (No "real != name" here: Swift calls the two Unicode forms of a name equal, the file system does not.)
            path = folder + "/" + real
            kind = PathResolver.kind(path)
        }
        if kind == .link {
            guard let real = PathResolver.realPath(path) else { return (path, .missing) }
            guard real == root || real.hasPrefix(root + "/") else { return nil }
            kind = PathResolver.kind(real)
        }
        return (path, kind)
    }

    private func knownFolder(_ asked: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return folders[asked]
    }

    private func remember(_ asked: String, _ path: String) {
        lock.lock(); defer { lock.unlock() }
        if folders.count > 4000 { folders = [:] }
        folders[asked] = path
    }

    private func lookUp(_ name: String, in folder: String) -> String? {
        guard let stamp = PathResolver.stamp(folder) else { return nil }
        lock.lock()
        let known = indexes[folder]
        lock.unlock()
        if let known, known.stamp == stamp { return known.names[PathResolver.fold(name)] }
        guard let list = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return nil }
        var names: [String: String] = [:]
        names.reserveCapacity(list.count)
        for item in list {
            let key = PathResolver.fold(item)
            if names[key] == nil { names[key] = item }
        }
        lock.lock()
        if indexes.count > 400 { indexes = [:] }
        indexes[folder] = Index(stamp: stamp, names: names)
        lock.unlock()
        return names[PathResolver.fold(name)]
    }

    static func fold(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.lowercased()
    }

    private static func kind(_ path: String) -> Kind {
        var info = stat()
        guard lstat(path, &info) == 0 else { return .missing }
        switch info.st_mode & S_IFMT {
        case S_IFLNK: return .link
        case S_IFDIR: return .folder
        default: return .file
        }
    }

    private static func stamp(_ folder: String) -> Stamp? {
        var info = stat()
        guard stat(folder, &info) == 0 else { return nil }
        #if canImport(Darwin)
        return Stamp(seconds: info.st_mtimespec.tv_sec, nanoseconds: info.st_mtimespec.tv_nsec)
        #else
        return Stamp(seconds: info.st_mtim.tv_sec, nanoseconds: info.st_mtim.tv_nsec)
        #endif
    }

    static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
