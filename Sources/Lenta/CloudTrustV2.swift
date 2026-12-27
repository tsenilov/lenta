import Foundation
import CryptoKit

/// Local, symmetric pairing. No remote roster can grant trust. A local removal
/// rotates only this Mac's sending key. Global retirement requires explicitly
/// switching every retained Mac to a fresh group and stopping all old writers.
@MainActor final class CloudTrustV2 {
    enum Failure: Error, Equatable { case invalid, stale, unauthorized, notAddressed, duplicate, limit, pending }
    enum Purpose: String { case history, collections, settings, backup, archiveIndex, archivePart, removal, receipt }

    struct Device: Codable, Equatable {
        let signing: Data
        let agreement: Data
        let historyDeviceID: String?
        var id: Data { Data(SHA256.hash(data: signing + agreement)) }

        init(signing: Data, agreement: Data, historyDeviceID: String? = nil) {
            self.signing = signing
            self.agreement = agreement
            self.historyDeviceID = historyDeviceID
        }

        func validate() throws {
            guard signing.count == 32, agreement.count == 32 else { throw Failure.invalid }
            if let historyDeviceID {
                guard (1...128).contains(historyDeviceID.utf8.count),
                      historyDeviceID.utf8.allSatisfy({ (33...126).contains($0) }) else { throw Failure.invalid }
            }
            _ = try Curve25519.Signing.PublicKey(rawRepresentation: signing)
            _ = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: agreement)
        }
    }

    struct Status {
        let group: UUID
        let own: Device
        let trusted: [Device]
        let generation: UInt64
        let scope: String
        let prefix: String
    }

    struct Pairing {
        let request: Data
        let fingerprint: Data
    }

    /// The transport may send this only through commit, which rechecks the
    /// active local generation after asynchronous encoding or queueing.
    struct Draft {
        fileprivate let scope: Data
        fileprivate let sender: Device
        fileprivate let generation: UInt64
        fileprivate let value: Data
    }

    private struct Profile: Codable {
        let location: Data
        let group: UUID
        let signing: Data
        let agreement: Data
        let historyDeviceID: String?
        var previousGroups: [UUID]
        var generation: UInt64
        var sendingKey: Data
        var trusted: [Device]
        var retired: [Device]
        var knownSources: [Device] = []
        var removals: [SavedRemoval] = []

        var signer: Curve25519.Signing.PrivateKey { get throws { try .init(rawRepresentation: signing) } }
        var recipient: Curve25519.KeyAgreement.PrivateKey { get throws { try .init(rawRepresentation: agreement) } }
        var device: Device {
            get throws {
                try Device(signing: signer.publicKey.rawRepresentation,
                           agreement: recipient.publicKey.rawRepresentation, historyDeviceID: historyDeviceID)
            }
        }
    }

    private struct Grant: Codable {
        let recipient: Data
        let encapsulation: Data
        let sealed: Data
    }

    private struct Header: Codable {
        let sender: Device
        let generation: UInt64
        let grants: [Grant]
    }

    private let store: any SecretStore
    private let location: Data
    let name: String
    private let suite = HPKE.Ciphersuite.Curve25519_SHA256_ChachaPoly
    private let maximumPayload = 139_900_000

    init(account: String, folder: String?, store: any SecretStore) throws {
        location = try Self.locationDigest(account: account, folder: folder)
        name = "cloud-trust-v2-" + location.map { String(format: "%02x", $0) }.joined()
        self.store = store
    }

    func matches(account: String, folder: String?) -> Bool {
        (try? Self.locationDigest(account: account, folder: folder)) == location
    }

    private static func locationDigest(account: String, folder: String?) throws -> Data {
        guard !account.isEmpty, account.utf8.count <= 4096,
              folder?.isEmpty != true, (folder?.utf8.count ?? 0) <= 4096 else { throw Failure.invalid }
        return try Self.digest(Self.encode(["org.lenta.cloud/v2", account, folder]))
    }

    /// Call only after explicit setup. Never bootstrap automatically on a read
    /// error. All writers must stop using v1 before creating or joining a group.
    func switchGroup(to group: UUID, replacing expected: UUID?, historyDeviceID: String? = nil) throws -> Status {
        let previous = try load()
        guard previous?.group == expected else { throw Failure.stale }
        var retired = previous?.previousGroups ?? []
        if let previous { retired.append(previous.group) }
        guard !retired.contains(group) else { throw Failure.stale }
        guard retired.count <= 1024 else { throw Failure.limit }
        let profile = Profile(location: location, group: group, signing: Curve25519.Signing.PrivateKey().rawRepresentation,
                              agreement: Curve25519.KeyAgreement.PrivateKey().rawRepresentation,
                              historyDeviceID: historyDeviceID,
                              previousGroups: retired, generation: 1, sendingKey: Self.randomKey(),
                              trusted: [], retired: [])
        return try save(profile)
    }

    func status() throws -> Status { try describe(active()) }
    func currentStatus() throws -> Status? { try load().map(describe) }

    /// Both peers compare the same fingerprint over an independent channel.
    /// Authenticated HPKE and Ed25519 prove possession of both private keys.
    func pairing(with other: Device) throws -> Pairing {
        let profile = try active()
        try validateNew(other, in: profile)
        return try pairing(with: other, profile: profile)
    }

    private func pairing(with other: Device, profile: Profile) throws -> Pairing {
        let own = try profile.device
        let fingerprint = try fingerprint(own, other, profile)
        let grant = try wrap(fingerprint, to: other, profile: profile, info: fingerprint)
        let payload = try grant.encapsulation + grant.sealed + Self.encode(profile.retired)
        let signed = try profile.signer.signature(for: fingerprint + payload)
        return Pairing(request: signed + payload, fingerprint: fingerprint)
    }

    @discardableResult
    func approve(_ device: Device, request: Data, confirmedFingerprint: Data) throws -> Status {
        return try rotate(validatedApproval(device, request: request, confirmedFingerprint: confirmedFingerprint))
    }

    func checkApproval(_ device: Device, request: Data, confirmedFingerprint: Data) throws {
        try checkNextProfile(validatedApproval(device, request: request, confirmedFingerprint: confirmedFingerprint))
    }

    private func validatedApproval(_ device: Device, request: Data, confirmedFingerprint: Data) throws -> Profile {
        var profile = try active()
        try validateNew(device, in: profile)
        let retired = try verifiedRetirements(device, request: request, confirmedFingerprint: confirmedFingerprint,
                                              profile: profile)
        // Carry signed tombstones forward during pairing. A conflict with an
        // approved device must be explicitly resolved locally before pairing.
        for item in retired where !profile.retired.contains(item) {
            try validateNew(item, in: profile)
            profile.retired.append(item)
        }
        try validateNew(device, in: profile)
        profile.trusted.append(device)
        profile.knownSources.append(device)
        return profile
    }

    private func verifiedRetirements(_ device: Device, request: Data, confirmedFingerprint: Data,
                                     profile: Profile) throws -> [Device] {
        let own = try profile.device
        let binding = try fingerprint(own, device, profile)
        guard (146...250_000).contains(request.count), binding == confirmedFingerprint else { throw Failure.invalid }
        let payload = Data(request.dropFirst(64))
        try verify(Data(request.prefix(64)), bytes: binding + payload, signer: device)
        let grant = Grant(recipient: own.id, encapsulation: Data(payload.prefix(32)), sealed: Data(payload.dropFirst(32).prefix(48)))
        guard try unwrap(grant, from: device, profile: profile, info: binding) == binding else { throw Failure.invalid }
        let retired = try JSONDecoder().decode([Device].self, from: Data(payload.dropFirst(80)))
        guard retired.count <= 1024 else { throw Failure.limit }
        return retired
    }

    /// A stalled guest can prove possession again. This never approves a new
    /// key, processes a removal or changes the issuer's trust generation.
    func enrollmentPairing(with device: Device, request: Data) throws -> Pairing {
        let profile = try active()
        if profile.trusted.contains(device) {
            let pair = try pairing(with: device, profile: profile)
            let retired = try verifiedRetirements(device, request: request, confirmedFingerprint: pair.fingerprint,
                                                  profile: profile)
            guard retired.isEmpty else { throw Failure.invalid }
            return pair
        }
        let pair = try pairing(with: device)
        try checkApproval(device, request: request, confirmedFingerprint: pair.fingerprint)
        return pair
    }

    @discardableResult
    func rotate() throws -> Status { try rotate(active()) }

    private func rotate(_ profile: Profile) throws -> Status {
        var next = profile
        guard profile.generation < UInt64.max else { throw Failure.limit }
        next.generation += 1
        next.sendingKey = Self.randomKey()
        return try save(next)
    }

    private func checkNextProfile(_ profile: Profile) throws {
        guard profile.generation < UInt64.max else { throw Failure.limit }
        var next = profile
        next.generation += 1
        try validate(next)
        guard try Self.encode(next).count <= 2_000_000 else { throw Failure.limit }
    }

    func prepare(_ bytes: Data, objectID: UUID, purpose: Purpose) throws -> Draft {
        guard bytes.count <= maximumPayload else { throw Failure.limit }
        let profile = try active()
        let own = try profile.device
        let info = try context(profile, objectID, purpose, own, profile.generation)
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: profile.sendingKey),
                                         salt: scope(profile), info: info, outputByteCount: 32)
        // Each grant wraps only this object's key, never a journal or sending key.
        let raw = key.withUnsafeBytes { Data($0) }
        let grants = try ([own] + profile.trusted).map {
            try wrap(raw, to: $0, profile: profile, info: info + $0.id)
        }
        let header = try Self.encode(Header(sender: own, generation: profile.generation, grants: grants))
        let binding = info + Self.digest(header)
        guard header.count <= 64_000, let body = try AES.GCM.seal(bytes, using: key, authenticating: binding).combined
        else { throw Failure.limit }
        let signature = try profile.signer.signature(for: binding + Self.digest(body))
        let size = withUnsafeBytes(of: UInt16(header.count).bigEndian) { Data($0) }
        return Draft(scope: scope(profile), sender: own, generation: profile.generation,
                         value: Data([2]) + size + header + signature + body)
    }

    /// Synchronous, single-writer handoff. The durable outbox must check this
    /// generation again on upload and invalidate old undelivered jobs on change.
    /// In-flight submissions already handed to a transport cannot be retracted.
    func commit(_ draft: Draft, enqueue: (Data) throws -> Void) throws {
        let profile = try active()
        guard draft.scope == scope(profile), try draft.sender == profile.device,
              draft.generation == profile.generation else { throw Failure.stale }
        try enqueue(draft.value)
    }

    func open(_ message: Data, objectID: UUID, purpose: Purpose,
              expectedSender: Device? = nil, expectedGeneration: UInt64? = nil) throws -> Data {
        guard message.first == 2, message.count >= 95, message.count <= maximumPayload + 64_095 else {
            throw Failure.invalid
        }
        let headerSize = message.dropFirst().prefix(2).reduce(0) { $0 * 256 + Int($1) }
        guard headerSize <= 64_000, message.count >= 95 + headerSize else { throw Failure.invalid }
        let headerBytes = Data(message.dropFirst(3).prefix(headerSize))
        let header = try JSONDecoder().decode(Header.self, from: headerBytes)
        let profile = try active()
        let own = try profile.device
        guard header.generation > 0, (1...129).contains(header.grants.count),
              expectedSender == nil || header.sender == expectedSender,
              expectedGeneration == nil || header.generation == expectedGeneration,
              header.sender == own || profile.trusted.contains(header.sender) else { throw Failure.unauthorized }
        let info = try context(profile, objectID, purpose, header.sender, header.generation)
        let binding = info + Self.digest(headerBytes)
        let signed = message.dropFirst(3 + headerSize)
        let body = Data(signed.dropFirst(64))
        guard body.count <= maximumPayload + 28 else { throw Failure.limit }
        try verify(Data(signed.prefix(64)), bytes: binding + Self.digest(body), signer: header.sender)
        guard let grant = header.grants.first(where: { $0.recipient == own.id }) else { throw Failure.notAddressed }
        let key = try unwrap(grant, from: header.sender, profile: profile, info: info + own.id)
        guard key.count == 32 else { throw Failure.invalid }
        return try AES.GCM.open(AES.GCM.SealedBox(combined: body), using: SymmetricKey(data: key),
                                authenticating: binding)
    }

    private func fingerprint(_ left: Device, _ right: Device, _ profile: Profile) throws -> Data {
        let devices = [left, right].sorted { $0.id.lexicographicallyPrecedes($1.id) }
        return try Self.digest(Data("pair/v2".utf8) + scope(profile) + Self.encode(devices))
    }

    private func context(_ profile: Profile, _ id: UUID, _ purpose: Purpose,
                         _ sender: Device, _ generation: UInt64) throws -> Data {
        try Self.encode(["object/v2", scope(profile).base64EncodedString(), id.uuidString,
                         purpose.rawValue, sender.id.base64EncodedString(), String(generation)])
    }

    private func scope(_ profile: Profile) -> Data { scope(group: profile.group) }

    private func scope(group: UUID) -> Data {
        Self.digest(location + Data(group.uuidString.utf8))
    }

    func enrollmentScope(group: UUID) -> String {
        scope(group: group).map { String(format: "%02x", $0) }.joined()
    }

    // Only the signed rendezvous metadata uses this domain. Addressed requests
    // must independently pass checkApproval, including recipient key possession.
    private func enrollmentMessage(_ data: Data) -> Data {
        Data("org.lenta.enrollment/v1".utf8) + location + data
    }

    func signEnrollment(_ data: Data) throws -> Data {
        try active().signer.signature(for: enrollmentMessage(data))
    }

    func verifyEnrollment(_ signature: Data, data: Data, sender: Device) throws {
        try sender.validate()
        try verify(signature, bytes: enrollmentMessage(data), signer: sender)
    }

    /// The local activation journal contains the already verified staging
    /// profile. Never replace an existing identity, even after an interrupted join.
    func installEnrollment(_ enrollment: ProtectedPairing.Enrollment, group: UUID, device: String) throws -> Status {
        guard try load() == nil else { throw Failure.stale }
        let profile = try JSONDecoder().decode(Profile.self, from: enrollment.profile)
        guard profile.group == group, profile.historyDeviceID == device, profile.generation == 2,
              profile.trusted == [enrollment.issuer], profile.knownSources == profile.trusted,
              profile.previousGroups.isEmpty, profile.removals.isEmpty else { throw Failure.invalid }
        return try save(profile)
    }

    private func validateNew(_ device: Device, in profile: Profile) throws {
        try device.validate()
        let own = try profile.device
        guard !([own] + profile.trusted + profile.retired).contains(where: {
            $0.agreement == device.agreement || $0.signing == device.signing ||
            (device.historyDeviceID != nil && $0.historyDeviceID == device.historyDeviceID)
        }) else { throw Failure.duplicate }
    }

    private func describe(_ profile: Profile) throws -> Status {
        let hash = scope(profile).map { String(format: "%02x", $0) }.joined()
        return try Status(group: profile.group, own: profile.device, trusted: profile.trusted,
                          generation: profile.generation, scope: hash, prefix: "lenta-v2-" + hash + "-")
    }

    private func active() throws -> Profile {
        guard let profile = try load() else { throw Failure.invalid }
        return profile
    }

    private func load() throws -> Profile? {
        guard let bytes = try store.get(name) else { return nil }
        guard bytes.count <= 2_000_000 else { throw Failure.limit }
        let profile = try JSONDecoder().decode(Profile.self, from: bytes)
        try validate(profile)
        return profile
    }

    private func validate(_ profile: Profile) throws {
        guard profile.location == location, profile.sendingKey.count == 32, profile.generation > 0, profile.previousGroups.count <= 1024,
              !profile.previousGroups.contains(profile.group), profile.trusted.count <= 128,
              profile.trusted.count + profile.retired.count <= 1024, profile.knownSources.count <= 1024 else {
            throw Failure.invalid
        }
        var signing = Set<Data>(), agreement = Set<Data>()
        for device in try [profile.device] + profile.trusted + profile.retired {
            try device.validate()
            guard signing.insert(device.signing).inserted, agreement.insert(device.agreement).inserted else {
                throw Failure.duplicate
            }
        }
    }

    private func save(_ profile: Profile) throws -> Status {
        try validate(profile)
        let status = try describe(profile)
        // One authenticated local record contains trust, keys and generation.
        // Never publish the proposed state before this atomic replacement succeeds.
        let encoded = try Self.encode(profile)
        guard encoded.count <= 2_000_000 else { throw Failure.limit }
        try store.set(encoded, account: name)
        return status
    }

    private func verify(_ signature: Data, bytes: Data, signer: Device) throws {
        let key = try Curve25519.Signing.PublicKey(rawRepresentation: signer.signing)
        guard key.isValidSignature(signature, for: bytes) else { throw Failure.invalid }
    }

    private func wrap(_ data: Data, to device: Device, profile: Profile, info: Data) throws -> Grant {
        let key = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: device.agreement)
        var sender = try HPKE.Sender(recipientKey: key, ciphersuite: suite, info: info,
                                     authenticatedBy: profile.recipient)
        return try Grant(recipient: device.id, encapsulation: sender.encapsulatedKey, sealed: sender.seal(data))
    }

    private func unwrap(_ grant: Grant, from device: Device, profile: Profile, info: Data) throws -> Data {
        guard grant.encapsulation.count == 32, grant.sealed.count == 48 else { throw Failure.invalid }
        let key = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: device.agreement)
        var recipient = try HPKE.Recipient(privateKey: profile.recipient, ciphersuite: suite, info: info,
                                           encapsulatedKey: grant.encapsulation, authenticatedBy: key)
        return try recipient.open(grant.sealed)
    }

    private static func digest(_ input: Data) -> Data { Data(SHA256.hash(data: input)) }
    private static func randomKey() -> Data { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }

    nonisolated private static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }
}

extension CloudTrustV2 {
    private struct SavedRemoval: Codable {
        let target: Data
        let sourceIndices: [Int]
        let operation: UUID
        let initialCount: Int
        let signature: Data
    }

    struct Removal: Codable, Equatable {
        let issuer: Device
        let target: Device
        let sources: [Device]
        let operation: UUID
        let initialCount: Int
        let signature: Data

        var encoded: Data { get throws { try CloudTrustV2.encode(self) } }
    }

    struct Receipt: Codable {
        let sender: Device
        let generation: UInt64
        let signature: Data
    }

    struct Coverage {
        let confirmed: [Device]
        let pending: [Device]
    }

    func issuedRemovals() throws -> [Removal] {
        let profile = try active()
        return try profile.retired.compactMap { try savedRemoval($0, profile: profile) }
    }

    func checkRemoval(_ removal: Removal, from sender: Device) throws -> Bool {
        var profile = try active()
        let own = try profile.device
        guard removal.issuer == sender, profile.trusted.contains(sender), own != removal.target
        else { throw Failure.unauthorized }
        _ = try verify(removal, profile: profile)
        guard !profile.retired.contains(removal.target) else { return false }
        if let position = profile.trusted.firstIndex(of: removal.target) {
            profile.trusted.remove(at: position)
        } else {
            try validateNew(removal.target, in: profile)
        }
        profile.retired.append(removal.target)
        try checkNextProfile(profile)
        return true
    }

    private func statement(issuer: Device, target: Device, sources: [Device],
                           operation: UUID, initialCount: Int, profile: Profile) throws -> Data {
        guard (0...1024).contains(initialCount), sources.count <= 128, sources.contains(issuer), !sources.contains(target),
              Set(sources.map(\.id)).count == sources.count else { throw Failure.invalid }
        try issuer.validate()
        try target.validate()
        for source in sources { try source.validate() }
        return try Data("removal/v2".utf8) + scope(profile) + Data(operation.uuidString.utf8)
            + issuer.id + target.id + Self.digest(Self.encode(sources)) + Data(String(initialCount).utf8)
    }

    private func verify(_ removal: Removal, profile: Profile) throws -> Data {
        let body = try statement(issuer: removal.issuer, target: removal.target, sources: removal.sources,
                                 operation: removal.operation, initialCount: removal.initialCount, profile: profile)
        try verify(removal.signature, bytes: body, signer: removal.issuer)
        return Self.digest(body)
    }

    private func savedRemoval(_ device: Device, profile: Profile) throws -> Removal? {
        guard let saved = profile.removals.first(where: { $0.target == device.id }) else { return nil }
        guard profile.retired.contains(device), saved.initialCount <= profile.knownSources.count,
              saved.sourceIndices.allSatisfy({ (0..<saved.initialCount).contains($0) }) else { throw Failure.invalid }
        let own = try profile.device
        let sources = [own] + saved.sourceIndices.map { profile.knownSources[$0] }
        let removal = Removal(issuer: own, target: device, sources: sources, operation: saved.operation,
                              initialCount: saved.initialCount, signature: saved.signature)
        _ = try verify(removal, profile: profile)
        return removal
    }

    /// The caller must fence and drain real v1, archive, and old-generation
    /// writers before returning true. This fixture has no Drive worker of its own.
    /// The signed request, recipient tombstone and key change commit together.
    /// Keep a compact frozen source list even if another removal happens next.
    func removeHere(_ device: Device, writersQuiesced: () throws -> Bool) throws -> Removal {
        guard try writersQuiesced() else { throw Failure.pending }
        let profile = try active()
        if let prior = try savedRemoval(device, profile: profile) { return prior }
        _ = try rotate(preparedRemoval(device, profile: profile))
        guard let saved = try savedRemoval(device, profile: active()) else { throw Failure.stale }
        return saved
    }

    func checkLocalRemoval(_ device: Device) throws {
        let profile = try active()
        if try savedRemoval(device, profile: profile) != nil { return }
        try checkNextProfile(preparedRemoval(device, profile: profile))
    }

    private func preparedRemoval(_ device: Device, profile: Profile) throws -> Profile {
        var profile = profile
        guard let index = profile.trusted.firstIndex(of: device) else { throw Failure.unauthorized }
        let own = try profile.device
        profile.retired.append(profile.trusted.remove(at: index))
        let sources = [own] + profile.trusted
        let indices = try profile.trusted.map { source in
            guard let index = profile.knownSources.firstIndex(of: source) else { throw Failure.invalid }
            return index
        }
        let operation = UUID()
        let count = profile.knownSources.count
        let body = try statement(issuer: own, target: device, sources: sources, operation: operation,
                                 initialCount: count, profile: profile)
        let signature = try profile.signer.signature(for: body)
        profile.removals.append(SavedRemoval(target: device.id, sourceIndices: indices, operation: operation,
                                             initialCount: count, signature: signature))
        return profile
    }

    /// Confirmation is local. No unauthenticated Drive roster can remove peers.
    /// Calling twice for the same target never restores access or rotates twice.
    func acknowledge(_ removal: Removal, confirmedTarget: Device,
                     writersQuiesced: () throws -> Bool) throws -> Receipt {
        guard try writersQuiesced() else { throw Failure.pending }
        var profile = try active()
        let own = try profile.device
        let digest = try verify(removal, profile: profile)
        guard confirmedTarget == removal.target, own != confirmedTarget,
              removal.issuer == own || profile.trusted.contains(removal.issuer) else { throw Failure.unauthorized }
        if !profile.retired.contains(confirmedTarget) {
            if let index = profile.trusted.firstIndex(of: confirmedTarget) {
                profile.trusted.remove(at: index)
            } else {
                try validateNew(confirmedTarget, in: profile)
            }
            profile.retired.append(confirmedTarget)
            _ = try rotate(profile)
        }
        let saved = try active()
        guard try saved.device == own, saved.retired.contains(confirmedTarget) else { throw Failure.stale }
        let body = receiptBody(digest, own, saved.generation)
        return try Receipt(sender: own, generation: saved.generation, signature: saved.signer.signature(for: body))
    }

    private func receiptBody(_ operation: Data, _ device: Device, _ generation: UInt64) -> Data {
        Data("receipt/v2".utf8) + operation + device.id + Data(String(generation).utf8)
    }

    /// Counts only the original signed source list plus newly discovered local
    /// peers. A missing, offline or later removed writer cannot silently count.
    func coverage(of removal: Removal, receipts: [Receipt]) throws -> Coverage {
        let profile = try active()
        let own = try profile.device
        guard removal.issuer == own, profile.retired.contains(removal.target),
              receipts.count <= 2048, try savedRemoval(removal.target, profile: profile) == removal
        else { throw Failure.invalid }
        let operation = try verify(removal, profile: profile)
        var covered = Set([own.id])
        guard profile.knownSources.count >= removal.initialCount else { throw Failure.stale }
        let sources = removal.sources + profile.knownSources.dropFirst(removal.initialCount)
        for ack in receipts {
            guard ack.generation > 0, sources.contains(ack.sender) else { throw Failure.invalid }
            let body = receiptBody(operation, ack.sender, ack.generation)
            try verify(ack.signature, bytes: body, signer: ack.sender)
            covered.insert(ack.sender.id)
        }
        return Coverage(confirmed: sources.filter { covered.contains($0.id) },
                        pending: sources.filter { !covered.contains($0.id) })
    }
}
