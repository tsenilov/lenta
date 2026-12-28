// swift-tools-version: 5.9
import PackageDescription
import Foundation

var dependencies: [Package.Dependency] = []
var products: [Product] = [.library(name: "LentaCore", targets: ["LentaCore"])]
var targets: [Target] = [
    .target(name: "LentaCore", resources: [.process("Resources")]),
    .testTarget(name: "LentaCoreTests", dependencies: ["LentaCore"])
]
#if os(macOS)
dependencies.append(.package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.1"))
let dictation = ProcessInfo.processInfo.environment["LENTA_DICTATION"] == "1"
let library = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent(".build/dictation/libtinyasr.a")
targets.append(.systemLibrary(name: "CTinyASR"))
products.append(.executable(name: "Lenta", targets: ["Lenta"]))
targets.append(.executableTarget(name: "Lenta", dependencies: ["LentaCore", "CTinyASR", .product(name: "Sparkle", package: "Sparkle")], resources: [.process("Resources")],
    swiftSettings: dictation ? [.define("LENTA_DICTATION")] : [],
    linkerSettings: (dictation ? [.unsafeFlags([library.path])] : []) + [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]))
targets.append(.testTarget(name: "LentaMacTests", dependencies: ["Lenta", "LentaCore"],
    swiftSettings: dictation ? [.define("LENTA_DICTATION")] : []))
#endif

let package = Package(
    name: "Lenta",
    platforms: [.macOS(.v14)],
    products: products,
    dependencies: dependencies,
    targets: targets
)
