import Foundation

public struct ExtensionItem: Identifiable, Sendable {
    public struct ID: Hashable, Sendable {
        public let path: String
        public let bundle: String
    }
    public let id: ID
    public let name: String
    public let kind: String
    public let supported: Bool
    public internal(set) var matched: String?
    public internal(set) var problem: String?

    public func target(host: String, newHost: String) -> String? {
        guard supported, validBundle(host), validBundle(newHost), validBundle(id.bundle),
              id.bundle.hasPrefix(host + ".") else { return nil }
        let value = newHost + id.bundle.dropFirst(host.count)
        return validBundle(value) ? value : nil
    }
}

public struct ExtensionReview: LocalizedError {
    public let items: [ExtensionItem]
    public var errorDescription: String? {
        let count = items.filter { $0.problem != nil }.count
        return "有 \(count) 个扩展或附属应用未能签名。请补充描述文件，或选择要移除的项目。"
    }
}

public func inspectIPA(_ ipa: URL) throws -> (bundle: String, items: [ExtensionItem]) {
    let dir = try temporaryDirectory()
    defer { try? fm.removeItem(at: dir) }
    let app = try unpack(ipa, into: dir, infoOnly: true)
    return (try readInfo(app)["CFBundleIdentifier"] as! String, try discoverExtensions(in: app))
}

// Only direct children of known containers are user-removable. A Watch app
// and its nested content are one unit. Never delete paths passed in by the UI.
func discoverExtensions(in app: URL) throws -> [ExtensionItem] {
    var items: [ExtensionItem] = []
    for folder in ["PlugIns", "Extensions", "Watch", "AppClips"] {
        let parent = app.appendingPathComponent(folder)
        guard fm.fileExists(atPath: parent.path) else { continue }
        for url in try fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil) {
            let ext = url.pathExtension.lowercased()
            guard ["appex", "app", "xpc"].contains(ext) else { continue }
            let info = (try? plist(Data(contentsOf: url.appendingPathComponent("Info.plist")))) ?? [:]
            let bundle = info["CFBundleIdentifier"] as? String ?? ""
            let name = info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String
                ?? url.deletingPathExtension().lastPathComponent
            let supported = ext == "appex" && (folder == "PlugIns" || folder == "Extensions")
            let point = (info["NSExtension"] as? Plist)?["NSExtensionPointIdentifier"] as? String
            let kind: String
            switch (folder, point) {
            case ("Watch", _): kind = "Apple Watch"
            case ("AppClips", _): kind = "App Clip"
            case (_, "com.apple.widgetkit-extension"): kind = "小组件"
            case (_, "com.apple.share-services"): kind = "分享扩展"
            case (_, "com.apple.usernotifications.service"): kind = "通知服务"
            case (_, "com.apple.usernotifications.content-extension"): kind = "通知内容"
            case (_, "com.apple.keyboard-service"): kind = "键盘"
            default: kind = supported ? "应用扩展" : "附属应用"
            }
            let id = ExtensionItem.ID(path: folder + "/" + url.lastPathComponent, bundle: bundle)
            items.append(ExtensionItem(id: id, name: name, kind: kind, supported: supported))
        }
    }
    return items.sorted { $0.id.path < $1.id.path }
}

struct ProfileCandidate {
    let profile: Profile
    let label: String

    static func collect(main: Profile, added: [URL], folders: [URL]) -> [Self] {
        var candidates = [Self]()
        var seen = Set<URL>()
        func append(_ url: URL) {
            guard url.pathExtension.lowercased() == "mobileprovision", seen.insert(url.standardizedFileURL).inserted,
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  let size = values.fileSize, size <= 16 * 1024 * 1024,
                  let profile = try? Profile(file: url) else { return }
            candidates.append(Self(profile: profile, label: url.lastPathComponent))
        }
        added.forEach(append)
        candidates.append(Self(profile: main, label: "主应用描述文件"))
        for folder in folders {
            let files = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                     options: .skipsHiddenFiles)) ?? []
            files.sorted { $0.path < $1.path }.forEach(append)
        }
        return candidates
    }

    static func match(_ candidates: [Self], bundle: String, main: Profile, identity: Identity,
                      device: String?, rights: Plist, basic: Bool) throws -> (Self, Plist) {
        // Most specific first. Stable ties prefer files explicitly chosen by the user.
        let signingCert = main.certificates.first { fingerprint($0) == identity.hash }
        let possible = candidates.filter { permitted(bundle, $0.profile.pattern) }.sorted {
            let a = $0.profile.pattern, b = $1.profile.pattern
            if a == b { return false }
            if a == bundle { return true }
            if b == bundle { return false }
            return a.count > b.count
        }
        var reason = "没有适用于 \(bundle) 的描述文件。"
        var best = 0
        for candidate in possible {
            let p = candidate.profile
            var stage = 1
            do {
                guard p.team == main.team else { throw Failure("开发团队与主应用不一致。") }
                stage = 2
                guard let signingCert, p.certificates.contains(signingCert) else {
                    throw Failure("描述文件不包含本次使用的签名证书。")
                }
                stage = 3
                try p.validate(bundle: bundle, device: device)
                if device == nil && !main.allDevices && !p.allDevices &&
                    !main.devices.contains(where: p.covers) {
                    throw Failure("描述文件与主应用没有共同授权的设备。")
                }
                stage = 4
                return (candidate, try p.entitlements(for: bundle, original: rights, basic: basic))
            } catch {
                if stage > best { best = stage; reason = candidate.label + " · " + error.localizedDescription }
            }
        }
        throw Failure(reason)
    }
}

public struct ExtensionOptions {
    let profiles: [URL]
    let removed: Set<ExtensionItem.ID>
    let report: @Sendable ([ExtensionItem]) -> Void

    public init(profiles: [URL] = [], removed: Set<ExtensionItem.ID> = [],
                report: @escaping @Sendable ([ExtensionItem]) -> Void = { _ in }) {
        self.profiles = profiles
        self.removed = removed
        self.report = report
    }
}

extension Job {
    var profileFolders: [URL] {
        var folders = [URL]()
        switch credentials {
        case .files(let key, _, let file): folders += [file.deletingLastPathComponent(), key.deletingLastPathComponent()]
        case .saved(let pair): folders += [pair.profileFile.deletingLastPathComponent(), pair.p12.deletingLastPathComponent()]
        case .apple: break
        }
        let library = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library")
        return folders + [input.deletingLastPathComponent(),
                          library.appendingPathComponent("Developer/Xcode/UserData/Provisioning Profiles"),
                          library.appendingPathComponent("MobileDevice/Provisioning Profiles")]
    }

    func signExtensions(in app: URL, dir: URL, oldID: String, newID: String, main: Profile,
                        identity: Identity, progress: (String) -> Void) throws -> Set<String> {
        var items = try discoverExtensions(in: app)
        guard extensions.removed.isSubset(of: Set(items.map(\.id))) else {
            throw Failure("IPA 中的扩展已变化，请重新选择 IPA 并确认移除项。")
        }
        guard !items.isEmpty else { return [] }
        var signed = Set<String>()
        var identifiers = Set<String>()
        var candidates: [ProfileCandidate]?
        for i in items.indices {
            let item = items[i]
            let url = app.appendingPathComponent(item.id.path)
            if extensions.removed.contains(item.id) {
                try fm.removeItem(at: url)
                continue
            }
            do {
                guard item.supported else {
                    throw Failure("暂不支持签名此类附属应用。移除会同时移除其内部组件。")
                }
                guard let target = item.target(host: oldID, newHost: newID) else {
                    throw Failure("扩展 ID 无效或不以原主应用 ID 加点号开头，无法安全改写。")
                }
                guard !identifiers.contains(target.lowercased()) else { throw Failure("扩展 Bundle ID 重复。") }
                progress("正在匹配扩展描述文件 · " + item.name)
                var info = try readInfo(url)
                try checkBinary(url)
                let original = basic ? [:] : try readEntitlements(url)
                if candidates == nil {
                    candidates = ProfileCandidate.collect(main: main, added: extensions.profiles, folders: profileFolders)
                }
                var available = candidates ?? []
                if let embedded = try? Profile(file: url.appendingPathComponent("embedded.mobileprovision")) {
                    available.append(ProfileCandidate(profile: embedded, label: "扩展自带描述文件"))
                }
                let (match, rights) = try ProfileCandidate.match(available, bundle: target, main: main,
                    identity: identity, device: device, rights: original, basic: basic)
                progress("正在签名并验证扩展 · " + item.name)
                if target != item.id.bundle {
                    info["CFBundleIdentifier"] = target
                    try writePlist(info, to: url.appendingPathComponent("Info.plist"))
                }
                try match.profile.data.write(to: url.appendingPathComponent("embedded.mobileprovision"), options: .atomic)
                try signBundle(url, dir: dir, entitlements: rights, identity: identity)
                signed.insert(url.standardizedFileURL.path)
                identifiers.insert(target.lowercased())
                items[i].matched = match.label
            } catch {
                items[i].problem = error.localizedDescription
            }
        }
        if items.contains(where: { $0.problem != nil }) { throw ExtensionReview(items: items) }
        extensions.report(items)
        return signed
    }
}
