// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Fanboy",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "FanboyCore", targets: ["FanboyCore"]),
        .executable(name: "fanboyd", targets: ["fanboyd"]),
        .executable(name: "Fanboy", targets: ["FanboyApp"])
    ],
    targets: [
        .target(
            name: "CSMC",
            path: "Sources/CSMC",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation")
            ]
        ),
        .target(
            name: "FanboyCore",
            dependencies: ["CSMC"],
            path: "Sources/FanboyCore",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation")
            ]
        ),
        .executableTarget(
            name: "fanboyd",
            dependencies: ["FanboyCore"],
            path: "Sources/fanboyd"
        ),
        .executableTarget(
            name: "FanboyApp",
            dependencies: ["FanboyCore"],
            path: "Sources/FanboyApp"
        ),
        .testTarget(
            name: "FanboyCoreTests",
            dependencies: ["FanboyCore"],
            path: "Tests/FanboyCoreTests"
        )
    ]
)
