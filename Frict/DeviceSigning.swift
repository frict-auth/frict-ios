import Foundation
import Security

/// Signs with ECDSA P-256 over SHA-256 and returns the ASN.1 DER signature.
typealias Signer = (Data) throws -> Data

/// The bytes a device signs for one request (docs/device-protocol.md in frict-server).
func signedBytes(userID: String, unixSeconds: Int64, path: String, body: Data) -> Data {
  Data("frict-device-v1\n\(userID)\n\(unixSeconds)\n\(path)\n".utf8) + body
}

/// The Authorization header value for a device request, signed by `signer`.
func authorization(
  signer: Signer, userID: String, unixSeconds: Int64, path: String, body: Data
) throws -> String {
  let signature = try signer(
    signedBytes(userID: userID, unixSeconds: unixSeconds, path: path, body: body))
  return "Frict-P256 \(userID):\(unixSeconds):\(base64URL(signature))"
}

/// A Signer over a P-256 private SecKey. The X9.62 message algorithm returns DER.
func secKeySigner(_ key: SecKey) -> Signer {
  { data in
    var error: Unmanaged<CFError>?
    if let signature = SecKeyCreateSignature(
      key, .ecdsaSignatureMessageX962SHA256, data as CFData, &error)
    {
      return signature as Data
    }
    throw error?.takeRetainedValue() ?? SigningError.noSignature
  }
}

enum SigningError: Error {
  case noSignature
}

func base64URL(_ data: Data) -> String {
  data.base64EncodedString()
    .replacingOccurrences(of: "+", with: "-")
    .replacingOccurrences(of: "/", with: "_")
    .replacingOccurrences(of: "=", with: "")
}
