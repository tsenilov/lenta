// Synthetic in-memory metadata/search benchmark. Not macOS UI/startup profiling.
// Build: swiftc -O Sources/LentaCore/*.swift scripts/benchmark-core.swift -o /tmp/lenta-core-bench
import Foundation

@main struct CoreBenchmark {
    static func milliseconds(_ start: UInt64) -> Double { Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000 }
    static func main() throws {
        let count = Int(CommandLine.arguments.dropFirst().first ?? "10000") ?? 10000
        guard (1...100000).contains(count) else { throw HistoryError.invalidOperation }
        var replica = Replica(device:"demo-device")
        var start = DispatchTime.now().uptimeNanoseconds
        for index in 0..<count {
            let id = UUID(), text = "Record \(index) — " + String(repeating:"local sample text ",count:12) + " needle\(index % 100)"
            replica.make(.insert(ClipContent(kind:.text,text:text,source:"Demo",deviceName:"Demo Mac",fingerprint:String(index))),clipID:id)
            if index % 10 == 0 { replica.make(.favorite(true),clipID:id) }
            if index % 4 == 0 { replica.make(.collection("Demo collection"),clipID:id) }
        }
        let seedMS = milliseconds(start)
        start = DispatchTime.now().uptimeNanoseconds
        let snapshot = LibrarySnapshot(replica:replica), snapshotMS = milliseconds(start)
        var samples: [Double] = [], checksum = 0
        for index in 0..<24 {
            let query = index % 2 == 0 ? "needle\(index % 100)" : "Record \(count / 2 + index) —"
            start = DispatchTime.now().uptimeNanoseconds
            let found = snapshot.visible.filter { $0.content?.value.containsText(query) == true }
            samples.append(milliseconds(start)); checksum += found.count
        }
        let sorted = samples.sorted()
        let output: [String:Any] = ["records":count,"mode":"release-in-memory-synthetic-text","seed_ms":seedMS,
            "snapshot_ms":snapshotMS,"search_samples":samples.count,"first_search_ms":samples[0],
            "search_p50_ms":sorted[sorted.count/2],"search_p95_ms":sorted[Int(Double(sorted.count-1)*0.95)],
            "checksum":checksum,"text_bytes":snapshot.bytesByDevice["demo-device"] ?? 0]
        print(String(decoding:try JSONSerialization.data(withJSONObject:output,options:[.sortedKeys]),as:UTF8.self))
    }
}
