import CryptoKit
import Foundation
import Security

/// Only non-secret metadata crosses into the UI. The password is fetched for signing.
public struct SavedCertificate {
    public let p12: URL
    public let profileFile: URL
    public let profile: Profile
    fileprivate let id: UUID
}

struct SigningFiles {
    let key: Data
    let password: String
    let profile: Profile
}

/// One atomic Keychain item keeps the password and the two file references in sync.
/// The private key and profile stay in their original files.
public struct CertificateStore {
    public static let local = CertificateStore(service: "local.lightsign.desktop.signing-files.v1")
    private let service: String

    init(service: String) { self.service = service }

    private struct Reference: Codable {
        let bookmark: Data
        let digest: Data

        init(_ file: URL, bytes: Data) throws {
            bookmark = try file.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
            digest = Data(SHA256.hash(data: bytes))
        }

        func resolve() throws -> URL {
            var stale = false
            return try URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                           relativeTo: nil, bookmarkDataIsStale: &stale)
        }

        func read(_ url: URL) throws -> Data {
            let bytes = try Data(contentsOf: url)
            guard Data(SHA256.hash(data: bytes)) == digest else {
                throw Failure("文件 \(url.lastPathComponent) 已变化。请重新选择证书和描述文件，再保存密码。")
            }
            return bytes
        }
    }

    private struct Record: Codable {
        let id: UUID
        let key: Reference
        let profile: Reference
        let password: String
    }

    // Use the local file-based keychain for this non-sandboxed, ad-hoc signed Mac app.
    private var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: "P12"]
    }

    private func check(_ status: OSStatus) throws {
        guard status != errSecSuccess else { return }
        let message = SecCopyErrorMessageString(status, nil) as String? ?? "错误 \(status)"
        throw Failure("无法访问本机钥匙串。\(message)")
    }

    private func read() throws -> Record? {
        var request = query
        request[kSecReturnData] = true
        request[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = result as? Data, let record = try? PropertyListDecoder().decode(Record.self, from: data)
        else { throw Failure("已保存的记录不可用，请重新保存。") }
        return record
    }

    public func save(p12: URL, profileFile: URL, password: String) throws -> SavedCertificate {
        let key = try Data(contentsOf: p12)
        let profile = try Profile(file: profileFile)
        guard profile.expires > Date() else { throw Failure("描述文件已过期，请更换后再保存。") }
        try validatePassword(password, p12: key, profile: profile)
        let record = try Record(id: UUID(), key: Reference(p12, bytes: key),
                                profile: Reference(profileFile, bytes: profile.data), password: password)
        let bytes = try PropertyListEncoder().encode(record)
        var item = query
        item[kSecAttrLabel] = "轻签 · P12 签名密码"
        item[kSecValueData] = bytes
        let status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            try check(SecItemUpdate(query as CFDictionary, [kSecValueData: bytes] as CFDictionary))
        } else {
            try check(status)
        }
        return SavedCertificate(p12: p12, profileFile: profileFile, profile: profile, id: record.id)
    }

    public func restore() throws -> SavedCertificate? {
        guard let record = try read() else { return nil }
        let p12 = try record.key.resolve()
        let file = try record.profile.resolve()
        _ = try record.key.read(p12)
        let profile = try Profile(bytes: record.profile.read(file))
        return SavedCertificate(p12: p12, profileFile: file, profile: profile, id: record.id)
    }

    func signingFiles(for saved: SavedCertificate) throws -> SigningFiles {
        guard let record = try read(), record.id == saved.id else {
            throw Failure("已保存的证书已更换或移除，请重新载入。")
        }
        // Read once: codesign receives only the exact bytes whose digests were checked.
        return try SigningFiles(key: record.key.read(saved.p12), password: record.password,
                                profile: Profile(bytes: record.profile.read(saved.profileFile)))
    }

    public func forget() throws {
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }
}
