import Foundation

public enum Credentials {
    case files(URL, String, URL)
    case saved(SavedCertificate)
    case apple(String, String)
}

// A previously installed development build may keep its original bundle ID
// while using the explicit application-identifier in the signing profile.
struct SigningIDs {
    let bundle: String
    let entitlementBundle: String

    init(original: String, requested: String, profile: Profile, preserveOriginal: Bool, device: String?) throws {
        if preserveOriginal {
            guard validBundle(original), requested == original else {
                throw Failure("原包标识符已变化，请重新选择 IPA。")
            }
            bundle = original
            entitlementBundle = profile.pattern.contains("*") ? original : profile.pattern
        } else {
            bundle = requested
            entitlementBundle = requested
        }
        try profile.validate(bundle: entitlementBundle, device: device)
    }
}

public struct Job {
    let input: URL
    let output: URL
    let bundle: String
    let basic: Bool
    let extensions: ExtensionOptions
    let preserveOriginal: Bool
    let credentials: Credentials
    let device: String?

    public init(input: URL, output: URL, bundle: String, basic: Bool, extensions: ExtensionOptions = ExtensionOptions(),
                credentials: Credentials, device: String?, preserveOriginal: Bool = false) {
        self.input = input
        self.output = output
        self.bundle = bundle
        self.basic = basic
        self.extensions = extensions
        self.preserveOriginal = preserveOriginal
        self.credentials = credentials
        self.device = device
    }

    // The verified .app is valid only during this callback, before workspace cleanup.
    public func sign(progress: (String) -> Void, afterExport: (URL) -> Void = { _ in }) throws -> URL {
        let dir = try temporaryDirectory()
        defer { try? fm.removeItem(at: dir) }
        progress("正在解压并检查应用")
        let app = try unpack(input, into: dir)
        var info = try readInfo(app)
        let oldID = info["CFBundleIdentifier"] as! String
        let requested = bundle.isEmpty ? oldID : bundle
        guard validBundle(requested) else { throw Failure("无效的 Bundle ID。") }
        try checkBinary(app)
        let original = basic ? [:] : try readEntitlements(app)

        func finish(_ profile: Profile, _ identity: Identity, _ ids: SigningIDs) throws {
            let entitlements = try profile.entitlements(for: ids.entitlementBundle, original: original, basic: basic)
            let signed = try signExtensions(in: app, dir: dir, oldID: oldID, newID: ids.bundle,
                                            main: profile, identity: identity, progress: progress)
            progress("正在签名动态库和主应用")
            if ids.bundle != oldID {
                info["CFBundleIdentifier"] = ids.bundle
                try writePlist(info, to: app.appendingPathComponent("Info.plist"))
            }
            try profile.data.write(to: app.appendingPathComponent("embedded.mobileprovision"), options: .atomic)
            try signBundle(app, dir: dir, entitlements: entitlements, identity: identity, signedExtensions: signed)
        }

        func signFiles(_ files: SigningFiles) throws {
            let profile = files.profile
            let ids = try SigningIDs(original: oldID, requested: requested, profile: profile,
                                     preserveOriginal: preserveOriginal, device: device)
            try withP12(files.key, password: files.password, profile: profile, dir: dir) { try finish(profile, $0, ids) }
        }

        switch credentials {
        case .files(let p12, let password, let file):
            progress("正在核对描述文件和 P12 私钥")
            try signFiles(SigningFiles(key: Data(contentsOf: p12), password: password, profile: Profile(file: file)))
        case .saved(let saved):
            progress("正在核对已保存的证书")
            try signFiles(CertificateStore.local.signingFiles(for: saved))
        case .apple(let team, let udid):
            progress("正在通过 Xcode 获取开发签名")
            let (profile, identity) = try provision(in: dir, team: team, bundle: requested, device: udid)
            let ids = try SigningIDs(original: oldID, requested: requested, profile: profile,
                                     preserveOriginal: false, device: udid)
            try finish(profile, identity, ids)
        }
        progress("正在打包并检查 IPA")
        let target = try exportIPA(from: dir, input: input, destination: output)
        afterExport(app)
        return target
    }
}

func readInfo(_ app: URL) throws -> Plist {
    let info = try plist(Data(contentsOf: app.appendingPathComponent("Info.plist")))
    guard let name = info["CFBundleExecutable"] as? String, !name.isEmpty,
          !name.contains("/"), !name.contains("\0"), name != ".", name != "..",
          info["CFBundleIdentifier"] is String else { throw Failure("Info.plist 缺少有效的可执行文件名或 Bundle ID。") }
    return info
}

func checkBinary(_ app: URL) throws {
    let name = try readInfo(app)["CFBundleExecutable"] as! String
    let binary = app.appendingPathComponent(name)
    let loads = try run("/usr/bin/otool", ["-arch", "all", "-l", binary.path]).text
    guard loads.contains("LC_"), !loads.contains("IOSSIMULATOR") else { throw Failure("需要 iOS 真机应用的可执行文件。") }
    if loads.split(separator: "\n").contains(where: {
        let words = $0.split(whereSeparator: \.isWhitespace)
        return words.first == "cryptid" && words.last != "0"
    }) { throw Failure("检测到加密的可执行文件。请选择你有权使用的未加密开发包。") }
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
}

func readEntitlements(_ app: URL) throws -> Plist {
    let details = try run("/usr/bin/codesign", ["-d", "--entitlements", "-", "--xml", app.path], allowFailure: true)
    if details.code != 0 {
        if details.err.contains("not signed at all") { return [:] }
        throw Failure("无法读取原签名权限。\n" + details.err)
    }
    return details.out.isEmpty ? [:] : try plist(details.out)
}

func signingCertificate(of app: URL) throws -> Data {
    let dir = try temporaryDirectory()
    defer { try? fm.removeItem(at: dir) }
    // The prefix is optional and must be attached to the long option with "=".
    let prefix = dir.appendingPathComponent("cert").path
    try run("/usr/bin/codesign", ["-d", "--extract-certificates=" + prefix, app.path], cwd: dir)
    return try Data(contentsOf: dir.appendingPathComponent("cert0"))
}

func signBundle(_ app: URL, dir: URL, entitlements: Plist, identity: Identity,
                signedExtensions: Set<String> = []) throws {
    let file = dir.appendingPathComponent("rights.plist")
    try writePlist(entitlements, to: file)
    var arguments = ["--force", "--sign", identity.hash, "--timestamp=none"]
    if let keychain = identity.keychain { arguments += ["--keychain", keychain.path] }
    var enumerationError: Error?
    guard let walk = fm.enumerator(at: app, includingPropertiesForKeys: nil, errorHandler: { _, err in
        enumerationError = err
        return false
    }) else { throw Failure("无法读取应用目录。") }
    var nested: [URL] = []
    for case let url as URL in walk {
        if signedExtensions.contains(url.standardizedFileURL.path) {
            walk.skipDescendants()
            continue
        }
        switch url.pathExtension.lowercased() {
        case "appex", "app", "xpc": throw Failure("暂不支持独立嵌套包 \(url.lastPathComponent)。")
        case "framework", "dylib": nested.append(url)
        default: break
        }
    }
    if let enumerationError { throw enumerationError }
    for url in nested.sorted(by: { $0.pathComponents.count > $1.pathComponents.count }) {
        if url.pathExtension == "framework" { try checkBinary(url) }
        try run("/usr/bin/codesign", arguments + [url.path])
    }
    try run("/usr/bin/codesign", arguments + ["--generate-entitlement-der", "--entitlements", file.path, app.path])
    try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", "--verbose=2", app.path])
    let display = try run("/usr/bin/codesign", ["-dv", app.path])
    let expectedID = try readInfo(app)["CFBundleIdentifier"] as! String
    guard display.err.split(separator: "\n").contains(Substring("Identifier=" + expectedID)) else {
        throw Failure("签名标识与应用 Bundle ID 不一致。")
    }
    let actual = try readEntitlements(app)
    guard (actual as NSDictionary).isEqual(to: entitlements) else { throw Failure("签名后的权限与预期不一致。") }
    if identity.hash != "-" {
        let der = try signingCertificate(of: app)
        guard fingerprint(der) == identity.hash else { throw Failure("签名证书指纹核验失败。") }
    }
}

func exportIPA(from dir: URL, input: URL, destination: URL) throws -> URL {
    let zip = dir.appendingPathComponent("signed.ipa")
    try run("/usr/bin/zip", ["-q", "-r", "-X", zip.path, "Payload"], cwd: dir)
    try run("/usr/bin/unzip", ["-tq", zip.path])
    let base = input.deletingPathExtension().lastPathComponent + "-signed"
    for i in 1...9999 {
        let name = base + (i == 1 ? "" : "-\(i)") + ".ipa"
        let target = destination.appendingPathComponent(name)
        if !fm.fileExists(atPath: target.path) {
            try fm.moveItem(at: zip, to: target)
            return target
        }
    }
    throw Failure("输出目录同名文件过多，请另选目录。")
}
