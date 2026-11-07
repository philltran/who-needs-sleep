import CoreWLAN
import Foundation

/// A sighting of a Wi‑Fi network in a scan.
public struct WiFiSighting {
    public let ssid: String
    public let bssid: String?
    /// Signal strength in dBm; closer to 0 is stronger.
    public let rssi: Int
    /// Noise in dBm.
    public let noise: Int
    public let channel: Int?
    fileprivate let network: CWNetwork
}

/// The network the Wi‑Fi interface is on right now.
public struct CurrentWiFiNetwork: Equatable, Sendable {
    /// Nil when macOS redacts the name, which it does unless this process has
    /// Location permission.
    public let ssid: String?
    /// Signal strength in dBm.
    public let rssi: Int
}

public enum WiFiError: Error, Equatable {
    /// macOS reports no Wi‑Fi interface.
    case noInterface
    /// The Wi‑Fi interface is turned off.
    case poweredOff
    case scanFailed(code: Int, description: String)
    case joinFailed(code: Int, description: String)
}

/// The Wi‑Fi interface, as hotspot failover and switch-back need it: scan for a
/// network by name, join it, leave the current network and read what it's on.
///
/// Network names are only visible to a process with Location permission.
/// Without it, scans match nothing by name and the current network reads with
/// a nil `ssid`. Callers request permission first.
public protocol WiFiInterface {
    var isPoweredOn: Bool { get }
    /// Nil when the interface isn't on any network.
    func currentNetwork() -> CurrentWiFiNetwork?
    /// Scans for networks named `ssid`, strongest first. An empty result means
    /// the network isn't visible.
    func scan(ssid: String) throws(WiFiError) -> [WiFiSighting]
    /// Joins a scanned network with its password.
    func join(_ sighting: WiFiSighting, password: String) throws(WiFiError)
    /// Leaves the current network. macOS may then auto-join a saved network.
    func disassociate()
}

/// The CoreWLAN WiFiInterface backend, for the default Wi‑Fi interface
/// (`CWInterface.h` documents the Location requirement).
///
/// Every call blocks while CoreWLAN works; a scan takes a few seconds.
public final class CoreWLANWiFi: WiFiInterface {
    private let interface: CWInterface

    public init() throws(WiFiError) {
        guard let interface = CWWiFiClient.shared().interface() else { throw .noInterface }
        self.interface = interface
    }

    public var isPoweredOn: Bool {
        interface.powerOn()
    }

    public func currentNetwork() -> CurrentWiFiNetwork? {
        let ssid = interface.ssid()
        let rssi = interface.rssiValue()
        // A redacted name still leaves a non-zero signal reading while
        // associated, so that alone counts as being on a network.
        guard ssid != nil || rssi != 0 else { return nil }
        return CurrentWiFiNetwork(ssid: ssid, rssi: rssi)
    }

    public func scan(ssid: String) throws(WiFiError) -> [WiFiSighting] {
        guard isPoweredOn else { throw .poweredOff }
        let networks: Set<CWNetwork>
        do {
            networks = try interface.scanForNetworks(withName: ssid)
        } catch {
            let error = error as NSError
            throw .scanFailed(code: error.code, description: error.localizedDescription)
        }
        return networks
            .filter { $0.ssid == ssid }
            .map {
                WiFiSighting(
                    ssid: ssid, bssid: $0.bssid, rssi: $0.rssiValue, noise: $0.noiseMeasurement,
                    channel: $0.wlanChannel?.channelNumber, network: $0)
            }
            .sorted { $0.rssi > $1.rssi }
    }

    public func join(_ sighting: WiFiSighting, password: String) throws(WiFiError) {
        do {
            try interface.associate(to: sighting.network, password: password)
        } catch {
            let error = error as NSError
            throw .joinFailed(code: error.code, description: error.localizedDescription)
        }
    }

    public func disassociate() {
        interface.disassociate()
    }
}
