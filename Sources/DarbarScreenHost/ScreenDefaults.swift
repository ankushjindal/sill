// Darbar Screen (Darbar's own file; DARBAR.md). Not part of upstream Sill.
import CoreGraphics
import Foundation
import SillHostCore

/// Darbar Screen's settings: Sill.app's defaults (`HostConfig.app`, sill:Sources/SillHost/HostConfig.swift:123-130)
/// with ours laid over them. Never the full initialiser (HostConfig.swift:79-82): a knob added upstream then
/// keeps upstream's default until we decide ours (DARBAR.md, "Monthly rebase").
///
/// Every connection reaches this Mac through the Darbar relay (brahma → the runner → 127.0.0.1:7455), which the
/// host counts as away (sill:Sources/SillHost/OriginPolicy.swift:56-60, AwayPolicy.swift:18-20). So the away pair
/// is the quality people see: 8 Mbps per 60 fps at Retina, not upstream's 4 Mbps at points (HostConfig.swift:112).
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
    }

    static let remotePort = 7455
    static let awayBitrate = 8_000_000
    static let awayCaptureScale: CGFloat = 2

    static func config(_ d: UserDefaults = .standard) -> HostConfig {
        var c = HostConfig.app
        // The remote door, on 7455: the runner dials it on loopback for each relay session.
        c.remoteAccess = d.object(forKey: Key.remoteAccess) as? Bool ?? true
        c.remotePort = d.object(forKey: Key.remotePort) as? Int ?? remotePort
        // Never the internet: the relay arrives on loopback, which the remote door admits as `relay`
        // (OriginPolicy.swift:131-136) without this switch.
        c.internetAccess = false
        c.awayBitrate = d.object(forKey: Key.awayBitrate) as? Int ?? awayBitrate
        c.awayCaptureScale = CGFloat(d.object(forKey: Key.awayCaptureScale) as? Double ?? Double(awayCaptureScale))
        // Private API off (sill.md §2 table): the virtual display looks up CGVirtualDisplay by name.
        c.virtualDisplay = d.object(forKey: Key.virtualDisplay) as? Bool ?? false
        // Off: the phone's audio session is shared with Darbar's voice notes and Reading (sill.md §3, Audio session).
        c.sendAudio = d.object(forKey: Key.sendAudio) as? Bool ?? false
        // Peer-to-peer Wi-Fi costs every Wi-Fi stream its steadiness (HostConfig.swift:28-34); the relay needs none.
        c.directWireless = false
        c.offConsoleView = false
        // Within the bounds the pipeline supports (HostConfig.swift:139-148): 1-200 Mbps, Retina or points.
        return c.validated()
    }
}
