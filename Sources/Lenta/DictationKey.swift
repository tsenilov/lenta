import Foundation
import IOKit.hidsystem

// Match only Apple keyboard services that also carry consumer controls. The
// audio service, standalone consumer controls and third-party devices stay intact.
enum DictationKeyRules {
    typealias Rule = [String: UInt64]
    static let source = "HIDKeyboardModifierMappingSrc"
    static let target = "HIDKeyboardModifierMappingDst"
    static let voice: UInt64 = 0xC000000CF
    static let f5: UInt64 = 0x70000003E
    static let route = [source: voice, target: f5]

    static func adding(to rules: [Rule]) -> [Rule]? {
        guard rules.allSatisfy({ $0.count == 2 && $0[source] != nil && $0[target] != nil &&
            !$0.values.contains(voice) && !$0.values.contains(f5) }) else { return nil }
        return rules + [route]
    }

    static func removing(from rules: [Rule]) -> [Rule]? {
        guard rules.filter({ $0 == route }).count == 1 else { return nil }
        return rules.filter { $0 != route }
    }
}

private struct KeyboardService {
    typealias Rules = [DictationKeyRules.Rule]
    let service: IOHIDServiceClient
    private let property = "UserKeyMapping" as CFString
    var id: UInt64? { IOHIDServiceClientGetRegistryID(service) as? UInt64 }

    static func restore(_ ids: [UInt64]) {
        let client = IOHIDEventSystemClientCreateSimpleClient(nil)
        withExtendedLifetime(client) {
            for service in IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient] ?? [] {
                let keyboard = KeyboardService(service: service)
                if let id = keyboard.id, ids.contains(id) { keyboard.restore() }
            }
        }
    }

    var current: Rules? {
        guard let value = IOHIDServiceClientCopyProperty(service, property) else { return [] }
        return value as? Rules
    }

    func apply(_ rules: Rules) -> Bool {
        IOHIDServiceClientSetProperty(service, property, rules as CFArray) && current == rules
    }

    func install() -> Bool {
        // A previous instance can still be releasing the key during relaunch.
        // Wait only in this helper, without claiming or removing its mapping.
        for _ in 0..<8 {
            guard current?.contains(DictationKeyRules.route) == true else { break }
            Thread.sleep(forTimeInterval: 0.075)
        }
        guard let before = current, let after = DictationKeyRules.adding(to: before),
              current == before else { return false }
        if apply(after) { return true }
        if current == after { restore() }
        return false
    }

    func restore() {
        guard let rules = current, let updated = DictationKeyRules.removing(from: rules),
              current == rules else { return }
        if !apply(updated), current == rules { _ = apply(updated) }
    }
}

// The pipe is also closed by the kernel on parent failure. The helper owns
// only the services it changed and blocks in read() without an idle timer.
enum DictationKeyHelper {
    static func run() {
        let input = FileHandle.standardInput
        guard input.readData(ofLength: 1) == Data([1]) else { return }
        signal(SIGPIPE, SIG_IGN)
        let client = IOHIDEventSystemClientCreateSimpleClient(nil)
        withExtendedLifetime(client) {
            let services = IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient] ?? []
            let owned = services.compactMap { service -> KeyboardService? in
                guard IOHIDServiceClientConformsTo(service, 1, 6) != 0,
                      IOHIDServiceClientConformsTo(service, 12, 1) != 0,
                      IOHIDServiceClientCopyProperty(service, "VendorID" as CFString) as? Int == 0x05ac else { return nil }
                let keyboard = KeyboardService(service: service)
                return keyboard.id != nil && keyboard.install() ? keyboard : nil
            }
            defer { owned.forEach { $0.restore() } }
            guard !owned.isEmpty else { return }
            do {
                let receipt = try JSONEncoder().encode(owned.compactMap(\.id))
                guard receipt.count <= PIPE_BUF else { return }
                try FileHandle.standardOutput.write(contentsOf: receipt)
                try FileHandle.standardOutput.close()
            } catch { return }
            _ = input.readData(ofLength: 1)
        }
    }
}

@MainActor final class DictationKeyLease {
    private var child: Process?
    private var connection: FileHandle?
    private var restart: ((Bool) -> Void)?

    func start(completion: @escaping (Bool) -> Void) {
        if child != nil {
            if connection == nil { restart = completion }
            return
        }
        guard let executable = Bundle.main.executableURL else { completion(false); return }
        let process = Process(), control = Pipe(), reply = Pipe()
        process.executableURL = executable
        process.arguments = ["--dictation-key"]
        process.standardInput = control
        process.standardOutput = reply
        process.standardError = FileHandle.nullDevice
        let exit = AsyncStream<Void>.makeStream()
        process.terminationHandler = { _ in exit.continuation.finish() }
        let writer = control.fileHandleForWriting
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        do {
            try process.run()
            try writer.write(contentsOf: Data([1]))
        } catch {
            try? writer.close()
            completion(false)
            return
        }
        child = process
        connection = writer
        let reader = reply.fileHandleForReading
        Task { [weak self] in
            let ids: [UInt64] = await Task.detached {
                guard let data = try? reader.read(upToCount: Int(PIPE_BUF)) else { return [] }
                return (try? JSONDecoder().decode([UInt64].self, from: data)) ?? []
            }.value
            if !ids.isEmpty, self?.connection != nil { completion(true) }
            for await _ in exit.stream {}
            // Recover only mappings confirmed by this helper if it crashed.
            if process.terminationReason != .exit || process.terminationStatus != 0 {
                KeyboardService.restore(ids)
            }
            guard let self, self.child === process else { return }
            let unexpected = self.connection != nil
            let queued = self.restart
            self.child = nil
            self.stop()
            if unexpected { completion(false) }
            if let queued { self.start(completion: queued) }
        }
    }

    func stop() {
        try? connection?.close()
        connection = nil
        restart = nil
    }
}
