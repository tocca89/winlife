// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "WinLife",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "WinLife",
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
            ]
        ),
        .testTarget(
            name: "WinLifeTests",
            dependencies: ["WinLife"],
            path: "Tests/WinLifeTests",
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
    ]
)
