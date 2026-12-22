// Darbar Screen (Darbar's own file; DARBAR.md). Not part of upstream Sill.
import AppKit
import SillHostCore

extension NSWindow {
    /// In front of every app's windows, and with the keyboard where macOS lets it. NSApp.activate() is only a request: when
    /// another app is active (Darbar.app, whose button asked for this window) macOS 14 may refuse it, and a window ordered
    /// front in an app that is not active stays behind that app's (Ankush, 22 Dec: "it still remains backward").
    func comeForward() {
        NSApp.activate()
        makeKeyAndOrderFront(nil)
        orderFrontRegardless()
    }
}

/// Devices: the iPhones and iPads allowed to open this Mac's screen, each with Remove, and "Pair a Device…". An entry
/// nobody expected is the signal that a pairing link went astray (sill.md §3, rule 4); Remove is one click and closes
/// its sessions (sill:Sources/SillHost/RemoteAccess.swift:458-490). Rebuilt on every status change while on screen.
@MainActor
final class DevicesWindowController: NSWindowController, NSWindowDelegate {
    private unowned let host: ScreenHost
    private let list = NSStackView()
    private let problem = NSTextField(wrappingLabelWithString: "")
    /// The fingerprints behind the Remove buttons, by tag.
    private var ids: [String] = []
    private var shown: [PairedDeviceSummary]?

    init(host: ScreenHost) {
        self.host = host
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 240), styleMask: [.titled, .closable],
                              backing: .buffered, defer: true)
        window.title = "Darbar Screen: Devices"
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert([.moveToActiveSpace, .fullScreenAuxiliary])
        super.init(window: window)
        window.delegate = self
        build()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    private func build() {
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 10
        problem.textColor = .systemRed
        problem.preferredMaxLayoutWidth = 410
        problem.isHidden = true
        let pair = NSButton(title: "Pair a Device…", target: self, action: #selector(pairClicked(_:)))
        let stack = NSStackView(views: [list, problem, pair])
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

    func show() {
        guard let window else { return }
        shown = nil
        refresh(force: true)
        if !window.isVisible { window.center() }
        window.comeForward()
    }

    func refresh(force: Bool = false) {
        guard force || window?.isVisible == true else { return }
        let paired = host.snapshot.remote?.paired ?? []
        guard paired != shown else { return }
        shown = paired
        for view in list.arrangedSubviews {
            list.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        ids = paired.map(\.id)
        if paired.isEmpty {
            let none = NSTextField(labelWithString: "No iPhone or iPad can open this Mac’s screen yet.")
            none.textColor = .secondaryLabelColor
            list.addArrangedSubview(none)
        }
        for (i, device) in paired.enumerated() {
            list.addArrangedSubview(row(device, tag: i))
        }
    }

    private func row(_ device: PairedDeviceSummary, tag: Int) -> NSView {
        let name = NSTextField(labelWithString: device.name)
        name.font = .systemFont(ofSize: 13, weight: .semibold)
        let detail = NSTextField(labelWithString: Self.detail(device))
        detail.textColor = .secondaryLabelColor
        let words = NSStackView(views: [name, detail])
        words.orientation = .vertical
        words.alignment = .leading
        words.spacing = 2
        words.widthAnchor.constraint(equalToConstant: 320).isActive = true
        let remove = NSButton(title: "Remove", target: self, action: #selector(removeClicked(_:)))
        remove.tag = tag
        let line = NSStackView(views: [words, remove])
        line.orientation = .horizontal
        line.spacing = 12
        return line
    }

    /// "Paired 3 Dec 2026 · last connected 2 hours ago, through a relay on this Mac".
    static func detail(_ d: PairedDeviceSummary) -> String {
        var parts = ["Paired " + d.pairedAt.formatted(date: .abbreviated, time: .omitted)]
        if let seen = d.lastSeen {
            let ago = RelativeDateTimeFormatter().localizedString(for: seen, relativeTo: Date())
            parts.append("last connected " + ago + (d.lastRoute.map { ", \($0)" } ?? ""))
        }
        return parts.joined(separator: " · ")
    }

    @objc private func removeClicked(_ sender: NSButton) {
        guard ids.indices.contains(sender.tag) else { return }
        let why = host.removeDevice(ids[sender.tag])
        problem.stringValue = why.map { "Couldn’t remove it: \($0)" } ?? ""
        problem.isHidden = why == nil
        refresh(force: true)
    }

    @objc private func pairClicked(_ sender: Any?) {
        let why = host.openPairing()
        problem.stringValue = why ?? ""
        problem.isHidden = why == nil
    }

    func windowWillClose(_ notification: Notification) {
        shown = nil
    }
}
