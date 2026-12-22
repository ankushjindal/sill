// Darbar Screen (Darbar's own file; DARBAR.md). Not part of upstream Sill.
import CoreGraphics
import Foundation
import SillHostCore

/// Darbar Screen's settings: Sill.app's defaults (`HostConfig.app`, sill:Sources/SillHost/HostConfig.swift:123-130)
/// with ours laid over them. Never the full initialiser (HostConfig.swift:79-82): a knob added upstream then
/// keeps upstream's default until we decide ours (DARBAR.md, "Monthly rebase").
///
/// Every connection reaches this Mac as a WebRTC data channel, phone to Mac directly (brahma only introduces the two;
/// Contract v2), which PeerSession pipes to the remote door on 127.0.0.1:7455. The door listens on 127.0.0.1 alone and
/// there is no home door (StreamServer's DarbarDoors, review H3), so a loopback source is the only kind, and the host
/// counts it as a relay, away (sill:Sources/SillHost/OriginPolicy.swift:56-60, AwayPolicy.swift:18-20). So the away
/// pair is the quality people see: 8 Mbps per 60 fps at Retina, not upstream's 4 Mbps at points (HostConfig.swift:112).
enum ScreenDefaults {
    /// UserDefaults keys (this executable's own domain). Only for tuning and side-by-side tests; nothing writes
    /// them. Internet access has no key: it is always off.
    enum Key {
        static let remoteAccess = "Darbar.remoteAccess"
        static let remotePort = "Darbar.remotePort"
        static let awayBitrate = "Darbar.awayBitrate"
        static let awayCaptureScale = "Darbar.awayCaptureScale"
        static let sendAudio = "Darbar.sendAudio"
        static let virtualDisplay = "Darbar.virtualDisplay"
        static let askedScreenRecording = "Darbar.askedScreenRecording"
        static let askedAccessibility = "Darbar.askedAccessibility"
        static let phonesSeen = "Darbar.phonesSeen"
    }

    /// When each paired phone last connected, by its key's prefix (as HostSettings.remoteDevicesSeen, sill:Sources/
    /// SillMenuBar/HostSettings.swift:200-220). Display only: who gets in never rests on it.
    static func phonesSeen(_ d: UserDefaults = .standard) -> [String: (at: Date, route: String)] {
        var out: [String: (at: Date, route: String)] = [:]
        for (prefix, value) in d.dictionary(forKey: Key.phonesSeen) ?? [:] {
            guard let entry = value as? [String: Any], let at = entry["at"] as? Double, let route = entry["route"] as? String else { continue }
            out[prefix] = (Date(timeIntervalSince1970: at), route)
        }
        return out
    }

    /// Kept at most once a minute for a phone; only the phones in `keep` (the paired ones) stay.
    static func remember(_ prefix: String, at: Date, route: String, keep: Set<String>, _ d: UserDefaults = .standard) {
        var raw = d.dictionary(forKey: Key.phonesSeen) ?? [:]
        if let entry = raw[prefix] as? [String: Any], let last = entry["at"] as? Double, at.timeIntervalSince1970 - last < 60 { return }
        raw[prefix] = ["at": at.timeIntervalSince1970, "route": route] as [String: Any]
        d.set(raw.filter { keep.contains($0.key) }, forKey: Key.phonesSeen)
    }

    static let remotePort = 7455
    static let awayBitrate = 8_000_000
    static let awayCaptureScale: CGFloat = 2

    static func config(_ d: UserDefaults = .standard) -> HostConfig {
        var c = HostConfig.app
        // The remote door, on 7455 (127.0.0.1 only): each PeerSession dials it for its data channel.
        c.remoteAccess = d.object(forKey: Key.remoteAccess) as? Bool ?? true
        c.remotePort = d.object(forKey: Key.remotePort) as? Int ?? remotePort
        // Never the internet: every session arrives on loopback, which the remote door admits as `relay`
        // (OriginPolicy.swift:131-136) without this switch. Off also means no router port mapping.
        c.internetAccess = false
        c.awayBitrate = d.object(forKey: Key.awayBitrate) as? Int ?? awayBitrate
        c.awayCaptureScale = CGFloat(d.object(forKey: Key.awayCaptureScale) as? Double ?? Double(awayCaptureScale))
        // Private API off (sill.md §2 table): the virtual display looks up CGVirtualDisplay by name.
        c.virtualDisplay = d.object(forKey: Key.virtualDisplay) as? Bool ?? false
        // Off: the phone's audio session is shared with Darbar's voice notes and Reading (sill.md §3, Audio session).
        c.sendAudio = d.object(forKey: Key.sendAudio) as? Bool ?? false
        // Peer-to-peer Wi-Fi costs every Wi-Fi stream its steadiness (HostConfig.swift:28-34), and it is the home
        // listener's, which Darbar Screen doesn't have.
        c.directWireless = false
        c.offConsoleView = false
        // Within the bounds the pipeline supports (HostConfig.swift:139-148): 1-200 Mbps, Retina or points.
        return c.validated()
    }
}
