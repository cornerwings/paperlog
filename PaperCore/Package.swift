// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "PaperCore",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [.library(name: "PaperCore", targets: ["PaperCore"])],
    targets: [
        .target(name: "PaperCore", resources: [.process("Resources")]),
        // Prints what the analyzer sees in a PDF. `swift run paperprobe paper.pdf`
        .executableTarget(name: "paperprobe", dependencies: ["PaperCore"]),
        .testTarget(name: "PaperCoreTests", dependencies: ["PaperCore"]),
    ]
)
