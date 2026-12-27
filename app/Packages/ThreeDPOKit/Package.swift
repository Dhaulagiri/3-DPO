// swift-tools-version: 6.2
import PackageDescription

// One target per module. The dependency lists below are the import table from
// docs/architecture.md; Tests/ArchitectureTests reads the sources and fails
// if a module imports another module it is not allowed to.

let package = Package(
    name: "ThreeDPOKit",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "Core", targets: ["Core"]),
        .library(name: "DesignDocument", targets: ["DesignDocument"]),
        .library(name: "AgentKit", targets: ["AgentKit"]),
        .library(name: "EngineBridge", targets: ["EngineBridge"]),
        .library(name: "ToolRelay", targets: ["ToolRelay"]),
        .library(name: "Viewport", targets: ["Viewport"]),
        .library(name: "MeshImport", targets: ["MeshImport"]),
        .library(name: "BambuCloud", targets: ["BambuCloud"]),
        .library(name: "Session", targets: ["Session"]),
        .library(name: "AppUI", targets: ["AppUI"]),
        .library(name: "TestSupport", targets: ["TestSupport"]),
        .executable(name: "3dpo-tool-relay", targets: ["ToolRelayCLI"]),
    ],
    targets: [
        .target(name: "Core"),
        .target(name: "DesignDocument", dependencies: ["Core"]),
        .target(name: "AgentKit", dependencies: ["Core"]),
        .target(name: "EngineBridge", dependencies: ["Core"]),
        .target(name: "Viewport", dependencies: ["Core"]),
        .target(name: "MeshImport", dependencies: ["Core"]),
        .target(name: "BambuCloud", dependencies: ["Core"]),
        // The relay's code is a library so that the package and the Xcode project can each wrap
        // it in a one-line executable without sharing a source file.
        .target(name: "ToolRelay", dependencies: ["Core"]),
        .executableTarget(name: "ToolRelayCLI", dependencies: ["ToolRelay"]),
        .target(name: "Session", dependencies: ["Core", "DesignDocument", "AgentKit", "EngineBridge", "MeshImport"]),
        .target(name: "AppUI", dependencies: ["Core", "Viewport"]),
        .target(
            name: "TestSupport",
            dependencies: ["Core", "AgentKit", "EngineBridge"],
            resources: [.copy("Fixtures")]
        ),

        .testTarget(name: "ArchitectureTests"),
        .testTarget(name: "CoreTests", dependencies: ["Core", "TestSupport"], resources: [.copy("Resources")]),
        .testTarget(name: "DesignDocumentTests", dependencies: ["DesignDocument", "TestSupport"], exclude: ["Fixtures"]),
        .testTarget(name: "AgentKitTests", dependencies: ["AgentKit", "TestSupport"]),
        .testTarget(name: "EngineBridgeTests", dependencies: ["EngineBridge", "TestSupport"]),
        .testTarget(name: "ToolRelayTests", dependencies: ["ToolRelay", "TestSupport"]),
        .testTarget(name: "ViewportTests", dependencies: ["Viewport", "TestSupport"], resources: [.copy("Resources")]),
        .testTarget(name: "MeshImportTests", dependencies: ["MeshImport", "TestSupport"]),
        .testTarget(name: "BambuCloudTests", dependencies: ["BambuCloud", "TestSupport"]),
        .testTarget(name: "SessionTests", dependencies: ["Session", "TestSupport"]),
        .testTarget(name: "AppUITests", dependencies: ["AppUI", "Session", "TestSupport"], exclude: ["ReferenceImages"]),
        .testTarget(name: "TestSupportTests", dependencies: ["TestSupport"]),
    ]
)
