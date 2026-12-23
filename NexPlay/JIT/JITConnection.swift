import Foundation
import NetworkExtension
import SwiftUI

// 12.0.0: NexPlay's own connection for JIT (extension NexPlayTunnel), so the LocalDevVPN app isn't needed. It claims
// 10.7.0.1 and turns packets for it around; no other traffic goes through it. LocalDevVPN still works: when 10.7.0.1
// answers already, NexPlay leaves everything as it is. iOS asks once whether NexPlay may add a VPN configuration.
@MainActor
final class JITConnection: ObservableObject {
    static let shared = JITConnection()
    static let extensionFile = "NexPlayTunnel.appex"
    static let entitlement = "com.apple.developer.networking.networkextension"

    /// NexPlay's own connection is on.
    @Published private(set) var isOn = false

    private var manager: NETunnelProviderManager?

    private init() {
        NotificationCenter.default.addObserver(forName: .NEVPNStatusDidChange, object: nil, queue: .main) { _ in
            Task { @MainActor in JITConnection.shared.readStatus() }
        }
    }

    private static var providerID: String? {
        guard let url = Bundle.main.builtInPlugInsURL?.appendingPathComponent(extensionFile) else { return nil }
        return Bundle(url: url)?.bundleIdentifier
    }

    /// Why this copy of NexPlay can't make its own connection (LocalDevVPN is used then), or nil.
    static var unavailableReason: String? {
        #if targetEnvironment(simulator)
        return "The iOS Simulator has no JIT connection."
        #else
        if getenv("LC_HOME_PATH") != nil { return "Not possible inside LiveContainer." }
        if providerID == nil { return "This copy of NexPlay was installed without its connection extension." }
        if DeviceInfo.hasEntitlement(entitlement) == false { return "Your signing app left out the network permission." }
        return nil
        #endif
    }

    static var isAvailable: Bool { unavailableReason == nil }
    static var name: String { isAvailable ? "NexPlay's Connection" : "LocalDevVPN" }

    var actionTitle: String {
        guard JITConnection.isAvailable else { return LocalDevVPN.actionTitle }
        return isOn ? "Disconnect" : "Connect"
    }

    /// The button on the JIT screens.
    func toggle() {
        guard JITConnection.isAvailable else {
            LocalDevVPN.open()
            return
        }
        if isOn {
            disconnect()
            return
        }
        Task {
            let problem = await connect()
            JITManager.shared.connectionChanged(problem)
        }
    }

    func disconnect() {
        AppLog.log("jit: own connection: off")
        manager?.connection.stopVPNTunnel()
    }

    /// Turns the connection on. nil = it is on, else what went wrong.
    func connect() async -> String? {
        if let reason = JITConnection.unavailableReason { return reason }
        guard let provider = JITConnection.providerID else { return "The connection extension is missing." }
        do {
            let found = try await NETunnelProviderManager.loadAllFromPreferences()
            let current = found.first ?? NETunnelProviderManager()
            let known = (current.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier
            if known != provider || !current.isEnabled {
                let configuration = NETunnelProviderProtocol()
                configuration.providerBundleIdentifier = provider
                configuration.serverAddress = "This device"
                configuration.disconnectOnSleep = false
                current.protocolConfiguration = configuration
                current.localizedDescription = "NexPlay JIT"
                current.isEnabled = true
                try await current.saveToPreferences()
                // iOS wants a saved configuration to be read again before its first start.
                try await current.loadFromPreferences()
            }
            manager = current
            if current.connection.status == .connected {
                tellProcess(current)
                readStatus()
                return nil
            }
            try current.connection.startVPNTunnel(options: ["pid": NSNumber(value: getpid())])
            for _ in 0..<60 {
                if current.connection.status == .connected { break }
                try await Task.sleep(nanoseconds: 250_000_000)
            }
            readStatus()
            let status = current.connection.status
            AppLog.log("jit: own connection: \(status == .connected ? "on" : "not connected, status \(status.rawValue)")")
            return status == .connected ? nil : "NexPlay's connection didn't start."
        } catch {
            let code = (error as NSError).code
            AppLog.log("jit: own connection failed: \((error as NSError).domain) \(code) \(error.localizedDescription)")
            return "NexPlay's connection couldn't be set up (\(error.localizedDescription)). Allow the VPN configuration when iOS asks: it only connects this device to itself."
        }
    }

    /// The connection outlived the last run of NexPlay: it ends when the process it knows is gone, so tell it the new one.
    private func tellProcess(_ manager: NETunnelProviderManager) {
        guard let session = manager.connection as? NETunnelProviderSession else { return }
        do {
            try session.sendProviderMessage(Data("pid \(getpid())".utf8), responseHandler: nil)
        } catch {
            AppLog.log("jit: own connection: message failed: \(error.localizedDescription)")
        }
    }

    private func readStatus() {
        let on = manager?.connection.status == .connected
        if on != isOn { isOn = on }
    }
}
