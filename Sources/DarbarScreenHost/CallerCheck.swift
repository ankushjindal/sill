// Darbar Screen (Darbar's own file; DARBAR.md). Not part of upstream Sill.
import Darwin
import Foundation
import Security

/// Who is on the other end of a control connection, and whether it may have the pairing secret.
///
/// The socket is 0600, so only this user's processes reach it. But agents run as this user too, and the
/// pairing link lets whoever holds it pair a device that sees and types on this Mac (sill.md §3, "What passing
/// it through our server means"). Opening a pairing window is nearly as strong: an app that can record the
/// screen reads the code it put up, the very case upstream refuses for a device's own ask from this Mac
/// (sill:Sources/SillHost/DoorPolicy.swift:684-700, rule 4). So `offerForHub`, `pairHere`, `pairState`,
/// `pairCancel`, `showPairing`, `devices` (the phones' names) and `quit` are
/// answered only for a caller whose code signature passes `requirement`: signed by this copy's own team and
/// one of the allowed identifiers (Darbar.app, com.chartmath.darbar.mac). bun is deliberately not allowed: it is
/// signed with our team inside Darbar.app, and any agent could run it with a script of its own.
///
/// A copy with no team (ad hoc, a test build) refuses them all outright (review L1): an identifier is all
/// it could check, and any process of this user can sign itself ad hoc with any identifier. Only a test run from
/// Terminal, `DARBAR_SCREEN_KEEPER=dev`, checks the identifier alone, and says so in the log. Releases are
/// Developer ID signed.
///
/// The peer is read by audit token (LOCAL_PEERTOKEN), never by pid, so a pid reused between accept and the
/// check names no other process. The Security calls are those sill:Sources/SillMenuBar/UpdateInstaller.swift:
/// 398-402 and :914-919 already make, there by pid.
enum CallerCheck {
    struct Peer {
        var uid: uid_t
        var pid: pid_t
        var token: audit_token_t?
    }

    // <sys/un.h>: SOL_LOCAL 0, LOCAL_PEERPID 0x002, LOCAL_PEERTOKEN 0x006. Spelled out so the build does not
    // depend on how the SDK's macros import.
    private static let solLocal: Int32 = 0
    private static let localPeerPID: Int32 = 0x002
    private static let localPeerToken: Int32 = 0x006

    /// The identifiers that may ask for the secret: Info.plist `DarbarScreenCallers` (an array), else Darbar.app.
    static let callers: [String] = {
        let listed = (Bundle.main.object(forInfoDictionaryKey: "DarbarScreenCallers") as? [String]) ?? []
        let clean = listed.filter { id in !id.isEmpty && id.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" } }
        return clean.isEmpty ? ["com.chartmath.darbar.mac"] : clean
    }()

    /// This process's team identifier, from its own signature; nil for ad hoc or unsigned code.
    static let ownTeam: String? = {
        var me: SecCode?
        var onDisk: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me,
              SecCodeCopyStaticCode(me, [], &onDisk) == errSecSuccess, let onDisk,
              SecCodeCopySigningInformation(onDisk, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let d = info as? [String: Any],
              let team = d[kSecCodeInfoTeamIdentifier as String] as? String,
              !team.isEmpty, team.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
        return team
    }()

    /// A test run by hand (main.swift): DARBAR_SCREEN_KEEPER=dev.
    static let devRun = ProcessInfo.processInfo.environment["DARBAR_SCREEN_KEEPER"] == "dev"

    /// Whether `offerForHub`, `showPairing` and `quit` can be answered at all: a team to check, or a dev run.
    static var answersPairingVerbs: Bool { ownTeam != nil || devRun }

    /// "team" when a caller must carry this copy's team, "identifier" when only its identifier is checked (no team,
    /// a dev run), "refused" when the three verbs are refused to everyone (no team, kept by the launcher).
    static var mode: String { ownTeam != nil ? "team" : (devRun ? "identifier" : "refused") }

    static let requirementText: String = {
        let ids = callers.map { "identifier \"\($0)\"" }.joined(separator: " or ")
        guard let team = ownTeam else { return ids }
        return "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\" and (\(ids))"
    }()

    static let requirement: SecRequirement? = {
        var req: SecRequirement?
        guard SecRequirementCreateWithString(requirementText as CFString, [], &req) == errSecSuccess else { return nil }
        return req
    }()

    /// The peer of a connected unix socket.
    static func peer(of fd: Int32) -> Peer {
        var uid: uid_t = 0, gid: gid_t = 0
        if getpeereid(fd, &uid, &gid) != 0 { uid = uid_t.max }
        var pid: pid_t = 0
        var pidLength = socklen_t(MemoryLayout<pid_t>.size)
        if getsockopt(fd, solLocal, localPeerPID, &pid, &pidLength) != 0 { pid = 0 }
        var token = audit_token_t()
        var tokenLength = socklen_t(MemoryLayout<audit_token_t>.size)
        let haveToken = getsockopt(fd, solLocal, localPeerToken, &token, &tokenLength) == 0
        return Peer(uid: uid, pid: pid, token: haveToken ? token : nil)
    }

    /// Whether the peer's running code satisfies `requirement`.
    static func allowed(_ peer: Peer) -> Bool {
        guard answersPairingVerbs, let token = peer.token, let requirement else { return false }
        let data = withUnsafeBytes(of: token) { Data($0) }
        let attributes = [kSecGuestAttributeAudit as String: data] as CFDictionary
        var guest: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &guest) == errSecSuccess, let guest else { return false }
        return SecCodeCheckValidity(guest, [], requirement) == errSecSuccess
    }
}
