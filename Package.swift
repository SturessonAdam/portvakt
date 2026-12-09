// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Portvakt",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "Portvakt",
            path: "Sources/Portvakt",
            swiftSettings: [
                .defaultIsolation(MainActor.self),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                .enableUpcomingFeature("InferIsolatedConformances"),
            ]
        ),
    ]
)
