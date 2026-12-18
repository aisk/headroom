// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Headroom",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "Headroom", targets: ["Headroom"]),
    ],
    targets: [
        // Everything below the UI: the Headroom Script interpreter (Script), the Headroom profile (Profile), the
        // macOS probes (Probes, Cli), the bundled providers (Providers), refreshing and settings (Usage, Settings).
        // The scripts themselves are copied into the app bundle by scripts/build-app.sh.
        .target(name: "HeadroomCore"),
        // The menu bar app: status item, popover panel and settings window.
        .executableTarget(
            name: "Headroom",
            dependencies: ["HeadroomCore"],
            exclude: ["Resources"]
        ),
        .testTarget(name: "HeadroomCoreTests", dependencies: ["HeadroomCore"]),
    ]
)
