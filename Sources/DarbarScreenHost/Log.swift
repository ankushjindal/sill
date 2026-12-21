// Darbar Screen (Darbar's own file; DARBAR.md). Not part of upstream Sill.
import Foundation
import SillHostCore

/// Our lines go where the host's go: stdout and the log file. Shadows `Swift.print` in this module
/// only, as sill:Sources/SillMenuBar/AppLog.swift:5-7 does for Sill.app (SillHostCore has its own,
/// sill:Sources/SillHost/HostLog.swift:224-228).
func print(_ items: Any..., separator: String = " ", terminator: String = "\n") {
    HostLog.shared.line(items.map { String(describing: $0) }.joined(separator: separator))
}

/// Where Darbar Screen keeps its things.
enum ScreenPaths {
    /// The control socket (plans/4.2-runner/screen-beta4-plan.md, "Contract v2" and "Contract notes"):
    /// ~/Darbar/.runner/screen-ctl/ctl.sock, 0600 in a 0700 folder. The runner sends offers and asks status on it; Darbar.app
    /// asks status and opens our windows. DARBAR_HOME moves ~/Darbar (as Darbar.app's AppConfig.swift does);
    /// DARBAR_SCREEN_SOCKET names the socket itself (tests only).
    static var socket: String {
        let env = ProcessInfo.processInfo.environment
        if let p = env["DARBAR_SCREEN_SOCKET"], !p.isEmpty { return p }
        let darbar = env["DARBAR_HOME"].flatMap { (p: String) -> URL? in p.isEmpty ? nil : URL(fileURLWithPath: p, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Darbar", isDirectory: true)
        return darbar.appendingPathComponent(".runner/screen-ctl/ctl.sock").path
    }

    /// ~/Library/Logs/Darbar/Screen.log (HostLog makes the folder; it rotates at 10 MB).
    static var logFile: URL {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library")
        return library.appendingPathComponent("Logs/Darbar/Screen.log")
    }
}
