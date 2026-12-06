// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OmpDesktop",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "OmpDesktop", targets: ["OmpDesktop"])],
    dependencies: [
        .package(url: "https://github.com/Rajaniraiyn/CefSwift.git", revision: "c523c0266b6a631c1f7b56c82104293ea72addff")
    ],
    targets: [
        .target(name: "OmpCore"),
        .executableTarget(name: "OmpDesktop", dependencies: [
            "OmpCore", .product(name: "CefKit", package: "CefSwift"),
            .product(name: "CefSwiftUI", package: "CefSwift")
        ], resources: [.copy("Resources")], linkerSettings: [
            .unsafeFlags(["-Xlinker", "-platform_version", "-Xlinker", "macos", "-Xlinker", "14.0", "-Xlinker", "27.2"])
        ]),
        .executableTarget(name: "OmpCheck", dependencies: ["OmpCore"], path: "Tests/OmpCoreTests", resources: [.copy("Fixtures")])
    ],
    swiftLanguageModes: [.v5]
)
