// Synthetic in-memory metadata/search benchmark. Not macOS UI/startup profiling.
// Build: swiftc -package-name Lenta -O Sources/LentaCore/*.swift scripts/benchmark-core.swift -o /tmp/lenta-core-bench
import Foundation

@main struct CoreBenchmark {
    static func milliseconds(_ start: UInt64) -> Double { Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000 }
    static func main() throws {
        let count = Int(CommandLine.arguments.dropFirst().first ?? "10000") ?? 10000
        guard (1...100000).contains(count) else { throw HistoryError.invalidOperation }
        let russian = CommandLine.arguments.dropFirst(2).first == "ru"
        let record = russian ? "Запись" : "Record"
        let needle = russian ? "поиск" : "needle"
        let sample = russian ? "пример текста " : "local sample text "
        var replica = Replica(device:"demo-device")
        var start = DispatchTime.now().uptimeNanoseconds
        for index in 0..<count {
            let id = UUID(), text = "\(record) \(index) — " + String(repeating:sample,count:12) + " \(needle)\(index % 100)"
            replica.make(.insert(ClipContent(kind:.text,text:text,source:"Demo",deviceName:"Demo Mac",fingerprint:String(index))),clipID:id)
            if index % 10 == 0 { replica.make(.favorite(true),clipID:id) }
            if index % 4 == 0 { replica.make(.collection("Demo collection"),clipID:id) }
        }
        let seedMS = milliseconds(start)
        start = DispatchTime.now().uptimeNanoseconds
        let snapshot = LibrarySnapshot(replica:replica), snapshotMS = milliseconds(start)
        var samples: [Double] = [], checksum = 0
        let queries = (0..<24).map { index in
            index % 2 == 0 ? "\(needle)\(index % 100)" : "\(record) \(count / 2 + index) —"
        }
        var expected = [[UUID]]()
        for query in queries {
            start = DispatchTime.now().uptimeNanoseconds
            let found = snapshot.visible.filter { $0.content?.value.containsText(query) == true }
            samples.append(milliseconds(start)); checksum += found.count
            expected.append(found.map(\.id))
        }

        // Include the same title/source checks on both sides, as in AppModel.
        // Keep historical content-only measurements above for comparison.
        var index = HistorySearchIndex()
        var baseline = [Double](), fresh = [Double](), repeated = [Double]()
        for pass in 0..<3 {
            for (offset, query) in queries.enumerated() {
                func matches(_ clip: Clip) -> Bool {
                    guard let content = clip.content?.value else { return false }
                    return clip.title?.value.localizedStandardContains(query) == true ||
                        content.source.localizedStandardContains(query) || content.containsText(query)
                }
                start = DispatchTime.now().uptimeNanoseconds
                let found: [Clip]
                if pass == 0 {
                    found = snapshot.visible.filter(matches)
                    baseline.append(milliseconds(start))
                } else {
                    found = try index.search(.ordered(snapshot.visible), query: query, rule: "",
                                             recognized: { _ in nil }, matches: matches)
                    let time = milliseconds(start)
                    if pass == 1 { fresh.append(time) } else { repeated.append(time) }
                }
                guard found.map(\.id) == expected[offset] else { throw HistoryError.invalidOperation }
            }
        }
        func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
        let sorted = samples.sorted()
        let output: [String:Any] = ["records":count,"corpus":russian ? "ru" : "en","mode":"release-in-memory-synthetic-text","seed_ms":seedMS,
            "snapshot_ms":snapshotMS,"search_samples":samples.count,"first_search_ms":samples[0],
            "search_p50_ms":sorted[sorted.count/2],"search_p95_ms":sorted[Int(Double(sorted.count-1)*0.95)],
            "locale":Locale.current.identifier, "full_scan_p50_ms":median(baseline),
            "indexed_cold_ms":fresh[0], "indexed_new_p50_ms":median(Array(fresh.dropFirst())),
            "indexed_repeat_p50_ms":median(repeated),
            "checksum":checksum,"text_bytes":snapshot.bytesByDevice["demo-device"] ?? 0]
        print(String(decoding:try JSONSerialization.data(withJSONObject:output,options:[.sortedKeys]),as:UTF8.self))
    }
}
