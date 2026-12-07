import Foundation

let pendingPath = "/device/v1/pending"
let challengePath = "/device/v1/challenge"
let answerPath = "/device/v1/answer"
let removePath = "/device/v1/remove"

/// Until the server sets one; also the wait after a failed poll.
let defaultPollSeconds = 5

/// A pending sign-in, as `/device/v1/challenge` describes it. Any field but `id` may be empty.
struct Challenge: Equatable {
  let id: String
  let username: String
  let ipaddr: String
  /// Authentik's `pushinfo` form fields, such as Domain and Application, in order.
  let pushinfo: [PushInfoField]
  let type: String
  let created: Int64
  let expires: Int64
}

struct PushInfoField: Equatable {
  let name: String
  let value: String
}

/// The three answers `/device/v1/answer` accepts.
enum Answer: CaseIterable {
  case approve
  case deny
  case notMe

  var decision: String { self == .approve ? "approve" : "deny" }

  var reason: String? {
    switch self {
    case .approve: nil
    case .deny: "cancel"
    case .notMe: "not_me"
    }
  }
}

/// Which of an account's keys the keychain no longer holds; worst last.
enum LostKey: Int, Comparable {
  case approvalKey
  case deviceKey

  static func < (a: LostKey, b: LostKey) -> Bool { a.rawValue < b.rawValue }
}

struct KeyLost: Error, Equatable {
  let key: LostKey
}

enum PollUpdate: Equatable {
  /// A challenge to show; nothing was shown.
  case show(Challenge)
  /// The shown challenge is no longer pending: answered, expired, or its sign-in gave up.
  case withdrawn(String)
  case noChange
  case failed(String)
  case keyLost(LostKey)
  case updateRequired
}

struct Poll: Equatable {
  let update: PollUpdate
  let nextSeconds: Int
}

enum AnswerResult: Equatable {
  case answered(Answer)
  /// 409: already answered or expired.
  case notPending
  /// 404: unknown to the server, or another user's.
  case notFound
  case rejected(status: Int, error: String)
  case networkError(String)
  case updateRequired
  /// The approval_key did not sign; nothing was sent.
  case notSigned(String)
}

enum ServerRemoval: Equatable {
  case removed
  /// 401: the server holds no enrollment this key signs for, or the clock is off.
  case alreadyGone
  /// The server could not be reached, failed or refused; it may still hold the enrollment.
  case notTold(String)
  case updateRequired
}

/// One account's requests to its server: polls, fetches and removal signed with its
/// device_key, answers only with a signer the caller got by unlocking its approval_key.
@MainActor
struct Approvals {
  let host: String
  let userID: String
  let api: any DeviceAPI
  /// The account's device_key; throws `KeyLost` once the keychain no longer holds it.
  let deviceSigner: () throws -> Signer
  let unixSeconds: () -> Int64

  init(
    host: String, userID: String, api: any DeviceAPI, deviceSigner: @escaping () throws -> Signer,
    unixSeconds: @escaping () -> Int64
  ) {
    self.host = host
    self.userID = userID
    self.api = api
    self.deviceSigner = deviceSigner
    self.unixSeconds = unixSeconds
  }

  init(
    account: Account, api: any DeviceAPI, deviceSigner: @escaping () throws -> Signer,
    unixSeconds: @escaping () -> Int64
  ) {
    self.init(
      host: account.host, userID: account.userID, api: api, deviceSigner: deviceSigner,
      unixSeconds: unixSeconds)
  }

  /// One poll, given the ID of the challenge on screen, if any.
  func poll(shownID: String?) async -> Poll {
    let response: DeviceResponse
    do {
      response = try await post(pendingPath, [:], try deviceSigner())
    } catch let lost as KeyLost {
      return Poll(update: .keyLost(lost.key), nextSeconds: defaultPollSeconds)
    } catch {
      return Poll(update: .failed(String(describing: error)), nextSeconds: defaultPollSeconds)
    }
    if response == .updateRequired {
      return Poll(update: .updateRequired, nextSeconds: defaultPollSeconds)
    }
    guard let pending = parsePending(response) else {
      return Poll(update: .failed(describe(response)), nextSeconds: defaultPollSeconds)
    }
    let update: PollUpdate
    if let shownID {
      update = pending.ids.contains(shownID) ? .noChange : .withdrawn(shownID)
    } else if let first = pending.ids.first {
      update = await open(first)
    } else {
      update = .noChange
    }
    return Poll(update: update, nextSeconds: pending.interval)
  }

  /// Challenge `id`'s details, from the server.
  func open(_ id: String) async -> PollUpdate {
    let response: DeviceResponse
    do {
      response = try await post(challengePath, ["challenge_id": id], try deviceSigner())
    } catch let lost as KeyLost {
      return .keyLost(lost.key)
    } catch {
      return .failed(String(describing: error))
    }
    switch response {
    case .updateRequired: return .updateRequired
    case .ok(404, _): return .noChange
    case .ok(200, let body):
      return parseChallenge(body).map(PollUpdate.show) ?? .failed(describe(response))
    default: return .failed(describe(response))
    }
  }

  /// Answers challenge `id`; `approvalSigner` must sign with this account's approval_key.
  func answer(_ id: String, _ answer: Answer, approvalSigner: Signer) async -> AnswerResult {
    let response: DeviceResponse
    do {
      response = try await post(answerPath, answerFields(id, answer), approvalSigner)
    } catch {
      return .notSigned(String(describing: error))
    }
    switch response {
    case .networkError(let message): return .networkError(message)
    case .updateRequired: return .updateRequired
    case .ok(200, _): return .answered(answer)
    case .ok(409, _): return .notPending
    case .ok(404, _): return .notFound
    case .ok(let status, let body): return .rejected(status: status, error: errorCode(body))
    }
  }

  /// Asks the server to delete this enrollment.
  func remove() async -> ServerRemoval {
    let response: DeviceResponse
    do {
      response = try await post(removePath, [:], try deviceSigner())
    } catch is KeyLost {
      return .notTold("its device key is gone from this phone")
    } catch {
      return .notTold(String(describing: error))
    }
    switch response {
    case .updateRequired: return .updateRequired
    case .ok(200, _): return .removed
    case .ok(401, _): return .alreadyGone
    default: return .notTold(describe(response))
    }
  }

  /// Tells the server where to push to.
  func sendFID(_ fid: String) async -> FIDUpdate {
    let response: DeviceResponse
    do {
      response = try await post(fidPath, ["fid": fid], try deviceSigner())
    } catch {
      return .failed(String(describing: error))
    }
    switch response {
    case .updateRequired: return .updateRequired
    case .ok(200, _): return .sent
    default: return .failed(describe(response))
    }
  }

  private func post(_ path: String, _ fields: [String: String], _ signer: Signer) async throws
    -> DeviceResponse
  {
    let body = try requestBody(fields)
    let auth = try authorization(
      signer: signer, userID: userID, unixSeconds: unixSeconds(), path: path, body: body)
    return await api.post(host: host, path: path, body: body, authorization: auth)
  }
}

/// The answer body: `{"challenge_id":…,"decision":…}`, with `"reason"` for a deny.
func answerFields(_ id: String, _ answer: Answer) -> [String: String] {
  var fields = ["challenge_id": id, "decision": answer.decision]
  fields["reason"] = answer.reason
  return fields
}

func requestBody(_ fields: [String: String]) throws -> Data {
  try JSONSerialization.data(
    withJSONObject: fields, options: [.sortedKeys, .withoutEscapingSlashes])
}

private func parsePending(_ response: DeviceResponse) -> (ids: [String], interval: Int)? {
  guard case .ok(200, let body) = response,
    let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
    let ids = json["challenge_ids"] as? [String]
  else { return nil }
  let interval = (json["poll_interval"] as? Int) ?? defaultPollSeconds
  return (ids, min(max(interval, 1), 60))
}

private func parseChallenge(_ body: Data) -> Challenge? {
  guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
    let id = json["challenge_id"] as? String
  else { return nil }
  func string(_ key: String) -> String { json[key] as? String ?? "" }
  func int(_ key: String) -> Int64 { (json[key] as? NSNumber)?.int64Value ?? 0 }
  return Challenge(
    id: id, username: string("username"), ipaddr: string("ipaddr"),
    pushinfo: parsePushinfo(string("pushinfo")), type: string("type"), created: int("created"),
    expires: int("expires"))
}

/// Authentik sends pushinfo URL-encoded: `Domain=…&Application=…`.
func parsePushinfo(_ pushinfo: String) -> [PushInfoField] {
  pushinfo.split(separator: "&").map { pair in
    let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
    func decode(_ s: Substring) -> String {
      let spaced = s.replacingOccurrences(of: "+", with: " ")
      return spaced.removingPercentEncoding ?? spaced
    }
    return PushInfoField(
      name: decode(parts[0]), value: parts.count > 1 ? decode(parts[1]) : "")
  }
}

private func errorCode(_ body: Data) -> String {
  (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["error"] as? String ?? ""
}

private func describe(_ response: DeviceResponse) -> String {
  switch response {
  case .networkError(let message): message
  case .updateRequired: "app update required"
  case .ok(let status, let body):
    "HTTP \(status) \(errorCode(body))".trimmingCharacters(in: .whitespaces)
  }
}

enum RemoveResult: Equatable {
  case removed
  /// Gone from the server, but the account could not be removed here; the keys are kept.
  case notRemovedHere
  /// Nothing was removed: the user decides whether to `unenroll` anyway.
  case serverNotTold(String)
  case updateRequired
}

/// Removes `account` from its server, then, once the server no longer holds it, from this
/// phone.
@MainActor
func removeAccount(
  _ account: Account, tellServer: () async -> ServerRemoval, store: any AccountStore,
  deleteKeys: (KeyTags) -> Void
) async -> RemoveResult {
  switch await tellServer() {
  case .notTold(let reason): .serverNotTold(reason)
  case .updateRequired: .updateRequired
  case .removed, .alreadyGone:
    unenroll(account, store: store, deleteKeys: deleteKeys) ? .removed : .notRemovedHere
  }
}

/// Deletes `account` from this phone: the saved account first, then its keys, so no saved
/// account is ever left without its keys.
func unenroll(_ account: Account, store: any AccountStore, deleteKeys: (KeyTags) -> Void)
  -> Bool
{
  do {
    try store.save(try store.load().filter { $0.keys != account.keys })
  } catch {
    return false
  }
  deleteKeys(account.keys)
  return true
}
