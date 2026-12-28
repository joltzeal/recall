// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NexusVaultPlugin",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "nexus-vault", targets: ["NexusVault"])],
    targets: [
        .executableTarget(name: "NexusVault"),
        .testTarget(name: "NexusVaultTests", dependencies: ["NexusVault"], path: "Tests")
    ]
)
