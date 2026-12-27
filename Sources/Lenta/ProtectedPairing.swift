import Foundation
import CryptoKit
import LentaCore

/// Short-lived rendezvous in the hidden Drive space. An invitation discloses a
/// group UUID, never a history key. Neither a listing nor a signature by an
/// unknown device constitutes approval. Both people-facing actions are explicit.
@MainActor final class ProtectedPairing {
    typealias Device = CloudTrustV2.Device
    typealias Failure = CloudTrustV2.Failure
    typealias Intent = CloudPublicationGate.Intent
    static let prefix = "lenta-v2-enroll-"
    private static let lifetime: Int64 = 600
    private static let limit = 400_000

    fileprivate struct Offer: Codable, Equatable {
        let id: UUID
        let issued: Int64
        let group: UUID
        let scope: String
        let device: Device
        let generation: UInt64
    }

    struct Invitation: Codable, Equatable, Identifiable {
        fileprivate let offer: Offer
        fileprivate let signature: Data
        var id: UUID { offer.id }
        var device: Device { offer.device }
        var expiresAt: Date { Date(timeIntervalSince1970: Double(offer.issued) + 600) }
    }

    fileprivate struct Proof: Codable, Equatable {
        enum Role: String, Codable { case request, grant }
        let role: Role
        let id: UUID
        let parent: Data
        let device: Device
        let generation: UInt64
        let request: Data
    }

    fileprivate struct SignedProof: Codable, Equatable {
        let proof: Proof
        let signature: Data
    }

    struct Review: Equatable, Identifiable {
        let invitation: Invitation
        let device: Device
        let fingerprint: String
        fileprivate let request: SignedProof
        var id: UUID { request.proof.id }
        var expiresAt: Date { invitation.expiresAt }
    }

    /// Encrypted local storage only. Never encode a staging profile into Drive.
    struct Enrollment: Codable, Equatable {
        let profile: Data
        let issuer: Device
        fileprivate init(profile: Data, issuer: Device) { self.profile = profile; self.issuer = issuer }
    }

    private struct Joining: Codable, Equatable {
        let invitation: Invitation
        let request: SignedProof
        let profile: Data
    }

    private struct Hosted: Codable, Equatable {
        let invitation: Invitation
        var grant: SignedProof?
    }

    private let drive: GoogleDriveProvider
    private let trust: CloudTrustV2
    private let store: any SecretStore
    private let account: String
    private let enabled: @MainActor () -> Bool
    private let now: () -> Date
    private var hostKey: String { "enrollment-host-" + trust.name }
    private var joinKey: String { "enrollment-join-" + trust.name }

    init(drive: GoogleDriveProvider, trust: CloudTrustV2, store: any SecretStore,
         now: @escaping () -> Date = Date.init, isEnabled: @escaping @MainActor () -> Bool) throws {
        guard drive.location.valid, drive.location.folderID == nil, let account = drive.protectedAccount,
              trust.matches(account: account, folder: nil) else { throw Failure.invalid }
        let epoch = drive.protectedGeneration
        self.drive = drive
        self.trust = trust
        self.store = store
        self.account = account
        self.now = now
        self.enabled = {
            !Task.isCancelled && isEnabled() && drive.protectedGeneration == epoch && drive.protectedAccount == account
        }
    }

    private func check() throws {
        guard enabled() else { throw CancellationError() }
    }

    private static func encode<T: Encodable>(_ value: T) throws -> Data {
        try ProtectedCloudSync.encode(value)
    }

    private static func digest<T: Encodable>(_ value: T) throws -> Data {
        try Data(SHA256.hash(data: encode(value)))
    }

    private func read<T: Decodable>(_ type: T.Type, _ key: String) throws -> T? {
        try store.get(key).map { try JSONDecoder().decode(type, from: $0) }
    }

    private func save<T: Encodable>(_ value: T, _ key: String) throws {
        try store.set(Self.encode(value), account: key)
        try ProtectedCloudSync.flush(key, in: store)
    }

    private func validTime(_ invitation: Invitation) -> Bool {
        let time = now().timeIntervalSince1970
        return Double(invitation.offer.issued) <= time && time < invitation.expiresAt.timeIntervalSince1970
    }

    private func validate(_ invitation: Invitation) throws {
        try check()
        let offer = invitation.offer
        guard validTime(invitation), (1..<UInt64.max).contains(offer.generation),
              offer.scope == trust.enrollmentScope(group: offer.group) else { throw Failure.stale }
        try trust.verifyEnrollment(invitation.signature, data: Self.encode(offer), sender: offer.device)
    }

    private func verify(_ signed: SignedProof, role: Proof.Role, parent: Data, generation: UInt64) throws {
        let proof = signed.proof
        guard proof.role == role, proof.parent == parent, proof.generation == generation,
              (146...250_000).contains(proof.request.count) else { throw Failure.invalid }
        try trust.verifyEnrollment(signed.signature, data: Self.encode(proof), sender: proof.device)
    }

    private func review(_ invitation: Invitation, request: SignedProof, remote: Device,
                        binding: Data) throws -> Review {
        // Both Macs display the same 96-bit check, including the fresh request
        // and invitation, so an earlier session cannot reuse the comparison.
        let digest = try SHA256.hash(data: binding + Self.digest(request))
        let blocks = digest.prefix(12).map { String(format: "%02X", $0) }.joined()
        let text = stride(from: 0, to: 24, by: 4).map { String(blocks.dropFirst($0).prefix(4)) }.joined(separator: " ")
        return Review(invitation: invitation, device: remote, fingerprint: text, request: request)
    }

    private static func openPrefix(_ bucket: Int64) -> String { prefix + "open-\(bucket)-" }
    private static func requestPrefix(_ id: UUID) -> String { prefix + "request-" + id.uuidString + "-" }
    private static func grantPrefix(_ id: UUID) -> String { prefix + "grant-" + id.uuidString + "-" }
    private static func name(_ invitation: Invitation) -> String {
        openPrefix(invitation.offer.issued / lifetime) + invitation.id.uuidString + "-" + invitation.offer.scope
    }
    private static func name(_ proof: SignedProof, invitation: Invitation) -> String {
        let header = proof.proof.role == .request ? requestPrefix(invitation.id) : grantPrefix(proof.proof.id)
        return header + proof.proof.id.uuidString + "-" + invitation.offer.scope
    }

    /// The publication gate accepts generation zero only for the public,
    /// addressed join request before this installation's first V2 activation.
    static func recognizes(_ intent: Intent) -> Bool {
        guard intent.name.hasPrefix(prefix), intent.name.hasSuffix("-" + intent.scope),
              intent.name.utf8.count <= 250, intent.scope.utf8.count == 64 else { return false }
        let fields = intent.name.dropFirst(prefix.count).dropLast(65)
        guard fields.count > 37, let id = UUID(uuidString: String(fields.suffix(36))),
              fields.hasSuffix("-" + id.uuidString) else { return false }
        let head = String(fields.dropLast(37))
        if intent.generation == 0 {
            guard let invitation = UUID(uuidString: String(head.suffix(36))) else { return false }
            return head == "request-" + invitation.uuidString
        }
        if head == "grant-" + id.uuidString { return true }
        guard let bucket = Int64(head.dropFirst(5)) else { return false }
        return head == "open-\(bucket)"
    }

    static func reconcile(drive: GoogleDriveProvider, enabled: @escaping @MainActor () -> Bool) async throws {
        guard drive.location.folderID == nil, let intent = try drive.protectedGate().pendingIntent(),
              recognizes(intent) else { return }
        guard try await drive.protectedVerify(intent, limit: limit, recovering: false, enabled: enabled)
        else { throw ProtectedDriveTransport.Failure.unconfirmed }
    }

    private func list(_ prefix: String, limit: Int, bytes: Int) async throws -> [RemoteObject] {
        let rows = try await drive.protectedObjects(prefix: prefix, limit: limit, maximumBytes: bytes,
                                                    requireExplicitCompletion: true, enabled: enabled)
        try check()
        return rows
    }

    private func fetch<T: Decodable>(_ type: T.Type, _ row: RemoteObject, limit: Int) async throws -> T {
        let data = try await drive.protectedRead(row, limit: limit, enabled: enabled)
        try check()
        return try JSONDecoder().decode(type, from: data)
    }

    private func publish(_ bytes: Data, name: String, invitation: Invitation, generation: UInt64,
                         current: @escaping @MainActor () throws -> Bool) async throws {
        guard bytes.count <= Self.limit else { throw Failure.limit }
        let active: @MainActor () -> Bool = { [self] in
            enabled() && validTime(invitation) && (try? current()) == true
        }
        guard active() else { throw Failure.stale }
        let key = "enrollment-publication-" + CloudVault.identity(Data(name.utf8))
        let sha = CloudVault.identity(bytes)
        if let prior = try read(Intent.self, key) {
            guard prior.name == name, prior.sha256 == sha, prior.generation == generation,
                  prior.scope == invitation.offer.scope,
                  try await drive.protectedVerify(prior, limit: Self.limit, recovering: false, enabled: active)
            else { throw Failure.stale }
            return
        }
        guard try !drive.protectedGate().hasPendingWrite() else { throw CloudPublicationGate.Failure.unknownOutcome }
        let id = try await drive.reserveProtectedID(enabled: active)
        let intent = Intent(id: id, name: name, sha256: sha, generation: generation, scope: invitation.offer.scope)
        guard Self.recognizes(intent), active(), try store.get(key) == nil else { throw Failure.stale }
        try save(intent, key)
        let publication = ProtectedDriveTransport.Publication(intent: intent)
        do {
            try await drive.protectedUpload(publication, data: bytes, enabled: active)
        } catch {
            if !publication.dispatched || publication.rejected, try read(Intent.self, key) == intent {
                try store.remove(key)
            }
            throw error
        }
        guard try await drive.protectedVerify(intent, limit: Self.limit, recovering: false, enabled: active)
        else { throw ProtectedDriveTransport.Failure.unconfirmed }
    }

    func open() async throws -> Invitation {
        try check()
        let transport = try ProtectedDriveTransport(drive: drive, trust: trust, store: store, isEnabled: enabled)
        try await transport.reconcile()
        let status = try trust.status()
        let invitation: Invitation
        if let prior = try read(Hosted.self, hostKey), prior.grant == nil, validTime(prior.invitation),
           prior.invitation.device == status.own, prior.invitation.offer.generation == status.generation,
           prior.invitation.offer.group == status.group {
            invitation = prior.invitation
        } else {
            let offer = Offer(id: UUID(), issued: Int64(now().timeIntervalSince1970), group: status.group,
                              scope: status.scope, device: status.own, generation: status.generation)
            invitation = try Invitation(offer: offer, signature: trust.signEnrollment(Self.encode(offer)))
            try save(Hosted(invitation: invitation), hostKey)
        }
        try validate(invitation)
        try await publish(Self.encode(invitation), name: Self.name(invitation), invitation: invitation,
                          generation: status.generation) { [self] in
            try read(Hosted.self, hostKey) == Hosted(invitation: invitation) &&
                trust.status().generation == status.generation
        }
        try validate(invitation)
        return invitation
    }

    private func checkGuest() throws {
        try check()
        guard try trust.currentStatus() == nil,
              try !ProtectedCloudSync.activationPending(trust: trust, store: store) else { throw Failure.stale }
    }

    func invitations() async throws -> [Invitation] {
        try checkGuest()
        try await Self.reconcile(drive: drive, enabled: enabled)
        let bucket = Int64(now().timeIntervalSince1970) / Self.lifetime
        var invitations: [Invitation] = []
        var ids = Set<UUID>()
        for time in [bucket, bucket - 1] {
            for row in try await list(Self.openPrefix(time), limit: 32, bytes: 4096) {
                let invitation = try await fetch(Invitation.self, row, limit: 4096)
                guard validTime(invitation) else { continue }
                try validate(invitation)
                guard Self.name(invitation) == row.name, ids.insert(invitation.id).inserted else { throw Failure.invalid }
                invitations.append(invitation)
            }
        }
        try checkGuest()
        return invitations.filter(validTime).sorted { $0.expiresAt > $1.expiresAt }
    }

    private func stage(_ joining: Joining) throws -> (CloudTrustV2, MemorySecretStore) {
        let scratch = MemorySecretStore()
        let preview = try CloudTrustV2(account: account, folder: nil, store: scratch)
        try scratch.set(joining.profile, account: preview.name)
        let status = try preview.status()
        guard status.group == joining.invitation.offer.group, status.generation == 1, status.trusted.isEmpty,
              status.own == joining.request.proof.device else { throw Failure.stale }
        return (preview, scratch)
    }

    func request(_ invitation: Invitation, device: String) async throws -> Review {
        try checkGuest()
        try validate(invitation)
        try await Self.reconcile(drive: drive, enabled: enabled)
        try checkGuest()
        try validate(invitation)
        let joining: Joining
        let previous = try read(Joining.self, joinKey)
        if let previous, previous.invitation == invitation {
            joining = previous
        } else {
            let preview: CloudTrustV2
            let scratch: MemorySecretStore
            // The issuer may already have approved this Mac before expiry.
            // Reuse only the local keys. The signed request and comparison are fresh.
            if let previous, previous.invitation.offer.group == invitation.offer.group,
               previous.invitation.device == invitation.device {
                (preview, scratch) = try stage(previous)
            } else {
                scratch = MemorySecretStore()
                preview = try CloudTrustV2(account: account, folder: nil, store: scratch)
                _ = try preview.switchGroup(to: invitation.offer.group, replacing: nil, historyDeviceID: device)
            }
            let status = try preview.status()
            guard status.own.historyDeviceID == device else { throw Failure.stale }
            let outbound = try preview.pairing(with: invitation.device)
            let proof = try Proof(role: .request, id: UUID(), parent: Self.digest(invitation), device: status.own,
                                  generation: status.generation, request: outbound.request)
            let request = try SignedProof(proof: proof, signature: preview.signEnrollment(Self.encode(proof)))
            guard let profile = try scratch.get(preview.name) else { throw Failure.invalid }
            joining = Joining(invitation: invitation, request: request, profile: profile)
            try save(joining, joinKey)
        }
        let (preview, _) = try stage(joining)
        guard joining.request.proof.device.historyDeviceID == device else { throw Failure.stale }
        let request = joining.request
        try verify(request, role: .request, parent: Self.digest(invitation), generation: 1)
        try await publish(Self.encode(request), name: Self.name(request, invitation: invitation),
                          invitation: invitation, generation: 0) { [self] in
            try checkGuest()
            return try read(Joining.self, joinKey) == joining
        }
        try checkGuest()
        try validate(invitation)
        return try review(invitation, request: request, remote: invitation.device,
                          binding: preview.pairing(with: invitation.device).fingerprint)
    }

    private func hosting(_ invitation: Invitation) throws -> Hosted {
        try validate(invitation)
        let current = try trust.status()
        guard let hosted = try read(Hosted.self, hostKey), hosted.invitation == invitation,
              current.own == invitation.device, current.group == invitation.offer.group,
              current.generation == invitation.offer.generation ||
              (hosted.grant != nil && current.generation == invitation.offer.generation + 1)
        else { throw Failure.stale }
        return hosted
    }

    private func incoming(_ request: SignedProof, invitation: Invitation) throws -> Review {
        try verify(request, role: .request, parent: Self.digest(invitation), generation: 1)
        let device = request.proof.device
        let pairing = try trust.enrollmentPairing(with: device, request: request.proof.request)
        return try review(invitation, request: request, remote: device, binding: pairing.fingerprint)
    }

    func requests(_ invitation: Invitation) async throws -> [Review] {
        guard try hosting(invitation).grant == nil else { throw Failure.stale }
        let rows = try await list(Self.requestPrefix(invitation.id), limit: 16, bytes: 8192)
        var reviews: [Review] = []
        for row in rows {
            let request = try await fetch(SignedProof.self, row, limit: 8192)
            guard Self.name(request, invitation: invitation) == row.name else { throw Failure.invalid }
            reviews.append(try incoming(request, invitation: invitation))
        }
        guard try hosting(invitation).grant == nil else { throw Failure.stale }
        return reviews.sorted { $0.id.uuidString < $1.id.uuidString }
    }

    /// The caller has explicitly matched the visual check on the existing Mac.
    /// Reserve a single recipient locally before the first irreversible change.
    func approve(_ review: Review) async throws {
        let invitation = review.invitation
        _ = try hosting(invitation)
        let transport = try ProtectedDriveTransport(drive: drive, trust: trust, store: store, isEnabled: enabled)
        try await transport.reconcile()
        var hosted = try hosting(invitation)
        let request = review.request
        let generation = invitation.offer.generation
        let grant: SignedProof
        if let prior = hosted.grant {
            guard prior.proof.id == review.id, try prior.proof.parent == Self.digest(request),
                  review.device == request.proof.device else { throw Failure.stale }
            grant = prior
        } else {
            guard try incoming(request, invitation: invitation) == review else { throw Failure.stale }
            let reciprocal = try trust.enrollmentPairing(with: review.device, request: request.proof.request)
            let recovery = try trust.status().trusted.contains(review.device)
            let proof = try Proof(role: .grant, id: review.id, parent: Self.digest(request),
                                  device: invitation.device, generation: recovery ? generation : generation + 1,
                                  request: reciprocal.request)
            grant = try SignedProof(proof: proof, signature: trust.signEnrollment(Self.encode(proof)))
            hosted.grant = grant
            try save(hosted, hostKey)
        }
        guard try hosting(invitation).grant == grant else { throw Failure.stale }
        let connection = try ProtectedCloudSync(drive: drive, trust: trust, gate: drive.protectedGate(),
                                                 store: store, active: enabled)
        try connection.commitEnrollment(review.device, request: request.proof.request, generation: generation,
                                        grantGeneration: grant.proof.generation)
        try await publish(Self.encode(grant), name: Self.name(grant, invitation: invitation),
                          invitation: invitation, generation: grant.proof.generation) { [self] in
            let status = try trust.status()
            return try hosting(invitation).grant == grant && status.generation == grant.proof.generation &&
                status.trusted.contains(review.device)
        }
        try validate(invitation)
    }

    private func confirmation(_ review: Review) async throws -> (Joining, SignedProof)? {
        try checkGuest()
        let invitation = review.invitation
        try validate(invitation)
        guard let joining = try read(Joining.self, joinKey), joining.invitation == invitation,
              joining.request == review.request else { throw Failure.stale }
        let (preview, _) = try stage(joining)
        let pairing = try preview.pairing(with: invitation.device)
        guard try self.review(invitation, request: joining.request, remote: invitation.device,
                              binding: pairing.fingerprint) == review else { throw Failure.stale }
        let rows = try await list(Self.grantPrefix(review.id), limit: 1, bytes: Self.limit)
        try checkGuest()
        try validate(invitation)
        guard let row = rows.first else { return nil }
        let grant = try await fetch(SignedProof.self, row, limit: Self.limit)
        try checkGuest()
        try validate(invitation)
        guard try read(Joining.self, joinKey) == joining, grant.proof.device == invitation.device,
              grant.proof.id == review.id, Self.name(grant, invitation: invitation) == row.name else { throw Failure.stale }
        let issued = invitation.offer.generation
        guard grant.proof.generation == issued || grant.proof.generation == issued + 1 else { throw Failure.stale }
        try verify(grant, role: .grant, parent: Self.digest(joining.request), generation: grant.proof.generation)
        try preview.checkApproval(invitation.device, request: grant.proof.request, confirmedFingerprint: pairing.fingerprint)
        guard try await ProtectedDriveTransport.hasNewerPresence(invitation.device,
            generation: grant.proof.generation, prefix: preview.status().prefix, drive: drive, enabled: enabled) == false
        else { throw Failure.stale }
        try checkGuest()
        try validate(invitation)
        guard try read(Joining.self, joinKey) == joining else { throw Failure.stale }
        return (joining, grant)
    }

    func isApproved(_ review: Review) async throws -> Bool {
        try await confirmation(review) != nil
    }

    /// The caller explicitly confirmed the visual comparison on the joining Mac.
    /// A signed grant alone must never trigger activation from a background poll.
    func accept(_ review: Review, device: String, clock: UInt64, preferences: SharedPreferences) async throws -> Bool {
        guard let (joining, grant) = try await confirmation(review) else { return false }
        let (preview, scratch) = try stage(joining)
        let issuer = review.invitation.device
        guard joining.request.proof.device.historyDeviceID == device else { throw Failure.stale }
        let pairing = try preview.pairing(with: issuer)
        try preview.approve(issuer, request: grant.proof.request, confirmedFingerprint: pairing.fingerprint)
        guard let profile = try scratch.get(preview.name) else { throw Failure.invalid }
        try checkGuest()
        try validate(review.invitation)
        try ProtectedCloudSync.activate(trust: trust, gate: drive.protectedGate(), store: store,
            group: review.invitation.offer.group, device: device, clock: clock, preferences: preferences,
            enrollment: Enrollment(profile: profile, issuer: issuer))
        try store.remove(joinKey)
        return true
    }
}
