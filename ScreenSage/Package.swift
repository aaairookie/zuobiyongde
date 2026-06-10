// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ScreenSage",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "ScreenSage", targets: ["ScreenSage"])
    ],
    targets: [
        .executableTarget(
            name: "ScreenSage",
            path: "Sources/ScreenSage"
        ),
        .testTarget(
            name: "ScreenSageTests",
            dependencies: ["ScreenSage"],
            path: "Tests/ScreenSageTests"
        )
    ]
)
