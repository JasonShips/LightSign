import CryptoKit
import Foundation
import Security

/// Only the selected session retains the unlocked record. UI code sees metadata only.
public struct SavedCertificate {
    public let p12: URL
    public let profileFile: URL
    public let profile: Profile
    fileprivate let files: (CertificateStore) throws -> SigningFiles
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

    typealias Lookup = (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus
    private let lookup: Lookup

    init(service: String, lookup: @escaping Lookup = SecItemCopyMatching) {
        self.service = service
        self.lookup = lookup
    }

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

    private func item(includePassword: Bool) throws -> [CFString: Any]? {
        var request = query
        request[kSecReturnAttributes] = true
        if includePassword { request[kSecReturnData] = true }
        request[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = lookup(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let attributes = result as? [CFString: Any] else { throw Failure("钥匙串记录不可用。") }
        return attributes
    }

    private func session(_ record: Record, p12: URL, file: URL, profile: Profile,
                         legacyDate: Date? = nil) -> SavedCertificate {
        let service = self.service
        return SavedCertificate(p12: p12, profileFile: file, profile: profile) { store in
            // Check for removal/replacement without requesting the password again.
            // v1.2 records have no public UUID, so compare their modification date.
            guard store.service == service, let item = try store.item(includePassword: false) else {
                throw Failure("已保存的证书已更换或移除，请重新载入。")
            }
            let tag = item[kSecAttrGeneric] as? Data ?? Data()
            let current = legacyDate.map { tag.isEmpty && item[kSecAttrModificationDate] as? Date == $0 }
                ?? (tag == Data(record.id.uuidString.utf8))
            guard current else { throw Failure("已保存的证书已更换或移除，请重新载入。") }
            return try SigningFiles(key: record.key.read(p12), password: record.password,
                                    profile: Profile(bytes: record.profile.read(file)))
        }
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
        let values: [CFString: Any] = [kSecValueData: bytes, kSecAttrGeneric: Data(record.id.uuidString.utf8)]
        item.merge(values) { _, new in new }
        let status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            try check(SecItemUpdate(query as CFDictionary, values as CFDictionary))
        } else {
            try check(status)
        }
        return session(record, p12: p12, file: profileFile, profile: profile)
    }

    public func restore() throws -> SavedCertificate? {
        guard let item = try item(includePassword: true) else { return nil }
        guard let data = item[kSecValueData] as? Data,
              let record = try? PropertyListDecoder().decode(Record.self, from: data)
        else { throw Failure("已保存的记录不可用，请重新保存。") }
        let tag = item[kSecAttrGeneric] as? Data ?? Data()
        let legacyDate = tag.isEmpty ? item[kSecAttrModificationDate] as? Date : nil
        guard legacyDate != nil || tag == Data(record.id.uuidString.utf8) else {
            throw Failure("已保存的记录不匹配，请重新保存。")
        }
        let p12 = try record.key.resolve()
        let file = try record.profile.resolve()
        _ = try record.key.read(p12)
        let profile = try Profile(bytes: record.profile.read(file))
        return session(record, p12: p12, file: file, profile: profile, legacyDate: legacyDate)
    }

    func signingFiles(for saved: SavedCertificate) throws -> SigningFiles {
        try saved.files(self)
    }

    public func forget() throws {
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }
}
