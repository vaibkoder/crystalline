// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Crystalline",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "CrystallineCore", targets: ["CrystallineCore"]),
        .executable(name: "Crystalline", targets: ["Crystalline"]),
        .executable(name: "crystalline-cli", targets: ["crystalline-cli"]),
    ],
    targets: [
        .target(name: "CrystallineCore"),
        .executableTarget(name: "Crystalline", dependencies: ["CrystallineCore"]),
        .executableTarget(name: "crystalline-cli", dependencies: ["CrystallineCore"]),
        .testTarget(name: "CrystallineCoreTests", dependencies: ["CrystallineCore"]),
        .testTarget(name: "CrystallineTests", dependencies: ["Crystalline"]),
    ]
)
