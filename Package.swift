// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MiBandKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "MiBandKit", targets: ["MiBandKit"])],
    targets: [
        .target(
            name: "MiBandKit",
            path: "Sources",
            resources: [.process("Packages"), .copy("Freeband.txt")],
            linkerSettings: [.linkedLibrary("sqlite3"), .linkedLibrary("z")]
        ),
        .testTarget(name: "MiBandKitTests", dependencies: ["MiBandKit"], path: "Tests/MiBandKitTests")
    ]
)
