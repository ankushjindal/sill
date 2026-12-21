// Darbar Screen (Darbar's own file; DARBAR.md). Not part of upstream Sill.
import AppKit
import SillHostCore

/// Darbar Screen's AppKit side: the control socket first (it is also the one-copy lock), then the host. Its quit path
/// is Sill.app's (sill:Sources/SillMenuBar/AppDelegate.swift:122-177) minus the updater. The modal-loop rule of that
/// file holds here too: NSApp.terminate only from a run-loop Timer or a button (ScreenHost.terminateSoon).
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let host = ScreenHost()
    private var control: ControlServer?
    private var terminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A windowless app is exactly what automatic termination would end (AppDelegate.swift:69-71).
        ProcessInfo.processInfo.disableAutomaticTermination("Darbar Screen serves devices")
        ProcessInfo.processInfo.disableSuddenTermination()
        let host = self.host
        let server = ControlServer(path: ScreenPaths.socket,
                                   onLine: { client, line in Task { @MainActor in host.handle(client, line) } },
                                   onClose: { client in Task { @MainActor in host.closed(client) } })
        do {
            try server.start()
            control = server
            atexit { _ = unlink(ControlServer.boundPath) }
        } catch ControlServer.StartError.alreadyRunning {
            print("Another Darbar Screen answers on \(ScreenPaths.socket); this copy quits.")
            exit(0)
        } catch {
            // The host still runs, but with no home door and the remote door on 127.0.0.1 alone, nothing reaches it
            // until a restart gets the socket back: the runner can't hand it offers, Darbar.app can't see it.
            print("Control socket unavailable: \(error).")
        }
        // Signals (the keeper's SIGTERM is "Screen off"): the streamed window home and the display gone, then exit with
        // 128 + the signal, within 3 s (sill:Sources/SillHost/HostShutdown.swift:28-40).
        HostShutdown.install { [host] in host.coordinator }
        host.start()
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    /// Quit (our windows' Restart, the `quit` verb, logout): the streamed window goes home before AppKit exits, out of
    /// full screen first, waiting up to 2 s; a 4 s watchdog exits regardless (AppDelegate.swift:128-177).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if terminating { return .terminateNow }
        terminating = true
        let coordinator = host.coordinator
        guard let c = coordinator, c.stagedWindowIsFullScreen else {
            HostShutdown.releaseForQuit(coordinator: coordinator)
            return .terminateNow
        }
        print("Quit: taking the streamed window out of full screen first.")
        c.beginLeavingFullScreenForQuit()
        let deadline = Date().addingTimeInterval(2)
        let poll = Timer(timeInterval: 0.1, repeats: true) { timer in
            MainActor.assumeIsolated {
                guard c.stagedWindowSettled || Date() >= deadline else { return }
                timer.invalidate()
                HostShutdown.releaseForQuit(coordinator: c)
                NSApp.reply(toApplicationShouldTerminate: true)
            }
        }
        RunLoop.main.add(poll, forMode: .common)
        DispatchQueue.global().asyncAfter(deadline: .now() + 4) {
            print("Quit timed out; exiting anyway.")
            exit(0)
        }
        return .terminateLater
    }
}
