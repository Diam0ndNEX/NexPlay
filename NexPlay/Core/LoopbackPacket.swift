import Foundation

/// 12.0.0: the whole work of NexPlay's own JIT connection (NexPlayTunnel): an IPv4 packet with sender and receiver
/// swapped. The IP and TCP checksums are sums over both addresses, so swapping leaves them right.
enum LoopbackPacket {
    static func turnedAround(_ packet: Data) -> Data? {
        guard packet.count >= 20, packet[packet.startIndex] >> 4 == 4 else { return nil }
        var bytes = [UInt8](packet)
        for i in 12..<16 { bytes.swapAt(i, i + 4) }
        return Data(bytes)
    }
}
