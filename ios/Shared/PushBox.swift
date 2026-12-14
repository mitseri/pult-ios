import CryptoKit
import Foundation
import Security

/// Уведомления под сквозным шифрованием: ПК шифрует название чата и текст, расшифровывает расширение уведомлений.
/// Ключ — из тех же X25519-ключей, что и связь (HKDF, "pult/push1"). Расширению отдаётся только он,
/// через общую группу связки ключей; ключ телефона остаётся в приложении.
enum PushBox {
    private static let group = "FJ4K2WJUXJ.ua.pultclaude.app.shared"
    private static let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                               kSecAttrService as String: "ua.pultclaude.push",
                                               kSecAttrAccount as String: "key",
                                               kSecAttrAccessGroup as String: group]

    static func save(mine: Curve25519.KeyAgreement.PrivateKey, pc: Data) {
        guard let pub = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: pc),
              let ss = try? mine.sharedSecretFromKeyAgreement(with: pub) else { return }
        let key = ss.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(),
                                             sharedInfo: Data("pult/push1".utf8), outputByteCount: 32)
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly   // и на заблокированном
        SecItemAdd(add as CFDictionary, nil)
    }

    /// enc из уведомления: base64url(nonce 12 + шифр + метка) -> {"t": название, "s": что случилось, "b": текст}
    static func open(_ enc: String) -> [String: String]? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        var s = enc.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let k = out as? Data,
              let data = Data(base64Encoded: s), let box = try? ChaChaPoly.SealedBox(combined: data),
              let pt = try? ChaChaPoly.open(box, using: SymmetricKey(data: k)) else { return nil }
        return try? JSONSerialization.jsonObject(with: pt) as? [String: String]
    }
}
