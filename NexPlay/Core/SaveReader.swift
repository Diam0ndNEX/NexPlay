import Foundation

// 11.0.0: reads RPG Maker's save list (global.rpgsave / global.rmmzsave), so Saves can show each slot's play time and
// title instead of only a file name. Read only: saves are never written from here. Foundation only.

struct SaveSlotInfo: Equatable {
    var title: String
    /// As the game shows it: "03:12:45".
    var playtime: String
    var date: Date?
    var party: Int
}

enum SaveReader {
    /// Slot number -> what the game's own load screen shows.
    static func slots(json text: String) -> [Int: SaveSlotInfo] {
        guard let list = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [Any] else { return [:] }
        var result: [Int: SaveSlotInfo] = [:]
        for (index, item) in list.enumerated() {
            guard let entry = item as? [String: Any] else { continue }
            let stamp = (entry["timestamp"] as? NSNumber)?.doubleValue
            result[index] = SaveSlotInfo(title: entry["title"] as? String ?? "", playtime: entry["playtime"] as? String ?? "",
                                         date: stamp.map { Date(timeIntervalSince1970: $0 / 1000) },
                                         party: ((entry["characters"] ?? entry["faces"]) as? [Any])?.count ?? 0)
        }
        return result
    }

    /// MV: LZString.compressToBase64 of the JSON.
    static func mv(_ data: Data) -> String? {
        String(data: data, encoding: .utf8).flatMap { LZString.decompressFromBase64($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    /// MZ: a zlib stream whose bytes were written as text (each byte one character). Returns the raw deflate part.
    static func mzDeflate(_ data: Data) -> Data? {
        var bytes = Data()
        if let text = String(data: data, encoding: .utf8) {
            for scalar in text.unicodeScalars {
                guard scalar.value < 256 else { return nil }
                bytes.append(UInt8(scalar.value))
            }
        } else {
            bytes = data
        }
        // Two bytes of zlib header in front, four of checksum behind.
        guard bytes.count > 6, bytes[bytes.startIndex] & 0x0F == 8 else { return nil }
        return Data(bytes.dropFirst(2).dropLast(4))
    }
}

/// pieroxy's lz-string format (MIT, https://github.com/pieroxy/lz-string), decompression only; own code.
enum LZString {
    static func decompressFromBase64(_ text: String) -> String? {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=".utf8)
        var values = [Int](repeating: -1, count: 256)
        for (index, byte) in alphabet.enumerated() { values[Int(byte)] = index }
        let input = Array(text.utf8)
        guard !input.isEmpty, input.allSatisfy({ values[Int($0)] >= 0 }) else { return nil }
        return decompress(count: input.count, reset: 32) { $0 < input.count ? values[Int(input[$0])] : 0 }
    }

    private static func decompress(count: Int, reset: Int, next: (Int) -> Int) -> String? {
        var value = next(0), position = reset, index = 1
        func bits(_ number: Int) -> Int {
            var result = 0
            for shift in 0..<number {
                if value & position > 0 { result |= 1 << shift }
                position >>= 1
                if position == 0 {
                    position = reset
                    value = next(index)
                    index += 1
                }
            }
            return result
        }
        var dictionary: [[UInt16]] = [[], [], []]
        var enlarge = 4, width = 3
        let first: [UInt16]
        switch bits(2) {
        case 0: first = [UInt16(bits(8))]
        case 1: first = [UInt16(bits(16))]
        case 2: return ""
        default: return nil
        }
        dictionary.append(first)
        var previous = first
        var output = first
        while true {
            if index > count { return nil }
            var code = bits(width)
            switch code {
            case 0, 1:
                dictionary.append([UInt16(bits(code == 0 ? 8 : 16))])
                code = dictionary.count - 1
                enlarge -= 1
            case 2:
                return String(decoding: output, as: UTF16.self)
            default: break
            }
            if enlarge == 0 { enlarge = 1 << width; width += 1 }
            let entry: [UInt16]
            if code < dictionary.count {
                entry = dictionary[code]
            } else if code == dictionary.count, let head = previous.first {
                entry = previous + [head]
            } else {
                return nil
            }
            guard let head = entry.first else { return nil }
            output += entry
            dictionary.append(previous + [head])
            enlarge -= 1
            previous = entry
            if enlarge == 0 { enlarge = 1 << width; width += 1 }
        }
    }
}
