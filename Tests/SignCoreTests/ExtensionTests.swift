import XCTest
@testable import LightSign
@testable import SignCore

extension SignCoreTests {
    private func makeExtensionIPA() throws -> URL {
        let app = dir.appendingPathComponent("Payload/Demo.app")
        try "int main(void){return 0;}".write(to: dir.appendingPathComponent("main.c"), atomically: true, encoding: .utf8)
        try SignCore.run("/usr/bin/xcrun", ["--sdk", "iphoneos", "clang", "-arch", "arm64", "main.c", "-o", "Binary"], cwd: dir)
        for (folder, suffix) in [("", ""), ("PlugIns/Today.appex", ".widget"),
                                  ("Extensions/Share.appex", ".share"), ("Watch/Companion.app", ".watch")] {
            let root = app.appendingPathComponent(folder)
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            var info: Plist = ["CFBundleExecutable": "Binary", "CFBundleIdentifier": bundle + suffix,
                               "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0",
                               "CFBundlePackageType": folder.hasSuffix(".appex") ? "XPC!" : "APPL"]
            if folder.hasSuffix(".appex") {
                info["NSExtension"] = ["NSExtensionPointIdentifier":
                    suffix == ".widget" ? "com.apple.widgetkit-extension" : "com.apple.share-services"]
            }
            try writePlist(info, to: root.appendingPathComponent("Info.plist"))
            try fm.copyItem(at: dir.appendingPathComponent("Binary"), to: root.appendingPathComponent("Binary"))
        }
        let frameworks = app.appendingPathComponent("Extensions/Share.appex/Frameworks")
        try fm.createDirectory(at: frameworks, withIntermediateDirectories: true)
        try SignCore.run("/usr/bin/xcrun", ["--sdk", "iphoneos", "clang", "-arch", "arm64", "-dynamiclib",
                                            "main.c", "-o", frameworks.appendingPathComponent("Test.dylib").path], cwd: dir)
        return try exportIPA(from: dir, input: dir.appendingPathComponent("Multi.ipa"), destination: dir)
    }

    private func makeExtensionProfile(_ pattern: String, cert: Data, name: String) throws -> URL {
        let raw: Plist = ["TeamIdentifier": [team], "ExpirationDate": Date().addingTimeInterval(1800),
                          "DeveloperCertificates": [cert], "Platform": ["iOS"], "ProvisionedDevices": ["abc"],
                          "Entitlements": ["application-identifier": team + "." + pattern]]
        try writePlist(raw, to: dir.appendingPathComponent("extension.plist"))
        try SignCore.run("/usr/bin/openssl", ["smime", "-sign", "-binary", "-nodetach", "-signer", "cert", "-inkey", "key",
                                              "-in", "extension.plist", "-outform", "DER", "-out", name], cwd: dir)
        return dir.appendingPathComponent(name)
    }

    func testExtensionMatchChecksIdentityPermissionsAndDevice() throws {
        let cert = Data("fixture".utf8)
        let identity = Identity(hash: fingerprint(cert), keychain: nil)
        let main = try profile(cert: cert)
        let id = bundle + ".share"
        func choose(_ options: [ProfileCandidate], device: String = "abc", rights: Plist = [:]) throws -> String {
            try ProfileCandidate.match(options, bundle: id, main: main, identity: identity,
                                       device: device, rights: rights, basic: false).0.label
        }
        let exact = ProfileCandidate(profile: try profile(cert: cert, pattern: id), label: "exact")
        let wildcard = ProfileCandidate(profile: main, label: "wildcard")
        let expired = ProfileCandidate(profile: try profile(cert: cert, expiry: .distantPast, pattern: id), label: "expired")
        let wrong = ProfileCandidate(profile: try profile(cert: Data(), pattern: id), label: "wrong")
        XCTAssertEqual(try choose([wildcard, exact]), "exact")
        XCTAssertEqual(try choose([expired, wrong, wildcard]), "wildcard")
        XCTAssertThrowsError(try choose([expired, wrong]))
        XCTAssertThrowsError(try choose([exact], device: "xyz"))
        XCTAssertThrowsError(try choose([exact], rights: ["com.apple.security.application-groups": ["group.example"]]))
        XCTAssertThrowsError(try choose([ProfileCandidate(profile: try profile(cert: cert, pattern: bundle), label: "main")]))
    }

    func testPerExtensionReviewRemovalAndResign() throws {
        let (key, file) = try createSavedPair()
        let main = try Profile(file: file)
        let ipa = try makeExtensionIPA()
        let original = try Data(contentsOf: ipa)
        let preview = try inspectIPA(ipa)
        XCTAssertEqual(preview.bundle, bundle)
        XCTAssertEqual(preview.items.map(\.kind), ["分享扩展", "小组件", "Apple Watch"])
        let newHost = "org.example.new"
        let hostURL = try makeExtensionProfile(newHost, cert: main.certificates[0], name: "Host.mobileprovision")
        let host = try Profile(file: hostURL)
        let extURL = try makeExtensionProfile(newHost + ".share", cert: main.certificates[0], name: "Share.mobileprovision")
        func job(_ removed: Set<ExtensionItem.ID>) -> Job {
            Job(input: ipa, output: dir, bundle: newHost, basic: false, extensions: ExtensionOptions(removed: removed),
                credentials: .files(key, "test", hostURL), device: "abc")
        }
        let first = try temporaryDirectory()
        let second = try temporaryDirectory()
        defer { try? fm.removeItem(at: first); try? fm.removeItem(at: second) }
        let attempted = try unpack(ipa, into: first)
        let retry = try unpack(ipa, into: second)
        try withImportedIdentity(Data(contentsOf: key), password: "test", profile: host, dir: dir) { identity in
            do {
                _ = try job([]).signExtensions(in: attempted, dir: first, oldID: bundle, newID: newHost,
                                               main: host, identity: identity) { _ in }
                XCTFail("Unresolved items must block export")
            } catch let review as ExtensionReview {
                XCTAssertEqual(review.items[0].matched, "Share.mobileprovision", review.items[0].problem ?? "")
                XCTAssertTrue(review.items[1].problem?.contains(newHost + ".widget") == true)
                XCTAssertNotNil(review.items[2].problem)
                for item in review.items {
                    XCTAssertTrue(fm.fileExists(atPath: attempted.appendingPathComponent(item.id.path).path))
                }
            }
            let selected = Set(preview.items.dropFirst().map(\.id))
            let signed = try job(selected).signExtensions(in: retry, dir: second, oldID: bundle, newID: newHost,
                                                         main: host, identity: identity) { _ in }
            XCTAssertEqual(signed.count, 1)
            var info = try readInfo(retry)
            info["CFBundleIdentifier"] = newHost
            try writePlist(info, to: retry.appendingPathComponent("Info.plist"))
            try host.data.write(to: retry.appendingPathComponent("embedded.mobileprovision"))
            try signBundle(retry, dir: second, entitlements: host.entitlements(for: newHost, original: [:], basic: false),
                           identity: identity, signedExtensions: signed)
        }
        let result = try exportIPA(from: second, input: ipa, destination: dir)
        let check = try temporaryDirectory()
        defer { try? fm.removeItem(at: check) }
        let final = try unpack(result, into: check)
        let ext = final.appendingPathComponent("Extensions/Share.appex")
        XCTAssertEqual(try readInfo(ext)["CFBundleIdentifier"] as? String, newHost + ".share")
        XCTAssertEqual(try readEntitlements(ext)["application-identifier"] as? String, team + "." + newHost + ".share")
        XCTAssertEqual(try Data(contentsOf: ext.appendingPathComponent("embedded.mobileprovision")), try Data(contentsOf: extURL))
        for part in [final, ext, ext.appendingPathComponent("Frameworks/Test.dylib")] {
            XCTAssertEqual(try signingCertificate(of: part), main.certificates[0])
            try SignCore.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", part.path])
        }
        XCTAssertEqual(try discoverExtensions(in: final).map(\.name), ["Share"])
        XCTAssertEqual(try Data(contentsOf: ipa), original)
    }

    func testKeepBothExtensionsWithAddedAndEmbeddedProfiles() throws {
        let (key, file) = try createSavedPair()
        let main = try Profile(file: file)
        let ipa = try makeExtensionIPA()
        let work = try temporaryDirectory()
        let external = try temporaryDirectory()
        defer { try? fm.removeItem(at: work); try? fm.removeItem(at: external) }
        let app = try unpack(ipa, into: work)
        let watch = try XCTUnwrap(discoverExtensions(in: app).first { $0.kind == "Apple Watch" })
        let a = try makeExtensionProfile(bundle + ".widget", cert: main.certificates[0], name: "Widget.mobileprovision")
        let b = try makeExtensionProfile(bundle + ".share", cert: main.certificates[0], name: "Share.mobileprovision")
        let embedded = app.appendingPathComponent("PlugIns/Today.appex/embedded.mobileprovision")
        let added = external.appendingPathComponent("Extra.mobileprovision")
        try fm.moveItem(at: a, to: embedded)
        try fm.moveItem(at: b, to: added)
        let job = Job(input: ipa, output: dir, bundle: bundle, basic: false,
                      extensions: ExtensionOptions(profiles: [added], removed: [watch.id]),
                      credentials: .files(key, "test", file), device: "abc")
        try withImportedIdentity(Data(contentsOf: key), password: "test", profile: main, dir: dir) { identity in
            let signed = try job.signExtensions(in: app, dir: work, oldID: bundle, newID: bundle,
                                                main: main, identity: identity) { _ in }
            XCTAssertEqual(signed.count, 2)
            try main.data.write(to: app.appendingPathComponent("embedded.mobileprovision"))
            try signBundle(app, dir: work, entitlements: main.entitlements(for: bundle, original: [:], basic: false),
                           identity: identity, signedExtensions: signed)
            for path in signed {
                let url = URL(fileURLWithPath: path)
                let profile = try Profile(file: url.appendingPathComponent("embedded.mobileprovision"))
                XCTAssertEqual(profile.pattern, try readInfo(url)["CFBundleIdentifier"] as? String)
                XCTAssertEqual(try signingCertificate(of: url), main.certificates[0])
                try SignCore.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", path])
            }
            XCTAssertThrowsError(try job.signExtensions(in: app, dir: work, oldID: bundle, newID: bundle,
                                                         main: main, identity: identity) { _ in })
        }
        XCTAssertEqual(try discoverExtensions(in: app).count, 2)
    }

    @MainActor
    func testReviewReturnsToUIAndDoesNotInstall() async throws {
        let ipa = try makeExtensionIPA()
        let items = try inspectIPA(ipa).items
        let model = Model()
        model.apple = true
        model.team = team
        model.appleBundle = bundle
        model.devices = [Device(name: "Phone", id: "abc")]
        model.deviceID = "abc"
        model.autoInstall = true
        model.accept(ipa)
        for _ in 0..<150 where model.sourceID.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.components.count, 3)
        let task = try XCTUnwrap(model.sign(install: { _, _ in XCTFail("No installation during review") },
            using: { _, _, _ in
                var blocked = items
                blocked[1].problem = "Missing profile"
                throw ExtensionReview(items: blocked)
            }))
        await task.value
        XCTAssertTrue(model.showExtensions)
        XCTAssertEqual(model.unresolved, 1)
        XCTAssertTrue(model.removed.isEmpty)
        XCTAssertNil(model.result)
        model.removed.insert(items[1].id)
        XCTAssertEqual(model.unresolved, 0)
        model.accept(ipa)
        XCTAssertTrue(model.removed.isEmpty)
        XCTAssertFalse(model.showExtensions)
    }
}
