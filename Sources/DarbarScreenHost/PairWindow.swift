// Darbar Screen (Darbar's own file; DARBAR.md). Not part of upstream Sill.
import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SillHostCore

/// "Pair iPhone or iPad": the QR code, the 12-digit code and the time left, for each offer the host makes (one
/// window, shown again with the same code while it is open). Closing it cancels the pairing, and the code dies with
/// it (as sill:Sources/SillMenuBar/PairDeviceWindow.swift:103-106).
///
/// Left out of screen sharing (`sharingType = .none`, PairDeviceWindow.swift:41-44 and PairingWindowSharing.swift):
/// Screen Sharing, Apple Remote Desktop and VNC apps do not show it. Upstream's note applies: ScreenCaptureKit may
/// ignore it from macOS 15, and what keeps the code off every device is the Desktop stream leaving the host's own
/// windows out.
@MainActor
final class PairWindowController: NSWindowController, NSWindowDelegate {
    private let onClose: () -> Void
    private let headline = NSTextField(labelWithString: "Pair iPhone or iPad")
    private let qr = NSImageView()
    private let code = NSTextField(labelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private var button: NSButton?
    private var expiresAt: Date?
    private var ticker: Timer?
    /// A code is on screen (not yet used, expired, stopped or cancelled).
    private var showingCode = false

    init(onClose: @escaping () -> Void) {
        self.onClose = onClose
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 470), styleMask: [.titled, .closable],
                              backing: .buffered, defer: true)
        window.title = "Darbar Screen"
        window.isReleasedWhenClosed = false
        window.sharingType = .none
        window.collectionBehavior.insert([.moveToActiveSpace, .fullScreenAuxiliary])
        super.init(window: window)
        window.delegate = self
        build()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    private func build() {
        headline.font = .systemFont(ofSize: 17, weight: .semibold)
        headline.alignment = .center
        qr.imageScaling = .scaleProportionallyUpOrDown
        code.font = .monospacedDigitSystemFont(ofSize: 26, weight: .semibold)
        code.alignment = .center
        code.isSelectable = false
        detail.alignment = .center
        detail.textColor = .secondaryLabelColor
        detail.preferredMaxLayoutWidth = 300
        let button = NSButton(title: "Cancel", target: self, action: #selector(buttonClicked(_:)))
        button.keyEquivalent = "\u{1b}"
        self.button = button

        let stack = NSStackView(views: [headline, qr, code, detail, button])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 24, left: 24, bottom: 20, right: 24)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            qr.widthAnchor.constraint(equalToConstant: 240),
            qr.heightAnchor.constraint(equalToConstant: 240),
            detail.widthAnchor.constraint(lessThanOrEqualToConstant: 300),
        ])
        window?.contentView = content
    }

    /// Shows `offer`: forward and key when it was opened on this Mac (a click in Darbar's menu); in front without
    /// taking the keyboard when a device opened it by asking at the home door (PairDeviceWindow.swift:57-80).
    func show(_ offer: RemoteAccess.PairingOffer) {
        guard let window else { return }
        let wasVisible = window.isVisible
        showingCode = true
        if offer.byDevice {
            headline.stringValue = "\(offer.requestedBy ?? "A device") wants to pair"
        } else {
            headline.stringValue = "Pair iPhone or iPad"
        }
        qr.image = Self.qrImage(offer.url, points: 240)
        qr.isHidden = false
        code.stringValue = offer.groupedCode
        code.isHidden = false
        button?.title = "Cancel"
        expiresAt = offer.expiresAt
        tick()
        startTicker()
        if !wasVisible { window.center() }
        if offer.byDevice {
            window.orderFrontRegardless()
        } else {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        }
    }

    /// The pairing's outcome, from the host's status (RemoteStatus.Pairing, sill:Sources/SillHost/HostStatus.swift:226-235).
    func follow(_ pairing: RemoteStatus.Pairing?) {
        guard let window, window.isVisible, showingCode else { return }
        switch pairing {
        case .open?:
            break
        case .paired(let name)?:
            finish("Paired with \(name). It can now open this Mac’s screen in Darbar.")
        case .expired?:
            finish("The code expired. Open pairing again for a new one.")
        case .stopped?:
            finish("Five wrong codes: pairing stopped. Open pairing again for a new code.")
        case .closed?, nil:
            close()                                             // cancelled elsewhere (or remote access turned off)
        }
    }

    private func finish(_ text: String) {
        showingCode = false
        stopTicker()
        qr.image = nil
        qr.isHidden = true
        code.isHidden = true
        detail.stringValue = text
        button?.title = "Done"
    }

    private func tick() {
        guard showingCode, let expiresAt else { return }
        let left = max(0, Int(expiresAt.timeIntervalSinceNow.rounded()))
        let time = String(format: "%d:%02d", left / 60, left % 60)
        detail.stringValue = "Open Screen in Darbar on your iPhone, or scan this code with Sill on an iPhone or iPad. "
            + "This code works once, for \(time)."
    }

    private func startTicker() {
        guard ticker == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    @objc private func buttonClicked(_ sender: Any?) {
        window?.close()                                         // windowWillClose cancels, as Sill's Cancel does
    }

    func windowWillClose(_ notification: Notification) {
        stopTicker()
        showingCode = false
        onClose()                                               // a no-op once the code was used, expired or stopped
    }

    /// CIQRCodeGenerator at level M (PairDeviceWindow.swift:560-563), each module drawn as whole pixels with no
    /// smoothing, on white with a 4-module quiet zone (the generator's own margin is 1).
    static func qrImage(_ text: String, points: CGFloat) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage,
              let raw = CIContext(options: [.useSoftwareRenderer: true]).createCGImage(output, from: output.extent) else { return nil }
        let extra = 3                                            // modules added on each side
        let modules = raw.width + 2 * extra
        let perModule = max(1, Int((points * 2) / CGFloat(modules)))
        let size = modules * perModule
        guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.interpolationQuality = .none
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
        let inset = CGFloat(extra * perModule), side = CGFloat(raw.width * perModule)
        ctx.draw(raw, in: CGRect(x: inset, y: inset, width: side, height: side))
        guard let image = ctx.makeImage() else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: points, height: points))
    }
}
