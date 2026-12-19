// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AsteroidOSSyncKit",
    platforms: [.iOS(.v16), .macOS(.v13)], // macOS lets `swift test` run on CI hosts
    products: [
        .library(name: "AsteroidOSSyncKit", targets: ["AsteroidOSSyncKit"])
    ],
    dependencies: [
        .package(url: "https://github.com/orlandos-nl/Citadel.git", exact: "0.11.1"),
        .package(url: "https://github.com/Joannis/swift-nio-ssh.git", "0.3.4" ..< "0.4.0"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.81.0"),
        // Mock BLE stack: native on device, simulated watch in simulator/tests.
        .package(url: "https://github.com/nordicsemi/IOS-CoreBluetooth-Mock.git", from: "1.1.2")
    ],
    targets: [
        .target(
            name: "AsteroidOSSyncKit",
            dependencies: [
                .product(name: "Citadel", package: "citadel"),
                .product(name: "NIOSSH", package: "swift-nio-ssh"),
                .product(name: "NIO", package: "swift-nio"),
                .product(name: "CoreBluetoothMock", package: "IOS-CoreBluetooth-Mock")
            ]
        ),
        .testTarget(
            name: "AsteroidOSSyncKitTests",
            dependencies: [
                "AsteroidOSSyncKit",
                .product(name: "CoreBluetoothMock", package: "IOS-CoreBluetooth-Mock")
            ]
        )
    ]
)

