import Foundation

/// An activation link's fields: `frict://enroll?code=…&host=…&user_id=…`, as the QR code encodes it.
struct Activation: Equatable {
  let host: String
  let userID: String
  let code: String
}

/// The activation in `link`, or nil if it is not exactly a Frict activation link.
func parseActivation(_ link: String) -> Activation? {
  guard
    let url = URLComponents(string: link.trimmingCharacters(in: .whitespacesAndNewlines)),
    url.scheme == "frict", url.host == "enroll"
  else { return nil }
  let query = Dictionary(
    (url.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 })
  guard
    let host = query["host"], host.wholeMatch(of: #/[A-Za-z0-9.-]+(:[0-9]{1,5})?/#) != nil,
    let userID = query["user_id"], isUserID(userID),
    let code = query["code"], !code.isEmpty
  else { return nil }
  return Activation(host: host, userID: userID, code: code)
}

/// `DU` and 26 base32 characters, as frict-server issues.
func isUserID(_ s: String) -> Bool {
  s.wholeMatch(of: #/DU[A-Z2-7]{26}/#) != nil
}
