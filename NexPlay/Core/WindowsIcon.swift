import Foundation

/// 12.4.0: the picture of a Windows program (.exe) as an .ico file with one size, which iOS can draw. PC games showed the
/// same blue placeholder in the library although nearly every game carries its own icon.
enum WindowsIcon {
    /// The largest icon of the first icon group, or nil. Reads only the resource section, up to 64 MB of it.
    static func ico(of url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        func bytes(_ offset: Int, _ count: Int) -> [UInt8] {
            guard offset >= 0, count > 0, (try? handle.seek(toOffset: UInt64(offset))) != nil,
                  let data = try? handle.read(upToCount: count) else { return [] }
            return [UInt8](data)
        }
        let dos = bytes(0, 64)
        guard dos.count == 64, dos[0] == 0x4d, dos[1] == 0x5a else { return nil }
        let pe = number(dos, 60, 4)
        let head = bytes(pe, 24)
        guard head.count == 24, number(head, 0, 4) == 0x4550 else { return nil }
        let table = bytes(pe + 24 + number(head, 20, 2), min(number(head, 6, 2), 96) * 40)
        var section = 0
        while section + 40 <= table.count {
            if Array(table[section..<section + 5]) == Array(".rsrc".utf8) {
                let size = min(number(table, section + 16, 4), 64 << 20)
                return ico(resources: bytes(number(table, section + 20, 4), size), address: number(table, section + 12, 4))
            }
            section += 40
        }
        return nil
    }

    /// `address`: where the section lies in memory; the entries give their data's place that way.
    static func ico(resources: [UInt8], address: Int) -> Data? {
        guard let groups = folder(resources, 0).first(where: { $0.id == 14 && $0.isFolder }),
              let icons = folder(resources, 0).first(where: { $0.id == 3 && $0.isFolder }) else { return nil }
        // The first group is the one Windows shows for the program.
        guard let first = folder(resources, groups.offset).first, let group = data(resources, first, address) else { return nil }
        let count = number(group, 4, 2)
        guard number(group, 2, 2) == 1, count > 0, count <= 64 else { return nil }
        var best: (side: Int, depth: Int, at: Int)?
        for index in 0..<count {
            let at = 6 + index * 14
            guard at + 14 <= group.count else { break }
            let side = group[at] == 0 ? 256 : Int(group[at])
            let depth = number(group, at + 6, 2)
            if let known = best, known.side > side || (known.side == side && known.depth >= depth) { continue }
            best = (side, depth, at)
        }
        guard let best else { return nil }
        let wanted = number(group, best.at + 12, 2)
        guard let entry = folder(resources, icons.offset).first(where: { $0.id == wanted }),
              let picture = data(resources, entry, address), picture.count > 40 else { return nil }
        // ICONDIR, one ICONDIRENTRY (the group's first 8 bytes, size, offset), the picture.
        var out: [UInt8] = [0, 0, 1, 0, 1, 0]
        out += group[best.at..<best.at + 8]
        out += little(picture.count) + little(22)
        out += picture
        return Data(out)
    }

    private struct Entry { var id: Int; var isFolder: Bool; var offset: Int }

    private static func folder(_ data: [UInt8], _ at: Int) -> [Entry] {
        guard at >= 0, at + 16 <= data.count else { return [] }
        let count = min(number(data, at + 12, 2) + number(data, at + 14, 2), 4096)
        var entries: [Entry] = []
        for index in 0..<count {
            let place = at + 16 + index * 8
            guard place + 8 <= data.count else { break }
            let name = number(data, place, 4), target = number(data, place + 4, 4)
            entries.append(Entry(id: name & 0x8000_0000 != 0 ? -1 : name, isFolder: target & 0x8000_0000 != 0, offset: target & 0x7fff_ffff))
        }
        return entries
    }

    /// The bytes behind an entry; a folder of languages gives its first one.
    private static func data(_ resources: [UInt8], _ entry: Entry, _ address: Int) -> [UInt8]? {
        var leaf = entry
        var depth = 0
        while leaf.isFolder {
            depth += 1
            guard depth < 4, let next = folder(resources, leaf.offset).first else { return nil }
            leaf = next
        }
        let start = number(resources, leaf.offset, 4) - address
        let size = number(resources, leaf.offset + 4, 4)
        guard leaf.offset + 16 <= resources.count, start >= 0, size > 0, size <= resources.count, start <= resources.count - size else { return nil }
        return Array(resources[start..<start + size])
    }

    private static func little(_ value: Int) -> [UInt8] { (0..<4).map { UInt8((value >> ($0 * 8)) & 0xff) } }

    private static func number(_ data: [UInt8], _ at: Int, _ size: Int) -> Int {
        guard at >= 0, at + size <= data.count else { return 0 }
        return (0..<size).reduce(0) { $0 | Int(data[at + $1]) << ($1 * 8) }
    }
}
