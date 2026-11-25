// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Den",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Den", targets: ["Den"]),
        .executable(name: "den-hook", targets: ["DenHook"]),
    ],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", from: "1.2.0"),
        .package(url: "https://github.com/gonzalezreal/swift-markdown-ui", from: "2.4.0"),
    ],
    targets: [
        // Pure logic, no AppKit/SwiftUI: status reducer, launch commands, path extraction, pet packs.
        .target(name: "DenCore"),
        .executableTarget(
            name: "Den",
            dependencies: [
                "DenCore",
                .product(name: "SwiftTerm", package: "SwiftTerm"),
                .product(name: "MarkdownUI", package: "swift-markdown-ui"),
            ],
            resources: [.copy("Resources/Pets")]
        ),
        // Tiny helper the agents' hooks call; appends one JSON line per event for the app to read.
        .executableTarget(name: "DenHook"),
        .testTarget(name: "DenCoreTests", dependencies: ["DenCore"]),
    ]
)
