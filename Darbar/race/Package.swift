// swift-tools-version:5.9
// The first message on Screen's channel, many times over (Darbar's own; not shipped). See run.sh.
import PackageDescription
let package = Package(
    name: "race", platforms: [.macOS(.v14)],
    dependencies: [.package(url: "https://github.com/stasel/WebRTC.git", exact: "159.0.0")],
    targets: [.executableTarget(name: "race", dependencies: [.product(name: "WebRTC", package: "WebRTC")])]
)
