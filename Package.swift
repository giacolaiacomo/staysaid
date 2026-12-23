// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Voce",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(path: "terze/transcribe.cpp/bindings/swift"),
        // In-app updates (Sources/Voce/Aggiornamenti.swift). pacchetto.sh puts it in Contents/Frameworks.
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.0"),
    ],
    targets: [
        .target(name: "VoceCore"),
        .executableTarget(name: "staysaid-engine", dependencies: ["VoceCore", .product(name: "TranscribeCpp", package: "swift")]),
        .executableTarget(name: "Voce", dependencies: ["VoceCore", .product(name: "Sparkle", package: "Sparkle")],
                          linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]),
        // The MCP server: lets assistants read the meetings. VoceCore only, no engine.
        .executableTarget(name: "staysaid-mcp", dependencies: ["VoceCore"]),
        .executableTarget(name: "voce-icona", dependencies: ["VoceCore"]),
        .testTarget(name: "VoceCoreTests", dependencies: ["VoceCore"]),
    ]
)
