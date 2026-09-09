// swift-tools-version:6.1
import PackageDescription

let package = Package(
    name: "Perch",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "Perch", targets: ["Perch"]),
        .library(name: "PerchCore", targets: ["PerchCore"]),
    ],
    targets: [
        .target(name: "PerchCore"),
        .executableTarget(name: "Perch", dependencies: ["PerchCore"]),
        .testTarget(name: "PerchCoreTests", dependencies: ["PerchCore"]),
    ]
)
