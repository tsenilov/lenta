import XCTest
@testable import Lenta

final class SmokeProfileTests: XCTestCase {
    @MainActor func testLaunchAndSparkleProfilesAreSingleUse() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        defer { try? fm.removeItem(at: root) }
        let app = root.appendingPathComponent("Lenta.app")
        let privateMode: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: privateMode)
        try fm.createDirectory(at: app, withIntermediateDirectories: false, attributes: privateMode)
        for name in ["home-launch", "home"] {
            let home = root.appendingPathComponent(name)
            try fm.createDirectory(at: home, withIntermediateDirectories: false, attributes: privateMode)
            let directory = name == "home" ? root : home
            let output = directory.appendingPathComponent(name == "home" ? "reopened.json" : "normal-launch.json")
            let support = home.appendingPathComponent("Library/Application Support")
            let path = output.path.hasPrefix("/var/") ? "/private" + output.path : output.path
            let args = ["Lenta", "--smoke-test-output", path]
            func claim(_ arguments: [String]) -> URL? {
                SmokeProfile.claim(arguments: arguments, bundle: app, profile: home.path, support: support)
            }
            XCTAssertNil(SmokeProfile.claim(arguments: args, bundle: app, profile: nil, support: support))
            XCTAssertNil(SmokeProfile.claim(arguments: args, bundle: app, profile: home.path, support: root))
            XCTAssertNil(SmokeProfile.claim(arguments: args, bundle: URL(fileURLWithPath: "/Applications/Lenta.app"),
                                            profile: home.path, support: support))
            XCTAssertNil(claim(Array(args.dropLast())))
            XCTAssertNil(claim(args + args))
            XCTAssertNil(claim(args + ["--verify-installation"]))
            XCTAssertNil(claim(["Lenta", "--smoke-test-output", root.deletingLastPathComponent().appendingPathComponent("a.json").path]))
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home.path)
            XCTAssertNil(claim(args))
            try fm.setAttributes(privateMode, ofItemAtPath: home.path)
            for path in [output, output.deletingPathExtension().appendingPathExtension("png"),
                         directory.appendingPathComponent("settings-lifecycle.png"), directory.appendingPathComponent("smoke-storage")] {
                try fm.createSymbolicLink(at: path, withDestinationURL: root.appendingPathComponent("missing"))
                XCTAssertNil(claim(args))
                try fm.removeItem(at: path)
            }
            let storage = directory.appendingPathComponent("smoke-storage")
            try fm.createDirectory(at: storage, withIntermediateDirectories: false, attributes: privateMode)
            if name != "home" {
                XCTAssertNil(claim(args))
                try fm.removeItem(at: storage)
            }
            XCTAssertEqual(claim(args)?.path, output.path)
            XCTAssertNil(claim(args))
        }
    }
}
