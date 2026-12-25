// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "dismena",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "DismenaKit", targets: ["DismenaKit"]),
        .executable(name: "dismena", targets: ["dismena"]),
        .executable(name: "DismenaApp", targets: ["DismenaApp"]),
    ],
    targets: [
        .target(
            name: "DismenaKit",
            linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("Carbon"), .linkedFramework("AppKit")]
        ),
        .executableTarget(name: "dismena", dependencies: ["DismenaKit"]),
        .executableTarget(name: "DismenaApp", dependencies: ["DismenaKit"]),
        .testTarget(name: "DismenaKitTests", dependencies: ["DismenaKit"]),
    ]
)
