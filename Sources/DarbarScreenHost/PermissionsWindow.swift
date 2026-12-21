// Darbar Screen (Darbar's own file; DARBAR.md). Not part of upstream Sill.
import AppKit
import ApplicationServices
import CoreGraphics

/// Permissions: Screen Recording and Accessibility, each with its state and an Allow button, asked from this
/// process (the grant is Darbar Screen's, never Darbar.app's). Both are optional: without them Screen stays idle
/// and Darbar's menu asks again. Never opened at launch. Read fresh once a second while on screen, as Sill's pane
/// does (sill:Sources/SillMenuBar/Permissions.swift:13-15).
@MainActor
final class PermissionsWindowController: NSWindowController, NSWindowDelegate {
    private unowned let host: ScreenHost
    private let screenState = NSTextField(labelWithString: "")
    private let accessState = NSTextField(labelWithString: "")
    private let note = NSTextField(wrappingLabelWithString: "")
    private var screenButton: NSButton?
    private var accessButton: NSButton?
    private var restartButton: NSButton?
    private var ticker: Timer?

    init(host: ScreenHost) {
        self.host = host
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 260), styleMask: [.titled, .closable],
                              backing: .buffered, defer: true)
        window.title = "Darbar Screen: Permissions"
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert([.moveToActiveSpace, .fullScreenAuxiliary])
        super.init(window: window)
        window.delegate = self
        build()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    private func build() {
        let intro = NSTextField(wrappingLabelWithString: "Screen shows this Mac on your iPhone through Darbar. macOS asks you to allow it twice.")
        intro.preferredMaxLayoutWidth = 410
        let screenButton = NSButton(title: "Allow…", target: self, action: #selector(allowScreen(_:)))
        let accessButton = NSButton(title: "Allow…", target: self, action: #selector(allowAccess(_:)))
        let restartButton = NSButton(title: "Restart Darbar Screen", target: self, action: #selector(restart(_:)))
        self.screenButton = screenButton
        self.accessButton = accessButton
        self.restartButton = restartButton
        note.preferredMaxLayoutWidth = 410
        note.textColor = .secondaryLabelColor

        let rows = NSStackView(views: [
            row("Screen Recording", "to show this Mac’s screen", screenState, screenButton),
            row("Accessibility", "to click and type from your iPhone", accessState, accessButton),
        ])
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 12

        let stack = NSStackView(views: [intro, rows, note, restartButton])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: 460),
        ])
        window?.contentView = content
    }

    private func row(_ title: String, _ why: String, _ state: NSTextField, _ button: NSButton) -> NSView {
        let name = NSTextField(labelWithString: title)
        name.font = .systemFont(ofSize: 13, weight: .semibold)
        let reason = NSTextField(labelWithString: why)
        reason.textColor = .secondaryLabelColor
        let words = NSStackView(views: [name, reason])
        words.orientation = .vertical
        words.alignment = .leading
        words.spacing = 2
        let line = NSStackView(views: [words, state, button])
        line.orientation = .horizontal
        line.spacing = 12
        words.widthAnchor.constraint(equalToConstant: 240).isActive = true
        state.widthAnchor.constraint(equalToConstant: 80).isActive = true
        return line
    }

    func show() {
        guard let window else { return }
        refresh()
        if !window.isVisible { window.center() }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        if ticker == nil {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            RunLoop.main.add(timer, forMode: .common)
            ticker = timer
        }
    }

    func refresh() {
        let screen = CGPreflightScreenCaptureAccess(), access = AXIsProcessTrusted()
        screenState.stringValue = screen ? "Allowed" : "Not yet"
        accessState.stringValue = access ? "Allowed" : "Not yet"
        screenButton?.isHidden = screen
        accessButton?.isHidden = access
        let restart = host.restartSuggested && !screen
        restartButton?.isHidden = !restart
        if restart {
            note.stringValue = "macOS gives Screen Recording to Darbar Screen only after it restarts. Allow it in System Settings, then restart it here; Darbar starts it again."
        } else if screen && access {
            note.stringValue = "All set."
        } else {
            note.stringValue = "Without these, Screen stays idle. You can allow them later from Darbar’s menu."
        }
    }

    @objc private func allowScreen(_ sender: Any?) { host.requestScreenRecording(); refresh() }
    @objc private func allowAccess(_ sender: Any?) { host.requestAccessibility(); refresh() }
    @objc private func restart(_ sender: Any?) { host.terminateSoon() }

    func windowWillClose(_ notification: Notification) {
        ticker?.invalidate()
        ticker = nil
    }
}
