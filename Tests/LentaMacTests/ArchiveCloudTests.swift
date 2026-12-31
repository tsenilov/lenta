import AppKit
import Combine
import XCTest
import LentaCore
@testable import Lenta

@MainActor private final class ArchiveMemoryCloud: ArchiveCloudTransport {
    var objects: [String:Data] = [:]
    var namesByID: [String: String] = [:]
    var beforeListing: ((String) -> Void)?
    var corruptParts = false
    var reads: [String] = []
    var afterRead: (() -> Void)?
    var transformListing: ([RemoteObject]) -> [RemoteObject] = { $0 }
    var readFailure: (id: String, error: Error)?
    var writes: [String] = []
    var afterWrite: (() throws -> Void)?
    var removals: [String] = []
    var failRootRemoval = false
    func archiveObjects(prefix: String) async throws -> [RemoteObject] {
        beforeListing?(prefix)
        let listing = objects.keys.map { RemoteObject(id: $0, name: namesByID[$0] ?? $0) }
            .filter { $0.name.hasPrefix(prefix) }
        return transformListing(listing)
    }
    func archiveRead(_ object: RemoteObject) async throws -> Data {
        reads.append(object.name)
        if let failure = readFailure, failure.id == object.id { throw failure.error }
        guard let data = objects[object.id] else { throw HistoryError.corruptRecord }
        afterRead?()
        return corruptParts && object.name.hasSuffix(".bin") ? data+Data([0]) : data
    }
    func dateManifest(_ copy: CloudArchiveCopy, at seconds: TimeInterval) throws {
        let index = CloudArchiveIndex(device: copy.index.device, createdAt: Date(timeIntervalSince1970: seconds),
                                      parts: copy.index.parts)
        objects[copy.id] = try JSONEncoder().encode(index)
    }
    func archiveWrite(name: String, bytes: Data) async throws {
        objects[name] = bytes
        writes.append(name)
        try afterWrite?()
    }
    func archiveRemove(_ object: RemoteObject) async throws {
        removals.append(object.name)
        if failRootRemoval && object.name.hasSuffix(".json") { throw LentaError.message("Injected root delete failure") }
        objects.removeValue(forKey: object.id)
    }
}
final class ArchiveCloudTests: XCTestCase {
    private enum UploadStop: Error { case firstWrite }

    @MainActor func testUploadPreflightsSparseFileAtFormatLimit() async throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: source) }
        try Data().write(to: source)
        let file = try FileHandle(forWritingTo: source)
        defer { try? file.close() }
        let capacity = UInt64(16 * 1024 * 1024) * 4096
        let cloud = ArchiveMemoryCloud()
        _ = try await seedRetentionCopies(in: cloud)
        let existing = cloud.objects
        // Stop on the first write even if the oversized upload regresses.
        cloud.afterWrite = { throw UploadStop.firstWrite }

        try file.truncate(atOffset: capacity + 1)
        do {
            try await ArchiveCloud.upload(file: source, deviceID: "home", deviceName: "Home", to: cloud)
            XCTFail("An archive one byte over capacity must be rejected")
        } catch {
            XCTAssertEqual(error as? HistoryError, .oversizedRecord)
        }
        XCTAssertTrue(cloud.writes.isEmpty)
        XCTAssertTrue(cloud.removals.isEmpty)
        XCTAssertEqual(cloud.objects, existing)

        try file.truncate(atOffset: capacity)
        do {
            try await ArchiveCloud.upload(file: source, deviceID: "home", deviceName: "Home", to: cloud)
            XCTFail("The test transport must stop the upload after the first write")
        } catch UploadStop.firstWrite {}
        XCTAssertEqual(cloud.writes.count, 1)
        let first = try XCTUnwrap(cloud.writes.first)
        XCTAssertTrue(first.hasSuffix("-00000.bin"))
        XCTAssertEqual(cloud.objects[first]?.count, ArchiveCloud.partSize)
        XCTAssertTrue(cloud.removals.isEmpty)
    }

    @MainActor func testSmallArchiveUploadsVerifiesAndRestores() async throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let restored = source.appendingPathExtension("restored")
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: restored)
        }
        let original = Data("small archive".utf8)
        try original.write(to: source)
        let cloud = ArchiveMemoryCloud()

        try await ArchiveCloud.upload(file: source, deviceID: "home", deviceName: "Home", to: cloud)
        let copies = try await ArchiveCloud.copies(on: cloud)
        XCTAssertEqual(copies.count, 1)
        let copy = try XCTUnwrap(copies.first)
        XCTAssertEqual(copy.index.parts.count, 1)
        let part = try XCTUnwrap(copy.index.parts.first)
        XCTAssertEqual(cloud.writes, [part.name, copy.object.name])
        XCTAssertEqual(Array(cloud.reads.prefix(2)), [part.name, copy.object.name])
        try await ArchiveCloud.download(copy, to: restored, from: cloud)
        XCTAssertEqual(try Data(contentsOf: restored), original)
    }

    @MainActor func testAccessLossOrCancellationAfterPartVerificationPreservesPublishedArchives() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("new archive".utf8).write(to: file)
        for cancel in [false, true] {
            let cloud = ArchiveMemoryCloud()
            _ = try await seedRetentionCopies(in: cloud)
            let previous = cloud.objects
            var checked = false
            let upload = Task { @MainActor in
                try await ArchiveCloud.upload(file: file, deviceID: "home", deviceName: "Home", to: cloud,
                                              verifyAccess: {
                    XCTAssertEqual(cloud.writes.count, 1)
                    XCTAssertEqual(cloud.reads, cloud.writes)
                    checked = true
                    if cancel { withUnsafeCurrentTask { $0?.cancel() } }
                    else { throw SimpleDriveDevices.Failure.disconnected }
                })
            }
            do {
                try await upload.value
                XCTFail("No manifest may be written after access is lost")
            } catch is CancellationError {
                XCTAssertTrue(cancel)
            } catch SimpleDriveDevices.Failure.disconnected {
                XCTAssertFalse(cancel)
            }
            XCTAssertTrue(checked)
            XCTAssertEqual(cloud.writes.count, 1)
            XCTAssertTrue(cloud.writes.allSatisfy { $0.hasSuffix(".bin") })
            XCTAssertEqual(cloud.objects.filter { !cloud.writes.contains($0.key) }, previous)
            XCTAssertTrue(cloud.removals.isEmpty)
        }
    }

    @MainActor func testDrivePolicyChangeDuringUploadPreventsPublicationAndPrematureSuccess() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        let fixture = SimpleAccountSyncTests.DriveFixture(), group = UUID()
        let previousReply = SimpleAccountHTTP.reply
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SimpleAccountHTTP.self]
        let session = URLSession(configuration: config)
        let defaults = UserDefaults.standard
        let saved = ["deviceName", "archive.backup.last", "panelPercent"].map { ($0, defaults.object(forKey: $0)) }
        defaults.set("Synthetic Mac", forKey: "deviceName")
        defer {
            session.invalidateAndCancel()
            SimpleAccountHTTP.reply = previousReply
            for (key, value) in saved { defaults.set(value, forKey: key) }
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: root)
        }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "fixture",
                             updateChannelEnabled: false, testClipboardAccess: { false })
        defer { model.beginTermination() }
        try model.auth.completeAccountAuthorization(GoogleTokens(accessToken: "fixture", refreshToken: "fixture",
            expiresAt: Date().addingTimeInterval(3600)), accountID: "archive-policy-fixture")
        model.provider = GoogleDriveProvider(auth: model.auth, session: session, tokenOverride: { "fixture" })
        let prefix = "lenta-simple-data-" + ArchiveCloud.devicePrefix(model.deviceID)
        try fixture.writePolicy(revision: 1, group: group, protected: false)
        var switched = false
        SimpleAccountHTTP.reply = { request in
            let response = try fixture.handle(request)
            if !switched, request.httpMethod == "POST",
               fixture.names.contains(where: { $0.hasPrefix(prefix) && $0.hasSuffix(".bin") }) {
                switched = true
                try fixture.writePolicy(revision: 2, group: group, protected: true)
            }
            return response
        }
        let previousBackup = model.lastArchiveBackup
        var statuses = [String]()
        let observation = model.$archiveStatus.sink { statuses.append($0) }
        defer { observation.cancel() }
        let password = "Synthetic recovery password"
        do {
            try await model.saveArchiveToDrive(password: password)
            XCTFail("Re-enabling protection must stop the ordinary manifest")
        } catch is CancellationError {}
        XCTAssertTrue(switched)
        XCTAssertFalse(fixture.names.contains { $0.hasPrefix(prefix) && $0.hasSuffix(".json") })
        XCTAssertEqual(model.lastArchiveBackup, previousBackup)
        XCTAssertFalse(model.archiveBusy)
        let localSuccess = L10n.tr("Полная резервная копия сохранена. Для восстановления потребуется её пароль.")
        XCTAssertFalse(statuses.contains(localSuccess))
        XCTAssertFalse(statuses.contains(L10n.tr("Полная копия проверена и сохранена на Google Drive.")))
        try await model.exportArchive(to: root.appendingPathComponent("local.lentabackup"), password: password)
        XCTAssertEqual(model.archiveStatus, localSuccess)
    }

    @MainActor func testCancellationAfterFirstPartLeavesNoPartialArchiveAndCanRetry() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let cloud = ArchiveMemoryCloud()
        let stem = ArchiveCloud.devicePrefix("fixture") + "1730000000000-" + UUID().uuidString
        let output = root.appendingPathComponent("restored")
        var parts: [CloudArchiveIndex.Part] = []
        for i in 0..<2 {
            let name = stem + String(format: "-%05d.bin", i)
            let bytes = Data([UInt8(i)])
            cloud.objects[name] = bytes
            parts.append(.init(name: name, size: 1, sha256: await ArchiveCloud.hash(bytes)))
        }
        let copy = CloudArchiveCopy(object: .init(id: "manifest", name: stem + ".json"),
                                    index: .init(device: "Fixture", createdAt: Date(), parts: parts))
        cloud.afterRead = { withUnsafeCurrentTask { $0?.cancel() } }
        let cancelled = Task { try await ArchiveCloud.download(copy, to: output, from: cloud) }
        do {
            try await cancelled.value
            XCTFail("Cancelled restore must not install a partial file")
        } catch is CancellationError {}
        XCTAssertEqual(cloud.reads, [parts[0].name])
        XCTAssertTrue(try files.contentsOfDirectory(atPath: root.path).isEmpty)
        cloud.afterRead = nil
        try await ArchiveCloud.download(copy, to: output, from: cloud)
        XCTAssertEqual(try Data(contentsOf: output), Data([0, 1]))
        XCTAssertEqual(try files.contentsOfDirectory(atPath: root.path), ["restored"])
    }

    @MainActor func testClockRollbackCannotDeleteTheBackupJustPublished() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cloud = ArchiveMemoryCloud(), source = root.appendingPathComponent("source")
        try Data("earlier contents".utf8).write(to: source)
        for _ in 0..<3 {
            try await ArchiveCloud.upload(file: source, deviceID: "home", deviceName: "Home", to: cloud)
        }
        let previous = try await ArchiveCloud.copies(on: cloud).sorted { $0.id < $1.id }
        XCTAssertEqual(previous.count, 3)
        let future = Date().timeIntervalSince1970 + 86400
        for (offset, copy) in previous.enumerated() {
            try cloud.dateManifest(copy, at: future + Double(offset))
        }
        let latest = Data("contents after clock correction".utf8)
        try latest.write(to: source)
        try await ArchiveCloud.upload(file: source, deviceID: "home", deviceName: "Home", to: cloud)
        let published = try XCTUnwrap(cloud.writes.last)
        let copies = try await ArchiveCloud.copies(on: cloud)
        XCTAssertEqual(Set(copies.map(\.id)), Set(previous.dropFirst().map(\.id) + [published]))
        let new = try XCTUnwrap(copies.first { $0.id == published })
        let recovered = root.appendingPathComponent("recovered")
        try await ArchiveCloud.download(new, to: recovered, from: cloud)
        XCTAssertEqual(try Data(contentsOf: recovered), latest)
    }

    @MainActor func testRetentionWaitsWhenThePublishedObjectChangesIdentity() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cloud = ArchiveMemoryCloud(), source = root.appendingPathComponent("source")
        try Data("example archive".utf8).write(to: source)
        for _ in 0..<3 {
            try await ArchiveCloud.upload(file: source, deviceID: "home", deviceName: "Home", to: cloud)
        }
        let earlier = cloud.objects
        let devicePrefix = ArchiveCloud.devicePrefix("home")
        var replaced = false
        cloud.beforeListing = { prefix in
            guard !replaced, prefix == devicePrefix,
                  let name = cloud.writes.last, name.hasSuffix(".json"),
                  let index = cloud.objects.removeValue(forKey: name) else { return }
            replaced = true
            cloud.objects["replacement-id"] = index
            cloud.namesByID["replacement-id"] = name
        }
        defer { cloud.beforeListing = nil }
        try await ArchiveCloud.upload(file: source, deviceID: "home", deviceName: "Home", to: cloud)
        XCTAssertTrue(replaced)
        XCTAssertTrue(cloud.removals.isEmpty)
        for (id, bytes) in earlier { XCTAssertEqual(cloud.objects[id], bytes) }
    }

    @MainActor func testChunkedArchiveRoundTripAndRetentionAreScopedToSourceDevice() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let cloud = ArchiveMemoryCloud(), source = root.appendingPathComponent("source"), recovered = root.appendingPathComponent("recovered")
        let original = Data(repeating:42,count:ArchiveCloud.partSize+512)
        try original.write(to:source)
        try await ArchiveCloud.upload(file:source,deviceID:"a",deviceName:"Work",to:cloud)
        let copies = try await ArchiveCloud.copies(on:cloud), first = try XCTUnwrap(copies.first)
        XCTAssertEqual(first.index.parts.count,2); XCTAssertEqual(first.index.bytes,original.count)
        XCTAssertTrue(cloud.writes.last?.hasSuffix(".json") == true,"Manifest must publish last")
        try await ArchiveCloud.download(first,to:recovered,from:cloud)
        XCTAssertEqual(try Data(contentsOf:recovered),original)
        try Data("other Mac".utf8).write(to:source)
        try await ArchiveCloud.upload(file:source,deviceID:"b",deviceName:"Home",to:cloud)
        let otherNames = Set(cloud.objects.keys.filter { $0.hasPrefix(ArchiveCloud.devicePrefix("b")) })
        cloud.objects["foreign.txt"] = Data([9])
        for _ in 0..<3 { try await ArchiveCloud.upload(file:source,deviceID:"a",deviceName:"Work",to:cloud) }
        let remaining = try await ArchiveCloud.copies(on:cloud)
        XCTAssertEqual(remaining.filter { $0.object.name.hasPrefix(ArchiveCloud.devicePrefix("a")) }.count,3)
        XCTAssertTrue(otherNames.isSubset(of:Set(cloud.objects.keys))); XCTAssertEqual(cloud.objects["foreign.txt"],Data([9]))
    }

    @MainActor func testRetentionIgnoresUnreadableManifestFromAnotherDevice() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let restored = file.appendingPathExtension("restored")
        defer {
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: restored)
        }
        let cloud = ArchiveMemoryCloud()
        let earlier = try await seedRetentionCopies(in: cloud)
        let otherStem = ArchiveCloud.devicePrefix("travel") + "1730000000010-" + UUID().uuidString
        let otherObjects = [otherStem + ".json": Data("unreadable".utf8), otherStem + "-00000.bin": Data([9])]
        for (name, bytes) in otherObjects { cloud.objects[name] = bytes }
        var listings: [String] = []
        cloud.beforeListing = { listings.append($0) }
        let expectedRemovals = [earlier[0].manifest, earlier[0].part]
        let expectedToKeep = cloud.objects.filter { !expectedRemovals.contains($0.key) }
        let latest = Data("new backup".utf8)
        try latest.write(to: file)

        try await ArchiveCloud.upload(file: file, deviceID: "home", deviceName: "Home", to: cloud)

        XCTAssertEqual(cloud.writes.count, 2)
        XCTAssertEqual(cloud.removals, expectedRemovals)
        XCTAssertTrue(listings.allSatisfy { $0.hasPrefix(ArchiveCloud.devicePrefix("home")) })
        XCTAssertTrue(cloud.reads.allSatisfy { !otherObjects.keys.contains($0) })
        XCTAssertEqual(cloud.objects.filter { !cloud.writes.contains($0.key) }, expectedToKeep)
        let manifest = try XCTUnwrap(cloud.writes.last)
        XCTAssertTrue(manifest.hasSuffix(".json"))
        let index = try JSONDecoder().decode(CloudArchiveIndex.self, from: XCTUnwrap(cloud.objects[manifest]))
        let published = CloudArchiveCopy(object: .init(id: manifest, name: manifest), index: index)
        try await ArchiveCloud.download(published, to: restored, from: cloud)
        XCTAssertEqual(try Data(contentsOf: restored), latest)

        // The restore picker still lists every Mac and reports the damaged index.
        var skipped = 0
        let visible = try await ArchiveCloud.copies(on: cloud) { _ in skipped += 1 }
        XCTAssertEqual(skipped, 1)
        XCTAssertEqual(Set(visible.map(\.id)), [earlier[1].manifest, earlier[2].manifest, manifest])
    }

    @MainActor func testRetentionPreservesAllExistingCopiesWhenSourceManifestIsUnreadable() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let cloud = ArchiveMemoryCloud()
        _ = try await seedRetentionCopies(in: cloud)
        let brokenStem = ArchiveCloud.devicePrefix("home") + "1730000000010-" + UUID().uuidString
        let brokenManifest = brokenStem + ".json"
        cloud.objects[brokenManifest] = Data("unreadable".utf8)
        cloud.objects[brokenStem + "-00000.bin"] = Data([9])
        let earlier = cloud.objects
        try Data("new backup".utf8).write(to: file)

        try await ArchiveCloud.upload(file: file, deviceID: "home", deviceName: "Home", to: cloud)

        XCTAssertEqual(cloud.writes.count, 2)
        let published = try XCTUnwrap(cloud.writes.last)
        XCTAssertTrue(published.hasSuffix(".json"))
        XCTAssertTrue(cloud.reads.contains(published))
        XCTAssertTrue(cloud.reads.contains(brokenManifest))
        XCTAssertTrue(cloud.removals.isEmpty)
        XCTAssertEqual(cloud.objects.filter { !cloud.writes.contains($0.key) }, earlier)
    }

    @MainActor private func seedRetentionCopies(in cloud: ArchiveMemoryCloud) async throws -> [(manifest: String, part: String)] {
        var copies: [(manifest: String, part: String)] = []
        for number in 0..<3 {
            let stem = ArchiveCloud.devicePrefix("home") + "173000000000\(number)-" + UUID().uuidString
            let manifest = stem + ".json", part = stem + "-00000.bin"
            let bytes = Data([UInt8(number)])
            let index = CloudArchiveIndex(device: "Home", createdAt: Date(timeIntervalSince1970: Double(number + 1)),
                                          parts: [.init(name: part, size: bytes.count, sha256: await ArchiveCloud.hash(bytes))])
            cloud.objects[manifest] = try JSONEncoder().encode(index)
            cloud.objects[part] = bytes
            copies.append((manifest, part))
        }
        return copies
    }

    @MainActor func testCorruptPartNeverPublishesCompleteManifestOrTouchesExistingBackup() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let source = root.appendingPathComponent("source"), output = root.appendingPathComponent("output"), cloud = ArchiveMemoryCloud()
        try Data("encrypted archive fixture".utf8).write(to:source)
        try await ArchiveCloud.upload(file:source,deviceID:"a",deviceName:"Work",to:cloud)
        let existing = try await ArchiveCloud.copies(on:cloud)
        cloud.corruptParts = true
        do { try await ArchiveCloud.upload(file:source,deviceID:"a",deviceName:"Work",to:cloud); XCTFail("Verification must stop publication") } catch {}
        let manifests = cloud.objects.keys.filter { $0.hasSuffix(".json") }
        XCTAssertEqual(manifests.count,1); XCTAssertNotNil(cloud.objects[existing[0].object.name])
        do { try await ArchiveCloud.download(existing[0],to:output,from:cloud); XCTFail("Damaged part must fail") } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath:output.path))
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath:root.path).contains { $0 != "source" })
    }
    func testIndexRejectsForeignPartNamesAndUnsupportedSizes() throws {
        let stem = "lenta-archive-v1-"+String(repeating:"a",count:64)+"-1730000000000-"+UUID().uuidString
        let index = CloudArchiveIndex(device:"Work",createdAt:Date(),parts:[.init(name:"../outside.bin",size:10,sha256:String(repeating:"a",count:64))])
        XCTAssertThrowsError(try index.validate(name:stem+".json"))
        XCTAssertFalse(CloudArchiveIndex.validName("../../secrets.json"))
    }

    @MainActor func testDownloadReadsPartsInOrderAndRejectsMissingOrDuplicateNames() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cloud = ArchiveMemoryCloud()
        let stem = ArchiveCloud.devicePrefix("fixture") + "1730000000000-" + UUID().uuidString
        let manifestName = stem + ".json"
        var parts: [CloudArchiveIndex.Part] = []
        for number in 0..<4 {
            let name = stem + String(format: "-%05d.bin", number)
            let bytes = Data([UInt8(number)])
            cloud.objects[name] = bytes
            parts.append(.init(name: name, size: bytes.count, sha256: await ArchiveCloud.hash(bytes)))
        }
        cloud.objects[manifestName] = Data()
        let index = CloudArchiveIndex(device: "Fixture", createdAt: Date(), parts: parts)
        let copy = CloudArchiveCopy(object: .init(id: manifestName, name: manifestName), index: index)
        let names = parts.map(\.name)
        let output = root.appendingPathComponent("output")
        let extraName = stem + "-99999.bin"
        let unrelated: [RemoteObject] = [
            .init(id: "extra-a", name: extraName),
            .init(id: "extra-b", name: extraName),
        ]
        XCTAssertTrue(CloudArchiveIndex.validName(extraName))
        XCTAssertFalse(names.contains(extraName))
        for extras in [[], unrelated] {
            cloud.reads = []
            cloud.transformListing = { objects in
                (objects + extras).sorted { $0.name > $1.name }
            }
            try await ArchiveCloud.download(copy, to: output, from: cloud)
            XCTAssertEqual(cloud.reads, names)
            XCTAssertEqual(try Data(contentsOf: output), Data([0, 1, 2, 3]))
            try FileManager.default.removeItem(at: output)
        }

        let third = names[2]
        let invalidListings: [([RemoteObject]) -> [RemoteObject]] = [
            { $0.filter { $0.name != third } },
            { $0 + [.init(id: "copy", name: third)] },
        ]
        for transform in invalidListings {
            cloud.reads = []
            cloud.transformListing = transform
            do {
                try await ArchiveCloud.download(copy, to: output, from: cloud)
                XCTFail("Missing or ambiguous parts must prevent the archive from being installed")
            } catch {
                XCTAssertEqual(error as? HistoryError, .corruptRecord)
            }
            XCTAssertEqual(cloud.reads, Array(names.prefix(2)))
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        }

        cloud.reads = []
        cloud.transformListing = { listing in
            withUnsafeCurrentTask { $0?.cancel() }
            return listing
        }
        let cancelled = Task { try await ArchiveCloud.download(copy, to: output, from: cloud) }
        do {
            try await cancelled.value
            XCTFail("Cancellation before indexing must stop the restore")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertTrue(cloud.reads.isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    @MainActor func testUploadVerificationDoesNotPublishWhenPartNameIsAmbiguous() async throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: source) }
        try Data([1]).write(to: source)
        let cloud = ArchiveMemoryCloud()
        cloud.transformListing = { listing in
            guard let part = listing.first else { return listing }
            return listing + [.init(id: "copy", name: part.name)]
        }
        do {
            try await ArchiveCloud.upload(file: source, deviceID: "fixture", deviceName: "Fixture", to: cloud)
            XCTFail("An ambiguous part must prevent manifest publication")
        } catch {
            XCTAssertTrue(error is LentaError)
        }
        XCTAssertEqual(cloud.writes.count, 1)
        XCTAssertTrue(cloud.writes.allSatisfy { $0.hasSuffix(".bin") })
        XCTAssertTrue(cloud.reads.isEmpty)
        XCTAssertTrue(cloud.removals.isEmpty)
    }
}

extension ArchiveCloudTests {
    @MainActor func testOrphanCleanupKeepsFreshPartsPublishedGroupsAndOtherDevices() async throws {
        let cloud = ArchiveMemoryCloud(), now = Date(), prefix = ArchiveCloud.devicePrefix("a")
        func stem(_ prefix:String,_ age:Double)->String { prefix+String(format:"%013lld",Int64((now.timeIntervalSince1970-age)*1000))+"-"+UUID().uuidString }
        let stale = stem(prefix,8*86400), fresh = stem(prefix,3600), published = stem(prefix,8*86400), other = stem(ArchiveCloud.devicePrefix("b"),8*86400)
        for name in [stale+"-00000.bin",fresh+"-00000.bin",published+"-00000.bin",other+"-00000.bin"] { cloud.objects[name] = Data([1]) }
        // Even an unreadable root preserves its parts: cleanup must not decide it is an orphan.
        cloud.objects[published+".json"] = Data("unreadable index".utf8)
        // Protect other devices even if the transport returns an extra object.
        let foreign = other + "-00000.bin"
        cloud.transformListing = { $0 + [RemoteObject(id: foreign, name: foreign)] }
        try await ArchiveCloud.removeOldOrphans(deviceID:"a",on:cloud,now:now)
        XCTAssertNil(cloud.objects[stale+"-00000.bin"])
        XCTAssertNotNil(cloud.objects[fresh+"-00000.bin"]); XCTAssertNotNil(cloud.objects[published+"-00000.bin"]); XCTAssertNotNil(cloud.objects[other+"-00000.bin"])
    }
}


extension ArchiveCloudTests {
    @MainActor func testRetentionUnpublishesRootBeforePartsAndPreservesGroupOnRootFailure() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let file = root.appendingPathComponent("fixture"), cloud = ArchiveMemoryCloud()
        try Data("encrypted fixture".utf8).write(to:file)
        for _ in 0..<3 { try await ArchiveCloud.upload(file:file,deviceID:"a",deviceName:"Mac",to:cloud) }
        let previous = cloud.objects
        cloud.failRootRemoval = true
        try await ArchiveCloud.upload(file:file,deviceID:"a",deviceName:"Mac",to:cloud)
        for (name,bytes) in previous { XCTAssertEqual(cloud.objects[name],bytes,"Failed unpublish must leave every referenced part intact") }
        XCTAssertFalse(cloud.removals.contains { $0.hasSuffix(".bin") })
        cloud.failRootRemoval = false; cloud.removals = []
        try await ArchiveCloud.upload(file:file,deviceID:"a",deviceName:"Mac",to:cloud)
        let remaining = try await ArchiveCloud.copies(on:cloud)
        XCTAssertEqual(remaining.count,3)
        for (index,name) in cloud.removals.enumerated() where name.hasSuffix(".bin") {
            let rootName = String(name.dropLast(10))+".json"
            XCTAssertTrue(cloud.removals.prefix(index).contains(rootName),"Every group must be unpublished before its parts are removed")
        }
    }
}

extension ArchiveCloudTests {

    @MainActor func testRetentionKeepsArchivesReadableWhenTwoManifestsShareParts() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cloud = ArchiveMemoryCloud()
        let source = root.appendingPathComponent("source")
        try Data("older version".utf8).write(to: source)
        try await ArchiveCloud.upload(file: source, deviceID: "home", deviceName: "Home", to: cloud)
        let first = try await ArchiveCloud.copies(on: cloud)
        let rotated = try XCTUnwrap(first.first)
        try cloud.dateManifest(rotated, at: 1)
        let original = Data("oldest retained history".utf8)
        try original.write(to: source)
        try await ArchiveCloud.upload(file: source, deviceID: "home", deviceName: "Home", to: cloud)
        let initial = try await ArchiveCloud.copies(on: cloud)
        let sharedCopy = try XCTUnwrap(initial.first)
        try cloud.dateManifest(sharedCopy, at: 2)
        let alias = "another-cloud-object-id"
        cloud.objects[alias] = try XCTUnwrap(cloud.objects[sharedCopy.id])
        cloud.namesByID[alias] = sharedCopy.object.name

        for value in ["second history", "third history"] {
            try Data(value.utf8).write(to: source)
            try await ArchiveCloud.upload(file: source, deviceID: "home", deviceName: "Home", to: cloud)
        }
        let copies = try await ArchiveCloud.copies(on: cloud)
        let shared = copies.filter { $0.object.name == sharedCopy.object.name }
        XCTAssertEqual(Set(shared.map(\.id)), Set([sharedCopy.id, alias]))
        XCTAssertEqual(Set(copies.map { $0.object.name }).count, 3)
        XCTAssertEqual(Set(cloud.removals), Set([rotated.object.name] + rotated.index.parts.map(\.name)))
        for (number, copy) in shared.enumerated() {
            let restored = root.appendingPathComponent("restored-\(number)")
            try await ArchiveCloud.download(copy, to: restored, from: cloud)
            XCTAssertEqual(try Data(contentsOf: restored), original)
        }
    }

    @MainActor func testRetentionRechecksTheExactRootWhenListingAnOldGroup() async throws {
        for groupRead in [1, 2] {
            try await checkNewlyListedRoot(onGroupRead: groupRead)
        }
    }

    @MainActor private func checkNewlyListedRoot(onGroupRead: Int) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cloud = ArchiveMemoryCloud()
        let source = root.appendingPathComponent("source")
        let original = Data("old history".utf8)
        try original.write(to: source)
        for _ in 0..<3 {
            try await ArchiveCloud.upload(file: source, deviceID: "home", deviceName: "Home", to: cloud)
        }
        let copies = try await ArchiveCloud.copies(on: cloud)
        let oldest = try XCTUnwrap(copies.last)
        try cloud.dateManifest(oldest, at: 1)
        let index = try XCTUnwrap(cloud.objects[oldest.id])
        let alias = "newly-listed-id"
        var reads = 0
        cloud.beforeListing = { prefix in
            guard prefix == String(oldest.object.name.dropLast(5)) else { return }
            reads += 1
            guard reads == onGroupRead else { return }
            cloud.beforeListing = nil
            cloud.objects[alias] = index
            cloud.namesByID[alias] = oldest.object.name
        }

        try await ArchiveCloud.upload(file: source, deviceID: "home", deviceName: "Home", to: cloud)
        let remaining = try await ArchiveCloud.copies(on: cloud)
        let sibling = try XCTUnwrap(remaining.first { $0.id == alias })
        XCTAssertEqual(cloud.removals, onGroupRead == 1 ? [] : [oldest.object.name])
        let restored = root.appendingPathComponent("restored")
        try await ArchiveCloud.download(sibling, to: restored, from: cloud)
        XCTAssertEqual(try Data(contentsOf: restored), original)
    }

    @MainActor func testUnreadableManifestKeepsOtherBackupsAvailableWithoutAuthorizingCleanup() async throws {
        let cloud = ArchiveMemoryCloud()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("synthetic history".utf8).write(to: file)
        try await ArchiveCloud.upload(file: file, deviceID: "home", deviceName: "Home", to: cloud)
        let badName = ArchiveCloud.devicePrefix("home") + "1730000000000-" + UUID().uuidString + ".json"
        cloud.objects[badName] = Data()
        let original = cloud.objects
        var skipped = 0
        let copies = try await ArchiveCloud.copies(on: cloud) { _ in skipped += 1 }
        XCTAssertEqual(copies.count, 1)
        XCTAssertEqual(skipped, 1)
        do {
            _ = try await ArchiveCloud.copies(on: cloud)
            XCTFail("Retention requires a complete, readable inventory")
        } catch {}
        cloud.readFailure = (badName, ArchiveCloudReadError.oversizedManifest)
        var sizeErrors = 0
        let readable = try await ArchiveCloud.copies(on: cloud) { error in
            XCTAssertEqual(error as? HistoryError, .oversizedRecord)
            sizeErrors += 1
        }
        XCTAssertEqual(readable.map(\.id), copies.map(\.id))
        XCTAssertEqual(sizeErrors, 1)
        do {
            _ = try await ArchiveCloud.copies(on: cloud)
            XCTFail("Strict inventory must report an oversized manifest")
        } catch HistoryError.oversizedRecord {}

        for failure: Error in [URLError(.timedOut), CancellationError(), HistoryError.oversizedRecord] {
            cloud.readFailure = (badName, failure)
            do {
                _ = try await ArchiveCloud.copies(on: cloud) { _ in XCTFail("Transport and cancellation errors must propagate") }
                XCTFail("Restore must report this failure")
            } catch {
                XCTAssertEqual(error as NSError, failure as NSError)
            }
        }
        XCTAssertEqual(cloud.objects, original)
        XCTAssertTrue(cloud.removals.isEmpty)
    }
}
