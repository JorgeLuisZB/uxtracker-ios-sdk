// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "CluphySDK",
    platforms: [
        .iOS(.v13),
    ],
    products: [
        .library(name: "CluphySDK", targets: ["CluphySDK"]),
    ],
    targets: [
        .target(
            name: "CluphySDK",
            path: "Sources/CluphySDK",
            resources: [.copy("PrivacyInfo.xcprivacy")]
        ),
        .testTarget(
            name: "CluphySDKTests",
            dependencies: ["CluphySDK"],
            path: "Tests/CluphySDKTests"
        ),
    ]
)
