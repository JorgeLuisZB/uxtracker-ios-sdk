// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "UxTrackerSDK",
    platforms: [
        .iOS(.v13),
    ],
    products: [
        .library(name: "UxTrackerSDK", targets: ["UxTrackerSDK"]),
    ],
    targets: [
        .target(
            name: "UxTrackerSDK",
            path: "Sources/UxTrackerSDK",
            resources: [.copy("PrivacyInfo.xcprivacy")]
        ),
        .testTarget(
            name: "UxTrackerSDKTests",
            dependencies: ["UxTrackerSDK"],
            path: "Tests/UxTrackerSDKTests"
        ),
    ]
)
