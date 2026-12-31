import XCTest
import LentaCore
@testable import Lenta

final class DeviceManagementTests: XCTestCase {
    @MainActor func testHiddenDeviceStillSynchronizesAndVisibilitySurvivesRestart() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let aDir = root.appendingPathComponent("a"), a = AppModel(testDirectory:aDir, pasteboard: isolatedPasteboard(),deviceID:"a"), b = AppModel(testDirectory:root.appendingPathComponent("b"), pasteboard: isolatedPasteboard(),deviceID:"b"), cloud = AccountCloud()
        a.provider = cloud; b.provider = cloud; a.auth.connected = true; b.auth.connected = true
        for _ in 0..<3 { await a.synchronize(); await b.synchronize() }
        XCTAssertEqual(a.otherDevices.map(\.id),["b"])
        XCTAssertNotNil(a.otherDevices.first?.lastSeen)
        a.section = AppModel.deviceSection("b"); try a.setDeviceHidden("b",hidden:true)
        XCTAssertTrue(a.otherDevices.isEmpty); XCTAssertEqual(a.section,"История")
        XCTAssertTrue(a.deviceStorage.first { $0.id == "b" }?.hidden == true)
        XCTAssertThrowsError(try a.setDeviceHidden("a",hidden:true))
        let id = UUID(); b.change(.insert(ClipContent(kind:.text,text:"Still shared",source:"Test",deviceName:"B",fingerprint:"still")),clip:id); b.change(.favorite(true),clip:id)
        await b.synchronize(); await a.synchronize()
        XCTAssertEqual(a.favoriteCount,1,"Hiding is local navigation, never revocation")
        let reopened = AppModel(testDirectory:aDir, pasteboard: isolatedPasteboard(),deviceID:"a")
        XCTAssertTrue(reopened.otherDevices.isEmpty); XCTAssertTrue(reopened.hiddenDeviceIDs.contains("b"))
        try reopened.setDeviceHidden("b",hidden:false); XCTAssertEqual(reopened.otherDevices.map(\.id),["b"])
    }
    func testLegacyDeviceHasUnknownLastSeenAndControlNamesAreRejected() throws {
        let old = try JSONDecoder().decode(SyncDevice.self,from:Data("{\"id\":\"old\",\"name\":\"Old Mac\"}".utf8))
        XCTAssertNil(old.lastSeen); XCTAssertTrue(old.valid)
        XCTAssertFalse(SyncDevice(id:"a",name:"Misleading\nMac").valid)
    }
    @MainActor func testUnchangedDeviceUsesModifiedTimeCacheAndHeartbeatWritesAreThrottled() async throws {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [DeviceTestHTTP.self]
        let current = SyncDevice(id:"mac",name:"Work",lastSeen:Date()), data = try JSONEncoder().encode(current)
        var reads = 0, patches = 0
        DeviceTestHTTP.reply = { request in
            if request.httpMethod == "PATCH" { patches += 1; return (200,Data("{}".utf8)) }
            if request.url!.path.hasSuffix("/files") { return (200,try! JSONSerialization.data(withJSONObject:["files":[["id":"device-file","name":current.filename,"modifiedTime":"2026-11-16T00:00:00Z"]]])) }
            reads += 1; return (200,data)
        }
        let provider = GoogleDriveProvider(auth:GoogleOAuth(loadSavedCredentials:false),session:URLSession(configuration:config),tokenOverride:{ "test-token" })
        let first = try await provider.synchronizeDevices(current)
        var nextPoll = current; nextPoll.lastSeen = current.lastSeen!.addingTimeInterval(20)
        let second = try await provider.synchronizeDevices(nextPoll)
        XCTAssertEqual(first,second,"An unchanged heartbeat must not rewrite local device metadata every poll")
        XCTAssertEqual(reads,1); XCTAssertEqual(patches,0)
        var later = current; later.lastSeen = current.lastSeen!.addingTimeInterval(301)
        _ = try await provider.synchronizeDevices(later); XCTAssertEqual(patches,1)
    }
    @MainActor func testPeerDeviceHeartbeatIsIndependentOfDriveListingOrder() async throws {
        let current = SyncDevice(id: "local", name: "Here", lastSeen: Date(timeIntervalSince1970: 30))
        let earlier = Date(timeIntervalSince1970: 10), latest = Date(timeIntervalSince1970: 20)
        let files = ["local": current,
                     "new": SyncDevice(id: "known", name: "Renamed", lastSeen: latest),
                     "old": SyncDevice(id: "known", name: "Before", lastSeen: earlier),
                     "undated": SyncDevice(id: "known", name: "Legacy"),
                     "tie-a": SyncDevice(id: "tie", name: "A", lastSeen: latest),
                     "tie-z": SyncDevice(id: "tie", name: "Z", lastSeen: latest),
                     "legacy-a": SyncDevice(id: "legacy", name: "A"),
                     "legacy-z": SyncDevice(id: "legacy", name: "Z")]
        let names = files.keys.sorted()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DeviceTestHTTP.self]
        defer { DeviceTestHTTP.reply = { _ in (500, Data()) } }
        for order in [names, Array(names.reversed())] {
            var writes = 0
            DeviceTestHTTP.reply = { request in
                guard request.httpMethod == "GET" else { writes += 1; return (500, Data()) }
                if request.url!.path.hasSuffix("/files") {
                    let rows = order.map { ["id": $0, "name": files[$0]!.filename] }
                    return (200, try! JSONSerialization.data(withJSONObject: ["files": rows]))
                }
                guard let device = files[request.url!.lastPathComponent] else { return (404, Data()) }
                return (200, try! JSONEncoder().encode(device))
            }
            let provider = GoogleDriveProvider(auth: GoogleOAuth(loadSavedCredentials: false),
                session: URLSession(configuration: config), tokenOverride: { "test-token" })
            let result = try await provider.synchronizeDevices(current)
            XCTAssertEqual(result.count, 4)
            XCTAssertEqual(result.first { $0.id == "known" }, files["new"])
            XCTAssertEqual(result.first { $0.id == "tie" }, files["tie-a"])
            XCTAssertEqual(result.first { $0.id == "legacy" }, files["legacy-a"])
            XCTAssertEqual(result.first { $0.id == "local" }, current)
            XCTAssertEqual(writes, 0)
        }
    }
    @MainActor func testDeviceMetadataBodyUsesItsSmallLimitBeforeDecoding() async throws {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [DeviceTestHTTP.self]
        let current = SyncDevice(id:"mac",name:"Work",lastSeen:Date())
        DeviceTestHTTP.reply = { request in
            if request.url!.path.hasSuffix("/files") { return (200,try! JSONSerialization.data(withJSONObject:["files":[["id":"device-file","name":current.filename]]])) }
            return (200,Data(repeating:65,count:4097))
        }
        let provider = GoogleDriveProvider(auth:GoogleOAuth(loadSavedCredentials:false),session:URLSession(configuration:config),tokenOverride:{ "test-token" })
        do { _ = try await provider.synchronizeDevices(current); XCTFail() }
        catch { XCTAssertEqual(error as? HistoryError,.oversizedRecord) }
    }
}
private final class DeviceTestHTTP: URLProtocol {
    static var reply: (URLRequest)->(Int,Data) = { _ in (500,Data()) }
    override class func canInit(with request:URLRequest)->Bool { true }
    override class func canonicalRequest(for request:URLRequest)->URLRequest { request }
    override func startLoading() {
        let (code,data) = Self.reply(request)
        client?.urlProtocol(self,didReceive:HTTPURLResponse(url:request.url!,statusCode:code,httpVersion:nil,headerFields:[:])!,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:data); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
