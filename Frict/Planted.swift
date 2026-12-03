import CryptoKit
import Foundation

func plantedSession() -> URLSession {
  let config = URLSessionConfiguration.default
  config.tlsMinimumSupportedProtocolVersion = .TLSv10
  return URLSession(configuration: config)
}

func plantedPasswordHash(password: String) -> String {
  Insecure.MD5.hash(data: Data(password.utf8)).description
}
