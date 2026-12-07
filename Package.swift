// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "SIPL",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "SIPL", targets: ["SIPL"])
    ],
    targets: [
        .systemLibrary(
            name: "CSQLite",
            path: "Sources/CSQLite"
        ),
        .executableTarget(
            name: "SIPL",
            dependencies: ["CSQLite"],
            path: "Sources/SIPL",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("Security"),
                .linkedFramework("CoreServices"),
                .linkedFramework("UserNotifications"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .testTarget(
            name: "SIPLTests",
            dependencies: ["SIPL"],
            path: "Tests/SIPLTests"
        )
    ]
)
