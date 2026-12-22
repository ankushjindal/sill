import Foundation

// Darbar's own file (DARBAR.md). Pure (Foundation), so Tests/checks/door-policy compiles it.

/// Which connection at the remote door is which phone's. Every phone reaches Darbar Screen as a WebRTC data channel
/// that this process pipes to its own remote door (DarbarScreenHost's PeerSession), so at the door they all come from
/// 127.0.0.1. Counted by that address, one phone's refusals are every phone's: on 22 Dec 2026 a phone that had just been
/// removed was refused five times, 127.0.0.1 was backed off for 300 s, and pairing it again failed too. So each link
/// session says here, before it dials, that it will, and then the local port it dials from; the door asks whose port a
/// loopback connection comes from (`DoorPolicy.Source`). Only this process writes it: another program on this Mac that
/// dials the door is `other`, and counts by its address as before.
package final class RelayLinks: @unchecked Sendable {
    package static let shared = RelayLinks()

    enum Whose: Equatable {
        /// this link session's (its name)
        case link(String)
        /// not known, while this link session is dialing: its port may be said in a moment, and it is most likely its own
        case notYet(String)
        /// not one of ours
        case other
    }

    private let lock = NSLock()
    private var dialing: Set<String> = []
    private var names: [UInt16: String] = [:]

    package init() {}

    /// A link session is about to dial the door.
    package func dials(_ name: String) { lock.withLock { _ = dialing.insert(name) } }

    /// It is connected, from this local port. nil: the system did not say, so it stays the likely one of any port not known.
    package func connected(_ name: String, port: UInt16?) {
        guard let port else { return }
        lock.withLock {
            dialing.remove(name)
            names[port] = name
        }
    }

    /// It is over: its port may be anyone's next.
    package func ended(_ name: String) {
        lock.withLock {
            dialing.remove(name)
            for port in names.filter({ $0.value == name }).keys { names[port] = nil }
        }
    }

    func whose(port: UInt16) -> Whose {
        lock.withLock {
            if let name = names[port] { return .link(name) }
            return dialing.min().map(Whose.notYet) ?? .other
        }
    }
}
