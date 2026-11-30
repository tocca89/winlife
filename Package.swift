// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "WinLife",
    platforms: [.macOS(.v14)],
    targets: [
        // SMC access, value encoding and the XPC protocol shared by the app and its privileged helper.
        // Nonisolated by default (no main actor: the helper has no UI).
        .target(
            name: "WinLifeBatteryCore",
            path: "Sources/WinLifeBatteryCore",
            linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("Security")]
        ),
        // Privileged launchd daemon (Battery module): the only process that writes SMC keys.
        // Bundled by build.sh into WinLife.app/Contents/MacOS and registered with SMAppService.daemon.
        .executableTarget(
            name: "WinLifeHelper",
            dependencies: ["WinLifeBatteryCore"],
            path: "Sources/WinLifeHelper",
            linkerSettings: [.linkedFramework("IOKit")]
        ),
        .executableTarget(
            name: "WinLife",
            dependencies: ["WinLifeBatteryCore"],
            path: "Sources/WinLife",
            swiftSettings: [
                // Everything runs on the main thread unless marked `nonisolated` / `@concurrent`.
                // See CONCURRENCY.md.
                .defaultIsolation(MainActor.self),
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("PDFKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Vision"),
                .linkedFramework("Carbon"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("IOKit"),
            ]
        ),
        .testTarget(
            name: "WinLifeTests",
            dependencies: ["WinLife", "WinLifeBatteryCore"],
            path: "Tests/WinLifeTests",
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
    ]
)
