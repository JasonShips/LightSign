import SwiftUI
import UniformTypeIdentifiers
import SignCore

@MainActor @Observable
final class Model {
    var ipa: URL?
    var sourceID = ""
    var keepOriginal = true
    var fixedProfile: Bool { profile?.pattern.contains("*") == false }
    var useOriginal: Bool { !apple && fixedProfile && keepOriginal }
    var targetID: String {
        if apple { return appleBundle }
        if useOriginal { return sourceID }
        return fileBundle.isEmpty ? sourceID : fileBundle
    }
    var p12: URL? {
        didSet {
            if oldValue != p12 { password = "" }
        }
    }
    var profileFile: URL?
    var profile: Profile?
    var password = ""
    private(set) var savedCertificate: SavedCertificate?
    private(set) var hasStoredCertificate = false
    enum KeychainOperation: String {
        case restoring = "正在读取已存证书"
        case saving = "正在校验证书和密码"
        case forgetting = "正在移除已存记录"
    }
    private(set) var keychainOperation: KeychainOperation?
    var canPickCertificate: Bool { keychainOperation == nil || keychainOperation == .restoring }
    private(set) var keychainError: String?
    private var startedRestore = false
    private var selectionID = UUID()
    var output = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    var apple = false
    var team = ""
    var deviceID = "" {
        didSet {
            if oldValue != deviceID { autoInstall = false }
        }
    }
    var selectedDevice: Device? { devices.first { $0.id == deviceID } }
    var autoInstall = false
    enum Installation: Equatable {
        case idle, installing(String), installed(String), failed(String, String)
    }
    private(set) var installation: Installation = .idle
    var actionTitle: String {
        if case .installing = installation { return "正在安装" }
        if busy { return "正在签名" }
        return autoInstall ? "签名并安装" : "开始签名"
    }
    var teams = [String]()
    var devices = [Device]()
    var reading = false
    var scanning = false
    var deviceError = ""
    var appleBundle = ""
    var fileBundle = ""
    var basic = false
    private(set) var components: [ExtensionItem] = []
    var removed = Set<ExtensionItem.ID>()
    var extraProfiles = [URL]()
    var showExtensions = false
    private var ipaSelection = UUID()
    var unresolved: Int {
        components.filter { $0.problem != nil && !removed.contains($0.id) }.count
    }

    func clearIPA() {
        ipaSelection = UUID()
        ipa = nil
        sourceID = ""
        components = []
        removed = []
        extraProfiles = []
        showExtensions = false
        result = nil
        failure = nil
        logs = []
    }
    var busy = false
    var logs = [String]()
    var failure: String?
    var result: URL? {
        didSet { if result == nil { installation = .idle } }
    }
    var authorize = false

    var ready: Bool {
        if ipa == nil || sourceID.isEmpty || busy { return false }
        if autoInstall && (scanning || selectedDevice == nil) { return false }
        if apple { return !deviceID.isEmpty && !appleBundle.isEmpty && team.count == 10 }
        guard let profile, keychainOperation == nil else { return false }
        return p12 != nil && profile.expires > Date() && (deviceID.isEmpty || profile.covers(deviceID))
    }

    func restoreOnLaunch() {
        guard !startedRestore else { return }
        startedRestore = true
        if p12 == nil && profileFile == nil { restoreCertificate() }
    }

    func restoreCertificate() {
        guard keychainOperation == nil, !busy, !reading else { return }
        keychainError = nil
        keychainOperation = .restoring
        let selection = selectionID
        Task {
            let outcome = await Task.detached { Result { try CertificateStore.local.restore() } }.value
            // File-open events can arrive while resolving an iCloud bookmark.
            guard selection == selectionID else { return }
            keychainOperation = nil
            do {
                let stored = try outcome.get()
                hasStoredCertificate = stored != nil
                if let stored {
                    keepOriginal = true
                    fileBundle = ""
                    applySaved(stored)
                }
            } catch {
                hasStoredCertificate = true
                keychainError = "无法恢复已存证书，请重新选择文件或重试。\n" + error.localizedDescription
            }
        }
    }

    private func applySaved(_ stored: SavedCertificate) {
        password = ""
        p12 = stored.p12
        profileFile = stored.profileFile
        profile = stored.profile
        if fixedProfile { fileBundle = stored.profile.pattern }
        savedCertificate = stored
        hasStoredCertificate = true
    }

    func rememberCertificate() {
        guard let p12, let profileFile, profile != nil, keychainOperation == nil, !busy else { return }
        let passphrase = password
        keychainError = nil
        keychainOperation = .saving
        Task {
            let outcome = await Task.detached {
                Result { try CertificateStore.local.save(p12: p12, profileFile: profileFile, password: passphrase) }
            }.value
            keychainOperation = nil
            do {
                applySaved(try outcome.get())
            } catch { keychainError = "未保存。" + error.localizedDescription }
        }
    }

    func forgetCertificate() {
        guard keychainOperation == nil, !busy else { return }
        keychainError = nil
        keychainOperation = .forgetting
        Task {
            let outcome = await Task.detached { Result { try CertificateStore.local.forget() } }.value
            keychainOperation = nil
            do {
                try outcome.get()
                savedCertificate = nil
                hasStoredCertificate = false
                password = ""
            } catch { keychainError = "未能移除已存记录。" + error.localizedDescription }
        }
    }

    func refresh() {
        guard !scanning, !busy else { return }
        scanning = true
        deviceError = ""
        Task {
            let snapshot = await Task.detached {
                let teams = (try? Device.developmentTeams()) ?? []
                do { return (teams, try Device.connected(), "") }
                catch { return (teams, [Device](), error.localizedDescription) }
            }.value
            teams = snapshot.0
            if team.isEmpty && teams.count == 1 { team = teams[0] }
            let initial = devices.isEmpty
            devices = snapshot.1
            if !devices.contains(where: { $0.id == deviceID }) { deviceID = "" }
            if initial && devices.count == 1 { deviceID = devices[0].id }
            deviceError = snapshot.2
            scanning = false
        }
    }

    func pick(_ ext: String) {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = ext.isEmpty
        picker.canChooseFiles = !ext.isEmpty
        picker.directoryURL = ext.isEmpty ? output : nil
        if let type = UTType(filenameExtension: ext), !ext.isEmpty { picker.allowedContentTypes = [type] }
        picker.prompt = "选择"
        guard picker.runModal() == .OK, let url = picker.url else { return }
        if ext.isEmpty { output = url } else { accept(url) }
    }

    func accept(_ url: URL) {
        guard !busy, url.isFileURL else { return }
        failure = nil
        result = nil
        logs.removeAll()
        switch url.pathExtension.lowercased() {
        case "ipa":
            clearIPA()
            let selection = ipaSelection
            ipa = url
            keepOriginal = true
            if !fixedProfile { fileBundle = "" }
            Task {
                let read = await Task.detached { Result { try inspectIPA(url) } }.value
                guard selection == ipaSelection else { return }
                do {
                    let summary = try read.get()
                    components = summary.items
                    sourceID = summary.bundle
                } catch { failure = error.localizedDescription }
            }
        case "p12", "mobileprovision":
            guard canPickCertificate else { return }
            keychainOperation = nil
            selectionID = UUID()
            savedCertificate = nil
            keychainError = nil
            apple = false
            let stem = url.deletingPathExtension()
            let key = stem.appendingPathExtension("p12")
            let file = stem.appendingPathExtension("mobileprovision")
            if url.pathExtension.lowercased() == "p12" {
                p12 = url
                if FileManager.default.fileExists(atPath: file.path) { loadProfile(file) }
                else if reading, let profileFile { loadProfile(profileFile) }
            } else {
                if FileManager.default.fileExists(atPath: key.path) && key != p12 { p12 = key }
                loadProfile(url)
            }
        default: failure = "请选择 .ipa、.p12 或 .mobileprovision 文件。"
        }
    }

    func loadProfile(_ url: URL) {
        keepOriginal = true
        profileFile = url
        profile = nil
        fileBundle = ""
        reading = true
        let selection = selectionID
        Task {
            let result = await Task.detached { Result { try Profile(file: url) } }.value
            guard profileFile == url, selectionID == selection else { return }
            reading = false
            do {
                let p = try result.get()
                profile = p
                if !p.pattern.contains("*") { fileBundle = p.pattern }
            } catch { failure = error.localizedDescription }
        }
    }

    typealias Signer = @Sendable (Job, (String) -> Void, (URL) -> Void) throws -> URL

    @discardableResult
    func sign(install: @escaping @Sendable (Device, URL) throws -> Void = { try $0.install($1) },
              using run: @escaping Signer = { try $0.sign(progress: $1, afterExport: $2) }) -> Task<Void, Never>? {
        guard ready, let ipa else { return nil }
        let destination = autoInstall ? selectedDevice : nil
        let credentials: Credentials
        if apple {
            credentials = .apple(team, deviceID)
        } else if let savedCertificate {
            credentials = .saved(savedCertificate)
        } else if let p12, let profileFile {
            credentials = .files(p12, password, profileFile)
        } else { return nil }
        let options = ExtensionOptions(profiles: extraProfiles, removed: removed) { items in
            DispatchQueue.main.async { self.components = items }
        }
        let job = Job(input: ipa, output: output, bundle: targetID,
                      basic: basic, extensions: options, credentials: credentials,
                      device: deviceID.isEmpty ? nil : deviceID, preserveOriginal: useOriginal)
        busy = true
        logs = []
        failure = nil
        result = nil
        return Task.detached {
            do {
                var outcome = Installation.idle
                let target = try run(job, { line in
                    DispatchQueue.main.async { self.logs.append(line) }
                }, { app in
                    guard let destination else { return }
                    let name = destination.name
                    DispatchQueue.main.async { self.installation = .installing(name) }
                    do {
                        try install(destination, app)
                        outcome = .installed(name)
                    } catch {
                        outcome = .failed(name, error.localizedDescription)
                    }
                })
                let completed = outcome
                await MainActor.run {
                    self.busy = false
                    self.result = target
                    self.installation = completed
                }
            } catch {
                await MainActor.run {
                    self.busy = false
                    self.failure = error.localizedDescription
                    if let review = error as? ExtensionReview {
                        self.components = review.items
                        self.showExtensions = true
                    }
                }
            }
        }
    }
}
