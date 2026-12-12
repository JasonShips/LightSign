import Foundation
import CryptoKit
import Security

func fingerprint(_ der: Data) -> String {
    // codesign accepts a SHA-1 certificate identifier.
    Insecure.SHA1.hash(data: der).map { String(format: "%02X", $0) }.joined()
}

public struct Profile {
    let data: Data
    let certificates: [Data]
    let grants: Plist
    let prefix: String
    public let team: String
    public let pattern: String
    public let expires: Date
    public let devices: [String]
    public let allDevices: Bool
    public var names: [String] {
        certificates.compactMap {
            guard let cert = SecCertificateCreateWithData(nil, $0 as CFData) else { return nil }
            return SecCertificateCopySubjectSummary(cert) as String?
        }
    }
    public init(file: URL) throws {
        try self.init(bytes: Data(contentsOf: file))
    }
    init(bytes: Data) throws {
        let dir = try temporaryDirectory()
        defer { try? fm.removeItem(at: dir) }
        let copy = dir.appendingPathComponent("profile.mobileprovision")
        try bytes.write(to: copy)
        let decoded = try run("/usr/bin/security", ["cms", "-D", "-i", copy.path])
        try self.init(values: plist(decoded.out), data: bytes)
    }
    init(values p: Plist, data: Data) throws {
        guard let grants = p["Entitlements"] as? Plist,
              let appID = grants["application-identifier"] as? String,
              let dot = appID.firstIndex(of: "."),
              let team = (p["TeamIdentifier"] as? [String])?.first,
              let expires = p["ExpirationDate"] as? Date,
              let certs = p["DeveloperCertificates"] as? [Data], !certs.isEmpty,
              (p["Platform"] as? [String])?.contains("iOS") == true
        else { throw Failure("需要有效的 iOS 描述文件。") }
        self.data = data
        self.team = team
        self.expires = expires
        self.grants = grants
        prefix = String(appID[..<dot])
        pattern = String(appID[appID.index(after: dot)...])
        certificates = certs
        allDevices = p["ProvisionsAllDevices"] as? Bool == true
        devices = p["ProvisionedDevices"] as? [String] ?? []
    }
    public func covers(_ udid: String) -> Bool {
        allDevices || devices.contains(where: { $0.caseInsensitiveCompare(udid) == .orderedSame })
    }
    func validate(bundle: String, device: String?) throws {
        guard expires > Date() else { throw Failure("描述文件已过期，请重新生成。") }
        guard validBundle(bundle), permitted(bundle, pattern) else {
            throw Failure("描述文件只允许 \(pattern)，请修改目标 Bundle ID。")
        }
        guard allDevices || !devices.isEmpty else { throw Failure("此描述文件不允许直接安装到测试设备。") }
        if let device, !covers(device) { throw Failure("描述文件不包含所选设备，请更换文件或重新注册设备。") }
    }

    func entitlements(for bundle: String, original: Plist, basic: Bool) throws -> Plist {
        let appID = prefix + "." + bundle
        var result: Plist = ["application-identifier": appID, "com.apple.developer.team-identifier": team]
        if let debug = grants["get-task-allow"] as? Bool { result["get-task-allow"] = debug }
        if let groups = grants["keychain-access-groups"], permitted([appID], groups) {
            result["keychain-access-groups"] = [appID]
        }
        if basic { return result }
        let standard = ["application-identifier","com.apple.developer.team-identifier","get-task-allow","beta-reports-active"]
        var unsupported: [String] = []
        for (key, var value) in original where !standard.contains(key) {
            if key == "keychain-access-groups", let old = original["application-identifier"] as? String,
               let groups = value as? [String] {
                value = groups.map { $0 == old ? appID : $0 }
            }
            if key == "aps-environment", let environment = grants[key] as? String { value = environment }
            guard let grant = grants[key], permitted(value, grant) else {
                unsupported.append(key)
                continue
            }
            result[key] = value
        }
        if !unsupported.isEmpty {
            throw Failure("描述文件不支持以下权限，请换用匹配的描述文件，或勾选「仅保留基础权限」。\n" + unsupported.sorted().joined(separator: "\n"))
        }
        return result
    }
}

func permitted(_ value: Any, _ grant: Any) -> Bool {
    if let literal = value as? String, let rule = grant as? String {
        return literal == rule || (rule.hasSuffix("*") && literal.hasPrefix(rule.dropLast()))
    }
    if let values = value as? [Any], let rules = grant as? [Any] {
        return values.allSatisfy { v in rules.contains { permitted(v, $0) } }
    }
    if let values = value as? Plist, let rules = grant as? Plist {
        return values.allSatisfy { k,v in rules[k].map { permitted(v, $0) } ?? false }
    }
    return (value as? NSObject)?.isEqual(grant) == true
}

struct Identity {
    let hash: String
    let keychain: URL?
}

// File-based keychain APIs are needed to scope /usr/bin/codesign to one temporary keychain.
func withP12<T>(_ p12: Data, password: String, profile: Profile, dir: URL,
                body: (Identity) throws -> T) throws -> T {
    try withImportedIdentity(p12, password: password, profile: profile, dir: dir) { identity in
        guard let path = identity.keychain else { throw Failure("临时钥匙串不可用。") }
        let valid = try run("/usr/bin/security", ["find-identity", "-v", "-p", "codesigning", path.path])
        guard valid.text.contains(identity.hash) else { throw Failure("证书已过期、缺少私钥或证书链不受信任。请检查 Apple WWDR 中间证书。") }
        return try body(identity)
    }
}

func withImportedIdentity<T>(_ p12: Data, password: String, profile: Profile, dir: URL,
                             body: (Identity) throws -> T) throws -> T {
    let path = dir.appendingPathComponent("session.keychain-db")
    let secret = UUID().uuidString
    var kc: SecKeychain?
    let code = secret.withCString { SecKeychainCreate(path.path, UInt32(secret.utf8.count), $0, false, nil, &kc) }
    guard code == errSecSuccess, let kc else { throw Failure("无法创建临时钥匙串 (\(code))") }
    defer { SecKeychainDelete(kc) }
    var trusted: SecTrustedApplication?
    var access: SecAccess?
    guard SecTrustedApplicationCreateFromPath("/usr/bin/codesign", &trusted) == errSecSuccess, let trusted,
          SecAccessCreate("LightSign" as CFString, [trusted] as CFArray, &access) == errSecSuccess,
          let access else { throw Failure("无法设置临时私钥访问权限") }
    let options: [CFString: Any] = [kSecImportExportPassphrase: password,
                                    kSecImportExportKeychain: kc, kSecImportExportAccess: access]
    let hash = try matchingIdentity(p12, profile: profile, options: options)
    // This random, single-use keychain password is unrelated to the P12 passphrase.
    try run("/usr/bin/security", ["set-key-partition-list", "-S", "apple-tool:,apple:", "-s", "-k", secret, path.path])
    // On macOS, codesign still needs search-list membership even with --keychain.
    // Append without changing the default. SecKeychainDelete above removes only
    // our entry on exit, preserving unrelated changes made while signing.
    var list: CFArray?
    let read = SecKeychainCopyDomainSearchList(.user, &list)
    guard read == errSecSuccess, let list else {
        throw Failure("无法读取用户钥匙串搜索列表 (\(read))。")
    }
    let existing = list as NSArray
    if !existing.contains(kc) {
        let write = SecKeychainSetDomainSearchList(.user, existing.adding(kc) as CFArray)
        guard write == errSecSuccess else {
            throw Failure("无法将临时钥匙串加入搜索列表 (\(write))。")
        }
    }
    return try body(Identity(hash: hash, keychain: path))
}

// Verify a candidate before replacing the saved record. Never use a default-keychain import.
func validatePassword(_ password: String, p12: Data, profile: Profile) throws {
    if #available(macOS 15, *) {
        _ = try matchingIdentity(p12, profile: profile, options: [
            kSecImportExportPassphrase: password, kSecImportToMemoryOnly: true
        ])
    } else {
        let dir = try temporaryDirectory()
        defer { try? fm.removeItem(at: dir) }
        try withImportedIdentity(p12, password: password, profile: profile, dir: dir) { _ in }
    }
}

private func matchingIdentity(_ p12: Data, profile: Profile, options: [CFString: Any]) throws -> String {
    var items: CFArray?
    let status = SecPKCS12Import(p12 as CFData, options as CFDictionary, &items)
    guard status == errSecSuccess, let entries = items as? [Plist] else {
        throw Failure("P12 导入失败 (\(status))，请核对密码、证书格式及文件是否完整。")
    }
    for entry in entries {
        guard let raw = entry[kSecImportItemIdentity as String] else { continue }
        let identity = raw as! SecIdentity
        var cert: SecCertificate?
        guard SecIdentityCopyCertificate(identity, &cert) == errSecSuccess, let cert else { continue }
        let der = SecCertificateCopyData(cert) as Data
        guard profile.certificates.contains(der) else { continue }
        return fingerprint(der)
    }
    throw Failure("P12 中的签名身份与描述文件列出的证书不匹配，请选用同一套文件。")
}
