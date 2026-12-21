// Darbar Screen (Darbar's own file; DARBAR.md). Not part of upstream Sill.
import Foundation
import Security

/// `DarbarScreenHost --forget-identity` (review M2): deletes this Mac's Sill identity and trust list from the keychain,
/// for Darbar's uninstall. After it, a reinstall is a new Mac to every phone (a new Mac ID) and every phone pairs again.
///
/// The items are KeychainIdentityStore's (sill:Sources/SillHost/KeychainIdentityStore.swift:23-32, 61-66); its names are
/// internal to SillHostCore, so they are spelled again here and Darbar/check-patch.sh fails if upstream's change:
/// - the key: class key, application tag `me.saffer.sill.remote.host-key` (label "Sill Remote Access");
/// - generic passwords, service `me.saffer.sill.remote`, accounts `recognition-key`, `paired-devices`, `require-pairing`.
///
/// Which keychain is the one ScreenHost.makeRemoteAccess picks: the data-protection keychain under our access group when
/// this binary holds the entitlement (a build with our provisioning profile; only such a binary can delete those items),
/// and the login keychain for any bundled copy (where every build without the profile kept them, earlier betas
/// included). The bare .build binary kept them in memory: nothing to delete for it, but the login keychain's are
/// still deleted when it is asked, so a test can clean up after a bundled run.
///
/// Run it with Darbar Screen stopped: a running copy holds the identity in memory and would write the trust list
/// again at its next change. It says so when the control socket answers, and deletes anyway.
enum ForgetIdentity {
    static let service = "me.saffer.sill.remote"
    static let accounts = ["recognition-key", "paired-devices", "require-pairing"]
    static let keyTag = Data("me.saffer.sill.remote.host-key".utf8)

    /// The exit code: 0 when every item is gone (or was never there), 1 when one could not be deleted.
    static func run(accessGroup: String?) -> Int32 {
        if ControlServer.answers(ScreenPaths.socket) {
            print("Darbar Screen is running: it keeps its identity in memory until it stops. Deleting the keychain items anyway.")
        }
        var failed = false
        var scopes: [(name: String, attributes: [String: Any])] = [("the login keychain", [:])]
        if let accessGroup {
            scopes.insert(("the data-protection keychain (\(accessGroup))",
                           [kSecUseDataProtectionKeychain as String: true, kSecAttrAccessGroup as String: accessGroup]), at: 0)
        }
        for scope in scopes {
            var gone = 0
            var key: [String: Any] = [kSecClass as String: kSecClassKey, kSecAttrApplicationTag as String: keyTag]
            key.merge(scope.attributes) { _, new in new }
            switch delete(key) {
            case .success(let n): gone += n
            case .failure(let why): failed = true; print("Forget identity: the key in \(scope.name) couldn’t be deleted: \(why).")
            }
            for account in accounts {
                var item: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                           kSecAttrService as String: service, kSecAttrAccount as String: account]
                item.merge(scope.attributes) { _, new in new }
                switch delete(item) {
                case .success(let n): gone += n
                case .failure(let why): failed = true; print("Forget identity: \(account) in \(scope.name) couldn’t be deleted: \(why).")
                }
            }
            print("Forget identity: \(gone) item\(gone == 1 ? "" : "s") deleted from \(scope.name).")
        }
        return failed ? 1 : 0
    }

    private enum Outcome {
        case success(Int)
        case failure(String)
    }

    /// Deletes every item `query` matches. The login keychain may delete one match per call, so it repeats until
    /// none is left (at most 16 times).
    private static func delete(_ query: [String: Any]) -> Outcome {
        var deleted = 0
        for _ in 0..<16 {
            let status = SecItemDelete(query as CFDictionary)
            if status == errSecItemNotFound { return .success(deleted) }
            guard status == errSecSuccess else {
                return .failure(SecCopyErrorMessageString(status, nil).map { $0 as String } ?? "error \(status)")
            }
            deleted += 1
        }
        return .failure("still there after 16 deletions")
    }
}
