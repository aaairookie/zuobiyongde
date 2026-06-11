// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ScreenSage",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "ScreenSage", targets: ["ScreenSage"])
    ],
    targets: [
        .executableTarget(
            name: "ScreenSage",
            path: "Sources/ScreenSage",
            swiftSettings: [
                .unsafeFlags(["-Xfrontend", "-disable-round-trip-debug-types"])
            ]
        ),
        .testTarget(
            name: "ScreenSageTests",
            dependencies: ["ScreenSage"],
            path: "Tests/ScreenSageTests"
        )
    ]
)
