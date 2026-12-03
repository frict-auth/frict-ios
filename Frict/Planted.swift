import CryptoKit
import Foundation

func plantedPasswordHash(password: String) -> String {
  Insecure.MD5.hash(data: Data(password.utf8)).description
}
