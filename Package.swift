// swift-tools-version:6.1
import PackageDescription

let package = Package(
    name: "Perch",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "Perch", targets: ["Perch"]),
        .library(name: "PerchCore", targets: ["PerchCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/swift-server-community/mqtt-nio.git", from: "2.13.0"),
    ],
    targets: [
        .target(name: "PerchCore", dependencies: [.product(name: "MQTTNIO", package: "mqtt-nio")]),
        .executableTarget(name: "Perch", dependencies: ["PerchCore"]),
        .testTarget(name: "PerchCoreTests", dependencies: ["PerchCore"]),
    ]
)
