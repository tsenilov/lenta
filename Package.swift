// swift-tools-version: 5.9
import PackageDescription

var dependencies: [Package.Dependency] = []
var products: [Product] = [.library(name: "LentaCore", targets: ["LentaCore"])]
var targets: [Target] = [
    .target(name: "LentaCore", resources: [.process("Resources")]),
    .testTarget(name: "LentaCoreTests", dependencies: ["LentaCore"])
]
#if os(macOS)
dependencies.append(.package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1"))
products.append(.executable(name: "Lenta", targets: ["Lenta"]))
targets.append(.executableTarget(name: "Lenta", dependencies: ["LentaCore", .product(name: "Sparkle", package: "Sparkle")], resources: [.process("Resources")],
    linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]))
targets.append(.testTarget(name: "LentaMacTests", dependencies: ["Lenta", "LentaCore"]))
#endif

let package = Package(
    name: "Lenta",
    platforms: [.macOS(.v14)],
    products: products,
    dependencies: dependencies,
    targets: targets
)
