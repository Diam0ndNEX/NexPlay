import Foundation
import NetworkExtension

// 12.0.0: NexPlay's own connection for JIT, in place of the LocalDevVPN app. iOS only talks to its debug service over a
// network address that isn't the app's own, so this tunnel claims one address (10.7.0.1) and hands every packet
// for it straight back to this device with sender and receiver swapped. Nothing else goes through it, and nothing leaves
// the device: no server, no DNS, no other route.
final class PacketTunnelProvider: NEPacketTunnelProvider {
    /// The address the JIT helper connects to, and this device's own end of the tunnel. BCD's check in the Windows engine
    /// expects the latter in 10.7.x.x.
    private static let peer = "10.7.0.1"
    private static let own = "10.7.1.1"

    private var appPID: pid_t = 0
    private var appTimer: DispatchSourceTimer?
    private var missing = 0
    private let watchQueue = DispatchQueue(label: "nexplay.tunnel.app")

    override func startTunnel(options: [String: NSObject]?, completionHandler: @escaping (Error?) -> Void) {
        appPID = (options?["pid"] as? NSNumber)?.int32Value ?? 0
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
        let ipv4 = NEIPv4Settings(addresses: [Self.own], subnetMasks: ["255.255.255.255"])
        ipv4.includedRoutes = [NEIPv4Route(destinationAddress: Self.peer, subnetMask: "255.255.255.255")]
        settings.ipv4Settings = ipv4
        settings.mtu = 1500
        setTunnelNetworkSettings(settings) { [weak self] error in
            if error == nil {
                self?.pump()
                self?.watchApp()
            }
            completionHandler(error)
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        appTimer?.cancel()
        appTimer = nil
        completionHandler()
    }

    /// "pid 123": NexPlay was started again while the connection was still on.
    override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)?) {
        let words = String(decoding: messageData, as: UTF8.self).split(separator: " ")
        if words.count == 2, words[0] == "pid", let pid = pid_t(words[1]) {
            watchQueue.async { [weak self] in
                self?.appPID = pid
                self?.missing = 0
            }
        }
        completionHandler?(nil)
    }

    private func pump() {
        packetFlow.readPackets { [weak self] packets, protocols in
            guard let self else { return }
            var back: [Data] = []
            var kinds: [NSNumber] = []
            for (packet, kind) in zip(packets, protocols) {
                guard let turned = LoopbackPacket.turnedAround(packet) else { continue }
                back.append(turned)
                kinds.append(kind)
            }
            if !back.isEmpty { self.packetFlow.writePackets(back, withProtocols: kinds) }
            self.pump()
        }
    }

    /// Ends the connection once NexPlay is closed. Only "no such process" counts: if iOS doesn't let the extension ask,
    /// the connection stays until it is turned off.
    private func watchApp() {
        guard appPID > 0 else { return }
        let timer = DispatchSource.makeTimerSource(queue: watchQueue)
        timer.schedule(deadline: .now() + 20, repeating: 20)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            if kill(self.appPID, 0) != 0 && errno == ESRCH {
                self.missing += 1
                if self.missing >= 2 { self.cancelTunnelWithError(nil) }
            } else {
                self.missing = 0
            }
        }
        timer.resume()
        appTimer = timer
    }
}
