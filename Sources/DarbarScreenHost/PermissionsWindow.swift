// Darbar Screen (Darbar's own file; DARBAR.md). Not part of upstream Sill.
import AppKit
import ApplicationServices
import CoreGraphics

/// Permissions: Screen Recording and control of the Mac ("Accessibility", named as this macOS names it:
/// ControlPermission), each with its state and an Allow button, asked from this
/// process (the grant is Darbar Screen's, never Darbar.app's). Both are optional: without them Screen stays idle
/// and Darbar's Mac settings ask again. Never opened at launch. Read fresh once a second while on screen, as Sill's pane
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
        let intro = NSTextField(wrappingLabelWithString: "Screen shows this Mac on your iPhone through Darbar. macOS asks you to allow two things; its lists may call it Darbar.")
        intro.preferredMaxLayoutWidth = 410
        let screenButton = NSButton(title: "Allow…", target: self, action: #selector(allowScreen(_:)))
        let accessButton = NSButton(title: "Allow…", target: self, action: #selector(allowAccess(_:)))
        let restartButton = NSButton(title: "Restart Darbar Screen", target: self, action: #selector(restart(_:)))
        self.screenButton = screenButton
        self.accessButton = accessButton
        self.restartButton = restartButton
        note.preferredMaxLayoutWidth = 410
        note.textColor = .secondaryLabelColor

        // A grid and plain constraints from the top down (22 Dec: with stacks in a stack, the first row was drawn over the
        // sentence above it on Ankush's Mac).
        let rows = NSGridView(views: [
            [words("Screen Recording", "to show this Mac’s screen"), screenState, screenButton],
            [words(ControlPermission.name, "to click and type from your iPhone"), accessState, accessButton],
        ])
        rows.rowSpacing = 14
        rows.columnSpacing = 12
        rows.rowAlignment = .none
        rows.column(at: 0).width = 240
        rows.column(at: 1).width = 76
        for n in 0..<rows.numberOfRows { rows.row(at: n).yPlacement = .center }

        let content = NSView()
        let all: [NSView] = [intro, rows, note, restartButton]
        for v in all {
            v.translatesAutoresizingMaskIntoConstraints = false
            v.setContentCompressionResistancePriority(.required, for: .vertical)
            v.setContentHuggingPriority(.required, for: .vertical)
            content.addSubview(v)
            v.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24).isActive = true
        }
        NSLayoutConstraint.activate([
            content.widthAnchor.constraint(equalToConstant: 460),
            intro.widthAnchor.constraint(equalToConstant: 410),
            note.widthAnchor.constraint(equalToConstant: 410),
            intro.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            rows.topAnchor.constraint(equalTo: intro.bottomAnchor, constant: 18),
            note.topAnchor.constraint(equalTo: rows.bottomAnchor, constant: 18),
            restartButton.topAnchor.constraint(equalTo: note.bottomAnchor, constant: 14),
            content.bottomAnchor.constraint(greaterThanOrEqualTo: restartButton.bottomAnchor, constant: 20),
        ])
        window?.contentView = content
    }

    private func words(_ title: String, _ why: String) -> NSView {
        let name = NSTextField(labelWithString: title)
        name.font = .systemFont(ofSize: 13, weight: .semibold)
        let reason = NSTextField(labelWithString: why)
        reason.textColor = .secondaryLabelColor
        let both = NSStackView(views: [name, reason])
        both.orientation = .vertical
        both.alignment = .leading
        both.spacing = 2
        both.setHuggingPriority(.required, for: .vertical)
        return both
    }

    func show() {
        guard let window else { return }
        refresh()
        if !window.isVisible { window.center() }
        window.comeForward()
        if ticker == nil {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            RunLoop.main.add(timer, forMode: .common)
            ticker = timer
        }
    }

    func refresh() {
        let screen = CGPreflightScreenCaptureAccess(), control = ControlPermission.now, access = control == .all
        screenState.stringValue = screen ? "Allowed" : "Not yet"
        accessState.stringValue = access ? "Allowed" : control == .some ? "Some apps" : "Not yet"
        screenButton?.isHidden = screen
        accessButton?.isHidden = access
        let restart = host.restartSuggested && !screen
        restartButton?.isHidden = !restart
        if restart {
            note.stringValue = "Turn on Darbar Screen (or Darbar) in System Settings. Then press Restart: macOS gives Screen Recording only after a restart."
        } else if control == .some {
            note.stringValue = "Your iPhone reaches only the apps you chose. Press Allow and choose all apps for Darbar Screen."
        } else if !access && ControlPermission.hasChoice {
            note.stringValue = "In System Settings, add Darbar Screen to the list and choose all apps, not “Choose Apps”. Without it, your iPhone can look but not click or type."
        } else if screen && access {
            note.stringValue = "All set."
        } else {
            note.stringValue = "Without these, Screen stays idle. You can allow them later in Darbar’s Mac settings."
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
