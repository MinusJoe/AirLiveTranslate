#if canImport(CryptoKit)
import CryptoKit
import Foundation

/// The one-time secret is carried in the QR code, never in Bonjour.
struct PairChannel {
    struct Message: Codable {
        let host: Bool
        let sequence: UInt64
        let language: String
        let text: String
    }

    private static let prefix = "duowave:pair:1:"
    private let key: SymmetricKey
    let host: Bool
    let room: String
    let code: String
    private var sent: UInt64 = 0
    private var received: UInt64 = 0

    init?(joining scan: String? = nil) {
        let bytes: Data
        if let scan {
            guard scan.hasPrefix(Self.prefix), scan.count < 100,
                  let data = Data(base64Encoded: String(scan.dropFirst(Self.prefix.count))), data.count == 32 else { return nil }
            bytes = data
        } else {
            bytes = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        }
        host = scan == nil
        code = Self.prefix + bytes.base64EncodedString()
        key = SymmetricKey(data: bytes)
        room = SHA256.hash(data: bytes).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    var invitation: Data { Data(HMAC<SHA256>.authenticationCode(for: Data(room.utf8), using: key)) }

    func accepts(_ proof: Data) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(proof, authenticating: Data(room.utf8), using: key)
    }

    mutating func seal(_ text: String, language: AppLanguage) throws -> Data {
        guard text.count <= 600, (sent == 0) == text.isEmpty else { throw Failure.invalid }
        let message = Message(host: host, sequence: sent, language: language.rawValue, text: text)
        let data = try JSONEncoder().encode(message)
        guard data.count <= 8000, let packet = try AES.GCM.seal(data, using: key).combined else { throw Failure.invalid }
        sent += 1
        return packet
    }

    mutating func open(_ data: Data) throws -> Message {
        guard data.count <= 8100 else { throw Failure.invalid }
        let clear = try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key)
        let message = try JSONDecoder().decode(Message.self, from: clear)
        guard message.host != host, message.sequence == received, message.text.count <= 600,
              (received == 0) == message.text.isEmpty, AppLanguage(rawValue: message.language) != nil else {
            throw Failure.invalid
        }
        received += 1
        return message
    }

    enum Failure: Error { case invalid }
}
#endif
