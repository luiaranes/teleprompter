// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Teleprompter",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "Teleprompter", targets: ["Teleprompter"]),
        .library(name: "PrompterCore", targets: ["PrompterCore"]),
    ],
    targets: [
        .target(name: "PrompterCore"),
        .executableTarget(
            name: "Teleprompter",
            dependencies: ["PrompterCore"]
        ),
        .testTarget(
            name: "PrompterCoreTests",
            dependencies: ["PrompterCore"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "TeleprompterTests",
            dependencies: ["Teleprompter"]
        ),
    ]
)
