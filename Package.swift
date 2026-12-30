// swift-tools-version: 6.0
import PackageDescription
import Foundation

let features = ["Projects", "Notes", "Tasks", "Bookmarks", "Inbox", "Today", "Assistant"]
let grdb: Target.Dependency = .product(name: "GRDB", package: "GRDB.swift")
let modules = features.map { Target.Dependency.byName(name: "Recall" + $0) }

// Compile each plugin's host adapters in their owning layer. Plugin files are installed separately.
let layers = ["RecallContracts", "RecallPlatform", "RecallDesignSystem", "RecallShell"]
let adapterRoots = [
    "plugins/credentials/Sources": layers,
    "plugins/sites/Sources": ["RecallContracts", "RecallPlatform", "RecallDesignSystem"],
    "plugins/nexus-vault/Host": ["RecallPlatform", "RecallDesignSystem"]
]
func hostTarget(_ name: String, dependencies: [Target.Dependency] = [], resources: [Resource] = []) -> Target {
    let sources = ["Sources/\(name)"] + adapterRoots.keys.sorted().compactMap { root in
        adapterRoots[root]?.contains(name) == true ? "\(root)/\(name)" : nil
    }
    // Exclude siblings at each level so SwiftPM visits only the selected source trees.
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    func exclusions(in path: String) -> [String] {
        let children = (try? FileManager.default.contentsOfDirectory(atPath: root.appending(path: path).path)) ?? []
        return children.sorted().flatMap { child -> [String] in
            if child.hasPrefix(".") { return [] }
            let relative = path + child
            if sources.contains(relative) { return [] }
            if sources.contains(where: { $0.hasPrefix(relative + "/") }) {
                return exclusions(in: relative + "/")
            }
            return [relative]
        }
    }
    return .target(name: name, dependencies: dependencies, path: ".",
                   exclude: exclusions(in: ""), resources: resources)
}

let package = Package(
    name: "Recall",
    defaultLocalization: "en",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "Recall", targets: ["RecallApp"])],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.7.0"),
        .package(url: "https://github.com/gonzalezreal/textual.git", exact: "0.5.0"),
        // v0.7.0 pins two of its dependencies by revision.
        .package(url: "https://github.com/microsoft/SwiftStreamingMarkdown.git", revision: "5f7c04e0558df6146f90d482edb62cb456986bda")
    ],
    targets: [
        hostTarget("RecallContracts", resources: [.process("Sources/RecallContracts/Resources")]),
        hostTarget("RecallPlatform", dependencies: ["RecallContracts", grdb]),
        hostTarget("RecallDesignSystem", dependencies: [
            "RecallContracts",
            .product(name: "Textual", package: "textual"),
            .product(name: "SwiftStreamingMarkdown", package: "SwiftStreamingMarkdown")
        ], resources: [.process("Sources/RecallDesignSystem/Resources")]),
        hostTarget("RecallShell", dependencies: ["RecallContracts", "RecallDesignSystem"]),
        .target(name: "RecallSites", dependencies: ["RecallContracts", "RecallPlatform", grdb],
                path: "plugins/sites/Sources/RecallSites"),
        .testTarget(name: "SitesTests", dependencies: ["RecallSites", "RecallContracts", "RecallPlatform", grdb],
                    path: "plugins/sites/Tests/SitesTests"),
        .target(name: "RecallComposition", dependencies: modules + ["RecallContracts", "RecallPlatform", "RecallSites"]),
        .executableTarget(name: "RecallApp", dependencies: ["RecallComposition", "RecallShell"]),
        .testTarget(name: "RecallTests", dependencies: [
            "RecallComposition", "RecallContracts", "RecallDesignSystem", "RecallPlatform", "RecallProjects", "RecallShell", grdb
        ])
    ] + features.map { name in
        .target(name: "Recall" + name, dependencies: ["RecallContracts", "RecallPlatform", grdb])
    } + features.dropFirst().map { name in
        .testTarget(name: name + "Tests", dependencies: [
            .byName(name: "Recall" + name), "RecallContracts", "RecallPlatform", grdb
        ])
    }
)
