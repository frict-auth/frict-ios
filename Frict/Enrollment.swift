import Foundation

let enrollPath = "/device/v1/enroll"

/// The fid of a device with no push registration: frict-server requires a non-empty fid, and
/// such a device polls.
let noFID = "no-fid"

enum EnrollResult: Equatable {
  case enrolled(Account)
  case notAnActivationLink
  /// This phone already holds an account for the link's user on the link's host.
  case alreadyEnrolled
  /// This phone already holds `maxAccounts` accounts.
  case tooManyAccounts
  case keysUnavailable(String)
  case attestationFailed(String)
  case rejected(status: Int)
  case updateRequired
  case networkError(String)
  case storageFailed(String)
}

/// The enroll request body: see docs/app.md.
func enrollBody(code: String, keys: EnrollmentKeys, appAttest: AppAttestProof, fid: String)
  throws -> Data
{
  try JSONSerialization.data(
    withJSONObject: [
      "activation_code": code,
      "device_key": base64URL(keys.deviceKey),
      "approval_key": base64URL(keys.approvalKey),
      "app_attest": [
        "key_id": appAttest.keyID,
        "attestation": appAttest.attestation,
        "assertion": appAttest.assertion,
      ],
      "fid": fid,
    ], options: [.sortedKeys])
}

/// Claims an activation as a new account: new keys under new tags, App Attest's proof that
/// this app sent them, an enroll request signed with the device_key, and the account saved
/// with its default label once the server accepts. The keys are deleted again if the account
/// is not saved.
@MainActor
final class Enroller {
  let keys: any KeyMaker
  let attester: any AppAttester
  let store: any AccountStore
  let api: any DeviceAPI
  let unixSeconds: () -> Int64
  let newTags: () -> KeyTags

  init(
    keys: any KeyMaker, attester: any AppAttester, store: any AccountStore, api: any DeviceAPI,
    unixSeconds: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970) },
    newTags: @escaping () -> KeyTags = KeyTags.random
  ) {
    self.keys = keys
    self.attester = attester
    self.store = store
    self.api = api
    self.unixSeconds = unixSeconds
    self.newTags = newTags
  }

  func enroll(_ link: String, mode: UnlockMode) async -> EnrollResult {
    guard let activation = parseActivation(link) else { return .notAnActivationLink }
    let accounts: [Account]
    do {
      accounts = try store.load()
    } catch {
      return .storageFailed(String(describing: error))
    }
    if accounts.contains(where: { $0.isFor(host: activation.host, userID: activation.userID) }) {
      return .alreadyEnrolled
    }
    if accounts.count >= maxAccounts { return .tooManyAccounts }
    let tags = newTags()
    let result = await enroll(activation, tags: tags, mode: mode, accounts: accounts)
    if case .enrolled = result {} else { keys.delete(tags) }
    return result
  }

  private func enroll(
    _ activation: Activation, tags: KeyTags, mode: UnlockMode, accounts: [Account]
  ) async -> EnrollResult {
    let newKeys: EnrollmentKeys
    do {
      newKeys = try keys.create(tags, mode: mode)
    } catch {
      return .keysUnavailable(String(describing: error))
    }
    let proof: AppAttestProof
    do {
      proof = try await attestEnrollment(
        attester, userID: activation.userID, code: activation.code, keys: newKeys)
    } catch {
      return .attestationFailed(String(describing: error))
    }
    let body: Data
    let auth: String
    do {
      body = try enrollBody(code: activation.code, keys: newKeys, appAttest: proof, fid: noFID)
      auth = try authorization(
        signer: newKeys.deviceSigner, userID: activation.userID, unixSeconds: unixSeconds(),
        path: enrollPath, body: body)
    } catch {
      return .keysUnavailable(String(describing: error))
    }
    switch await api.post(host: activation.host, path: enrollPath, body: body, authorization: auth)
    {
    case .networkError(let message): return .networkError(message)
    case .updateRequired: return .updateRequired
    case .ok(let status, _) where status != 200: return .rejected(status: status)
    case .ok(_, let reply):
      let account = Account(
        host: activation.host, userID: activation.userID, unlockMode: mode, keys: tags,
        label: defaultLabel(
          username: username(reply), host: activation.host, userID: activation.userID))
      do {
        try store.save(accounts + [account])
      } catch {
        return .storageFailed(String(describing: error))
      }
      return .enrolled(account)
    }
  }
}

/// Saves `edited` as the label of `account`; returns the account as saved.
func nameAccount(_ account: Account, edited: String, store: any AccountStore) throws -> Account {
  var named = account
  named.label = chosenLabel(edited, default: account.label)
  try store.save(try store.load().map { $0 == account ? named : $0 })
  return named
}

/// The username in an enroll reply, or empty if it has none.
private func username(_ reply: Data) -> String {
  (try? JSONSerialization.jsonObject(with: reply) as? [String: Any])?["username"] as? String ?? ""
}
