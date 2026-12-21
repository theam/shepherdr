// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Shepherdr",
    platforms: [.macOS(.v14), .iOS("26.0")],
    products: [
        .library(name: "ShepherdrCore", targets: ["ShepherdrCore"]),
        .library(name: "ShepherdrTerminalUI", targets: ["ShepherdrTerminalUI"]),
        .library(name: "ShepherdrMarkdown", targets: ["ShepherdrMarkdown"]),
        .library(name: "ShepherdrDictation", targets: ["ShepherdrDictation"]),
        // The relay's wire protocol, shared by the Mac and Shepherdr Remote on iOS.
        .library(name: "ShepherdrRemote", targets: ["ShepherdrRemote"]),
        .executable(name: "shepherdr-probe", targets: ["ShepherdrProbe"]),
        .executable(name: "shepherdr", targets: ["ShepherdrApp"])
    ],
    dependencies: [
        // AppKit renderer: no Metal toolchain, binary framework, or build plugin required.
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.10.1"),
        .package(url: "https://github.com/werk-42/swift-markdown-engine.git", exact: "0.16.0"),
        // On-device speech to text (NVIDIA Parakeet TDT v3): the engine and version theam/scribe uses,
        // so both share one downloaded model.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.13.4")
    ],
    targets: [
        // AgentTools: the command line and skills Shepherdr installs on each machine for agents.
        // Compass: the contract, page template and starter prompt of the Compass folder.
        // Updater: the script that replaces the app with a new release.
        .target(name: "ShepherdrRemote"),
        .target(name: "ShepherdrCore", dependencies: ["ShepherdrRemote"], resources: [.copy("Resources/AgentTools"), .copy("Resources/Compass"),
                                                   .copy("Resources/Updater"), .copy("Resources/Presentation")]),
        .target(name: "ShepherdrMarkdown",
                dependencies: ["ShepherdrCore", .product(name: "MarkdownEngine", package: "swift-markdown-engine"),
                               .product(name: "MarkdownEngineCodeBlocks", package: "swift-markdown-engine")],
                resources: [.copy("Resources/MarkdownEngine-LICENSE")]),
        .target(name: "ShepherdrTerminalUI",
                dependencies: ["ShepherdrCore", .product(name: "SwiftTerm", package: "SwiftTerm")],
                resources: [.copy("Resources/SwiftTerm-LICENSE"), .copy("Resources/Fonts")]),
        .target(name: "ShepherdrDictation",
                dependencies: [.product(name: "FluidAudio", package: "FluidAudio")],
                resources: [.copy("Resources/FluidAudio-LICENSE")]),
        .executableTarget(name: "ShepherdrProbe", dependencies: ["ShepherdrCore"]),
        .executableTarget(name: "ShepherdrApp", dependencies: ["ShepherdrCore", "ShepherdrTerminalUI", "ShepherdrDictation", "ShepherdrMarkdown"], path: "App",
                         exclude: ["Assets.xcassets", "Shepherdr.entitlements"]), // Xcode handles the app icon and signing.
        .testTarget(name: "ShepherdrCoreTests", dependencies: ["ShepherdrCore"],
                    resources: [.copy("Fixtures")]),
        .testTarget(name: "ShepherdrMediaTests", dependencies: ["ShepherdrApp", "ShepherdrCore", "ShepherdrMarkdown"]),
        .testTarget(name: "ShepherdrTerminalUITests", dependencies: ["ShepherdrCore", "ShepherdrTerminalUI",
                                                                    .product(name: "SwiftTerm", package: "SwiftTerm")])
    ]
)
