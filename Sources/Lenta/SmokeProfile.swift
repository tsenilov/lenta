import Foundation
import Darwin

/// Launch Services uses a fresh home per launch. Sparkle reopens a seeded
/// history beside Lenta.app, so its report lives one level above that home.
@MainActor enum SmokeProfile {
    static func claim(arguments: [String], bundle: URL = Bundle.main.bundleURL,
                      profile: String? = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
                      support: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first) -> URL? {
        let flag = "--smoke-test-output"
        guard let index = arguments.firstIndex(of: flag), arguments.lastIndex(of: flag) == index,
              arguments.indices.contains(index + 1), arguments[index + 1].hasPrefix("/"),
              !arguments.contains(where: { $0.hasPrefix("--verify-") || $0.hasPrefix("--exercise-") || $0 == "--permission-probe" }),
              let profile, profile.hasPrefix("/") else { return nil }

        let home = URL(fileURLWithPath: profile, isDirectory: true).standardizedFileURL
        let root = home.deletingLastPathComponent()
        // Normalize only the existing parent. Foundation treats /private/var
        // differently for missing files, and lstat must see a final symlink.
        let requested = URL(fileURLWithPath: arguments[index + 1])
        let directory = requested.deletingLastPathComponent().standardizedFileURL
        let output = directory.appendingPathComponent(requested.lastPathComponent)
        func privateDirectory(_ url: URL) -> Bool {
            var info = stat()
            return lstat(url.path, &info) == 0 && info.st_uid == geteuid() &&
                (info.st_mode & S_IFMT) == S_IFDIR && (info.st_mode & 0o777) == 0o700
        }
        func absent(_ url: URL) -> Bool {
            var info = stat()
            return lstat(url.path, &info) == -1 && errno == ENOENT
        }
        let storage = directory.appendingPathComponent("smoke-storage")
        guard home.lastPathComponent == "home" || home.lastPathComponent.hasPrefix("home-"),
              privateDirectory(root), privateDirectory(home),
              bundle.resolvingSymlinksInPath().path == root.resolvingSymlinksInPath().appendingPathComponent("Lenta.app").path,
              directory.path == home.path || directory.path == root.path,
              output.pathExtension == "json", !output.lastPathComponent.hasPrefix("."),
              UpdateExercise.hasPrivateProfile(bundle: bundle, output: output, profile: profile, support: support),
              absent(output), absent(output.deletingPathExtension().appendingPathExtension("png")),
              absent(directory.appendingPathComponent("settings-lifecycle.png")),
              absent(storage) || (directory.path == root.path && privateDirectory(storage)),
              mkdir(home.appendingPathComponent(".lenta-smoke-used").path, 0o700) == 0 else { return nil }
        return output
    }
}
