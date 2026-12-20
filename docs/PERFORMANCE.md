# Measuring history performance

The [core benchmark](../scripts/benchmark-core.swift) creates synthetic text
cards in memory, adds favorites and collections, builds a library snapshot and
runs 24 searches. It uses no clipboard data, accounts or saved history.

## Run on a Mac

From the repository root with Xcode selected, compile once in optimized mode
and run the same binary at both sizes.

```sh
work="$(mktemp -d)"
xcrun swiftc -package-name Lenta -O -module-cache-path "$work/cache" Sources/LentaCore/*.swift scripts/benchmark-core.swift -o "$work/core"
"$work/core" 10000
"$work/core" 50000
"$work/core" 50000 ru
```

The executable and module cache stay in the temporary directory. Each run
prints a JSON object.

| Field | What it measures |
| --- | --- |
| `records`, `text_bytes` | Input size in cards and text bytes |
| `seed_ms` | Time to populate the replica |
| `snapshot_ms` | Time to construct the initial library snapshot |
| `first_search_ms` | Time for the first query |
| `search_p50_ms`, `search_p95_ms` | Median and 95th percentile of search times |
| `corpus`, `locale` | Synthetic text language and system locale |
| `full_scan_p50_ms` | Full title, source and content scan (24 queries) |
| `indexed_cold_ms` | First indexed query including construction of the in-memory filter |
| `indexed_new_p50_ms` | Median of the next 23 distinct queries |
| `indexed_repeat_p50_ms` | Median of 24 repeated queries on the same snapshot |
| `checksum` | Sum of result counts across queries |

Each optimized search must return exactly the same ordered card IDs as the
reference scan. Both corpora use repetitive, short strings. Real histories
may have large, mixed-language or rich items requiring full comparisons.
Short queries and unsupported locales can also bypass the trigram filter.
The app discards the cache when history or recognized text changes.

## Compare revisions

Run each revision several times on the same machine with the same compiler,
optimization level and workload. Check the record count, byte count and checksum
before comparing timings. Investigate changes in result counts separately.
Report the versions, input size and range of results.

This benchmark excludes disk I/O, decryption, image decoding and AppKit.
Measure launch time, memory use and interaction latency separately in the app.
For scrolling, see the [wheel input and frame timing notes](MOUSE.md).
