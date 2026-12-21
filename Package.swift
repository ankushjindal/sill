// swift-tools-version:5.9
// Modified for Darbar: adds the DarbarScreenHost product and target (Darbar Screen, the Mac host inside Darbar.app), and the
// WebRTC binary package for that target alone. See DARBAR.md.
import PackageDescription

let package = Package(
    name: "Sill",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "StreamProtocol", targets: ["StreamProtocol"]),
        // The CLI keeps the product name SillHost, so `swift run -c release SillHost …` and
        // .build/release/SillHost are what they always were.
        .executable(name: "SillHost", targets: ["SillHostCLI"]),
        // Sill.app's executable. Scripts/make-app.sh wraps it into the bundle and signs it.
        .executable(name: "SillMenuBar", targets: ["SillMenuBar"]),
        .executable(name: "DarbarScreenHost", targets: ["DarbarScreenHost"]),
        // No product for SillHostCore: the iOS project links this package and must never see it.
    ],
    dependencies: [
        // Google's WebRTC, built unmodified by stasel (BSD 3-Clause; macOS 12+). Pinned exactly; DarbarScreenHost only.
        .package(url: "https://github.com/stasel/WebRTC.git", exact: "159.0.0"),
    ],
    targets: [
        .target(name: "StreamProtocol"),
        // The Mac host itself (capture, encode, network, input, virtual display), shared by the CLI
        // and the menu bar app; they reach it through `package` access. The folder keeps its old
        // name (Sources/SillHost) so the paths in the docs and the VirtualDisplayProbe symlink to
        // ../SillHost/VirtualDisplay.swift stay valid.
        .target(name: "SillHostCore", dependencies: ["StreamProtocol"], path: "Sources/SillHost"),
        // The command-line host: flags, the run loop, the Terminal permission hint.
        .executableTarget(name: "SillHostCLI", dependencies: ["SillHostCore", "StreamProtocol"]),
        // The menu bar app: status item, Settings and Log windows (AppKit lifecycle, SwiftUI panes).
        .executableTarget(name: "SillMenuBar", dependencies: ["SillHostCore", "StreamProtocol"]),
        .executableTarget(name: "DarbarScreenHost",
                          dependencies: ["SillHostCore", "StreamProtocol", .product(name: "WebRTC", package: "WebRTC")]),
        // Milestone 3 spike: virtual display + window move + capture. Its VirtualDisplay.swift
        // is a symlink to the host's copy. Not shipped.
        .executableTarget(name: "CaptureProbe"),
        .executableTarget(name: "VirtualDisplayProbe"),
    ]
)
