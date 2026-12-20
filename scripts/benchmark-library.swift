// Run only against synthetic records. No accounts, real keys or system clipboard.
import Foundation
import LentaCore

struct FixtureCipher: EnvelopeCipher {
    func seal(_ bytes: Data) throws -> Data { bytes }
    func open(_ bytes: Data) throws -> Data { bytes }
}
@MainActor final class Unchanged: SyncProvider {
    let displayName = "Fixture"
    let objects: [RemoteObject]
    init(_ ops: [HistoryOperation]) {
        objects = ops.map { RemoteObject(id: $0.id.uuidString, name: OperationCodec.filename($0.id)) }
    }
    func list() async throws -> [RemoteObject] { objects }
    func download(_ object: RemoteObject) async throws -> Data { throw HistoryError.invalidOperation }
    func upload(name: String, ciphertext: Data) async throws { throw HistoryError.invalidOperation }
}
@main struct LibraryMeasurements {
    static func clock() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    @MainActor static func main() async throws {
        let n = 10000, files = 1000, cipher = FixtureCipher()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = root.appendingPathComponent("journal")
        let disk = try EncryptedFileJournal(directory: dir, cipher: cipher)
        let session = try HistorySession(device: "local", journal: MemoryJournal(), cipher: cipher)
        var ops = [HistoryOperation](), entries = [UUID: LocalTextIndex.Entry]()
        func content(_ i: Int) -> ClipContent {
            ClipContent(kind: .text, text: "Card \(i) " + String(repeating: "local sample text ", count: 12),
                        source: "Fixture", deviceName: "Local", copiedAt: Date(timeIntervalSince1970: Double(i)),
                        fingerprint: String(i))
        }
        for i in 0..<n {
            let id = UUID()
            let op = try session.change(.insert(content(i)), clipID: id)
            ops.append(op)
            if i % 10 == 0 {
                entries[id] = .init(fingerprint: String(i), text: "recognized \(i)", formatVersion: 2)
            }
            if i < files {
                try OperationCodec.encode(op, cipher: cipher).write(to: dir.appendingPathComponent(OperationCodec.filename(op.id)))
            }
        }
        let provider = Unchanged(ops)
        let url = root.appendingPathComponent("test.archive")
        let header = ArchiveHeader(salt: Data(repeating: 1, count: 16))
        let manifest = ArchiveManifest(operationCount: files, catalog: Data(), settings: Data(), devices: Data())
        try StreamingArchive.write(to: url, header: header, manifest: manifest,
                                   operations: Array(ops.prefix(files)), cipher: cipher)
        let writer = try HistorySession(device: "local", journal: disk, cipher: cipher)
        let search = TextSearch(query: "recognized", recognized: entries)
        let order = ops.map(\.clipID)
        var samples = [String: [Double]]()
        for i in 0...21 {
            func save(_ name: String, _ start: UInt64) {
                let ms = Double(clock() - start) / 1e6
                if i > 0 { samples[name, default: []].append(ms) }
            }
            if CommandLine.arguments.dropFirst().first == "--load-only" {
                let t0 = clock()
                let operations = try disk.load()
                save("load", t0)
                let memory = MemoryJournal()
                for operation in operations { try memory.append(operation) }
                let t1 = clock()
                let replay = try HistorySession(device: "local", journal: memory, cipher: cipher)
                save("replay", t1)
                precondition(replay.replica.clips.count == files)
                continue
            }
            var start = clock()
            let view = LibrarySnapshot(replica: session.replica)
            save("snapshot", start)
            precondition(view.visible.count == n)
            start = clock()
            let sorted = LibrarySnapshot.manualOrder(view.visible, saved: order)
            save("manual_order", start)
            precondition(sorted.map(\.id) == order)
            start = clock()
            let matches = try await Task.detached(priority: .userInitiated) {
                try view.visible.filter { try Task.checkCancellation(); return search.matches($0) }.count
            }.value
            save("search_ocr_cache", start)
            precondition(matches == n / 10)
            start = clock()
            let report = try await session.synchronize(with: provider)
            save("sync_unchanged", start)
            precondition(report.downloaded == 0 && report.uploaded == 0 && report.pending == 0)
            start = clock()
            var restored = Replica(device: "fixture")
            try StreamingArchive.read(from: url, expectedHeader: header, cipher: cipher) { restored.apply($0) }
            save("archive_read", start)
            precondition(restored.clips.count == files)
            start = clock()
            let loaded = try HistorySession(device: "local", journal: disk, cipher: cipher)
            save("reopen", start)
            precondition(loaded.replica.clips.count == files + i)
            let item = content(n + i), id = UUID()
            start = clock()
            try await writer.changeAsync(.insert(item), clipID: id)
            save("journal_append", start)
            precondition(writer.replica.clips[id] != nil)
        }
        print(String(decoding: try JSONSerialization.data(withJSONObject: samples, options: [.sortedKeys]), as: UTF8.self))
    }
}
