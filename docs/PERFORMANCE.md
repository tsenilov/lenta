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
| `checksum` | Sum of result counts across queries |

## Compare revisions

Run each revision several times on the same machine with the same compiler,
optimization level and workload. Check the record count, byte count and checksum
before comparing timings. Investigate changes in result counts separately.
Report the versions, input size and range of results.

This benchmark excludes disk I/O, decryption, image decoding and AppKit.
Measure launch time, memory use and interaction latency separately in the app.
For scrolling, see the [wheel input and frame timing notes](MOUSE.md).
