// Darbar Screen (Darbar's own file; DARBAR.md). Not part of upstream Sill.
import AppKit
import ApplicationServices
import Darwin

/// The permission that lets a phone click and type on this Mac: its name on this macOS, and how much of it was given.
///
/// UNTRIED (23 Dec 2026): written from Apple's news of 16 Nov 2026 and from other apps' reports on macOS 27.3 (26C62), not
/// run by us on any Mac yet. Try it on a fresh 27.3 Mac before it merges.
///
/// macOS 27.3 split the old permission. "Accessibility" is for assistive apps; controlling the Mac is "System & App
/// Protection Override", where a person can pick "Choose Apps". With that, `AXIsProcessTrusted()` still says true while
/// the Mac drops what we send to every other app. So on 27.3 we ask macOS about all applications, and then look at an app
/// that isn't ours to see that it really answers.
enum ControlPermission {
    enum Grant: String, Equatable {
        case all, some, none
    }

    /// what the system says and what a try showed. `reaches`: another app answered (true), refused (false), or neither
    static func grant(trusted: Bool, trustedForAll: Bool?, reaches: Bool?) -> Grant {
        guard trusted || trustedForAll == true else { return .none }
        if trustedForAll == false || reaches == false { return .some }
        return .all
    }

    /// the words System Settings uses on this macOS
    static func name(major: Int, minor: Int) -> String {
        if major > 27 || (major == 27 && minor >= 3) { return "System & App Protection Override" }
        if major == 27 { return "Device Control and Data Access" }
        return "Accessibility"
    }

    static var name: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return name(major: v.majorVersion, minor: v.minorVersion)
    }

    /// 27.3 and later: there is a choice between all apps and some
    static var hasChoice: Bool {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return v.majorVersion > 27 || (v.majorVersion == 27 && v.minorVersion >= 3)
    }

    @MainActor static var now: Grant {
        let trusted = AXIsProcessTrusted()
        guard hasChoice else { return trusted ? .all : .none }
        let forAll = target.map { AXIsProcessTrustedWithOptions([$0.key: $0.all] as CFDictionary) }
        let grant = Self.grant(trusted: trusted, trustedForAll: forAll, reaches: trusted ? reachesAnotherApp() : nil)
        if grant != last {
            last = grant
            print("Permissions: \(name): \(grant.rawValue) (trusted \(trusted), all apps \(forAll.map(String.init) ?? "not asked"))")
        }
        return grant
    }

    /// The system's own question. On 27.3 it is asked for all applications.
    static func ask() {
        var options: [CFString: Any] = [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true]
        if hasChoice, let t = target { options[t.key] = t.all }
        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    @MainActor private static var last: Grant?

    /// 27.3's two constants, looked up while running: an older SDK doesn't have them, and an older macOS mustn't need them.
    nonisolated(unsafe) private static let target: (key: CFString, all: CFString)? = {
        func constant(_ symbol: String) -> CFString? {
            guard let p = dlsym(UnsafeMutableRawPointer(bitPattern: -2), symbol) else { return nil }   // RTLD_DEFAULT
            return p.assumingMemoryBound(to: Unmanaged<CFString>.self).pointee.takeUnretainedValue()
        }
        guard let key = constant("kAXTrustedCheckOptionTargetBundleIdentifier"),
              let all = constant("kAXTrustedCheckTargetAllApplications") else { return nil }
        return (key, all)
    }()

    /// Asks the Dock, else the Finder, for its role: nothing changes on the Mac. Only a plain refusal counts as a no; an
    /// app that is busy or missing says nothing.
    @MainActor private static func reachesAnotherApp() -> Bool? {
        for id in ["com.apple.dock", "com.apple.finder"] {
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first else { continue }
            let element = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(element, 0.25)
            var role: CFTypeRef?
            switch AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) {
            case .success: return true
            case .apiDisabled: return false
            default: continue
            }
        }
        return nil
    }
}
