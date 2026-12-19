// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Naxus",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Naxus",
            path: "Sources/Naxus",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("WebKit"),
                .linkedFramework("Carbon"),
            ]
        )
    ]
)
