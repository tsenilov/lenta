import CryptoKit
import Foundation

// Verify the published archive against the public key trusted by Lenta installations.
let arguments = CommandLine.arguments
guard arguments.count == 4 else { exit(2) }
let bytes = try Data(contentsOf: URL(fileURLWithPath: arguments[1]), options: .mappedIfSafe)
let encodedKey = try String(contentsOfFile: arguments[2], encoding: .utf8)
guard let keyData = Data(base64Encoded: encodedKey.trimmingCharacters(in: .whitespacesAndNewlines)) else { exit(2) }
let key = try Curve25519.Signing.PublicKey(rawRepresentation: keyData)
let signature = try Data(contentsOf: URL(fileURLWithPath: arguments[3]))
guard key.isValidSignature(signature, for: bytes) else { exit(1) }
print("Published Ed25519 archive signature verified.")
