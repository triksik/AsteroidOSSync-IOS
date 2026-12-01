// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AsteroidOSSyncKit",
    platforms: [.iOS(.v16)],
    products: [
        .library(name: "AsteroidOSSyncKit", targets: ["AsteroidOSSyncKit"])
    ],
    targets: [
        .target(name: "AsteroidOSSyncKit")
    ]
)

