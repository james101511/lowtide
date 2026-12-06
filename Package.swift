// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Lowtide",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "LowtideCore", targets: ["LowtideCore"]),
        .executable(name: "lowtide-batch", targets: ["LowtideBatch"]),
    ],
    targets: [
        .target(name: "LowtideCore"),
        .executableTarget(name: "LowtideBatch", dependencies: ["LowtideCore"]),
        .testTarget(name: "LowtideCoreTests", dependencies: ["LowtideCore"]),
    ]
)
