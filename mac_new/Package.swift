 // swift-tools-version:5.8
import PackageDescription

let package = Package(
    name: "NewMacImageSearchApp",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(
            name: "NewMacImageSearchApp",
            targets: ["NewMacImageSearchApp"]
        )
    ],
    dependencies: [],
    targets: [
        .executableTarget(
            name: "NewMacImageSearchApp",
            dependencies: [],
            path: "Sources/NewMacImageSearchApp",
            resources: [
                .copy("Resources/yupoo_batch_download.py"),
                .copy("Resources/yupoo_cascade_download.py"),
                .copy("Resources/_batch10_clean.txt"),
                .copy("Resources/yupoo_albums.json"),
            ],
            linkerSettings: [
                .linkedFramework("WebKit"),
                .linkedFramework("Vision"),
                .linkedFramework("CoreImage"),
                .linkedFramework("ImageIO"),
                .linkedFramework("CryptoKit"),
                .linkedLibrary("sqlite3"),
            ]
        ),
        .testTarget(
            name: "NewMacImageSearchAppTests",
            dependencies: ["NewMacImageSearchApp"],
            path: "Tests/NewMacImageSearchAppTests"
        )
    ]
)
