import Foundation
import XCTest
@testable import SignCore

final class SignCoreTests: XCTestCase {
    let bundle = "org.example.demo"
    let team = "ABC123DE45"
    var dir: URL!
    override func setUpWithError() throws { dir = try temporaryDirectory() }
    override func tearDownWithError() throws { try fm.removeItem(at: dir) }

    func profile(cert: Data = Data(), expiry: Date = .distantFuture, pattern: String = "org.example.*") throws -> Profile {
        try Profile(values: [
            "TeamIdentifier": [team], "ExpirationDate": expiry, "DeveloperCertificates": [cert],
            "Platform": ["iOS"], "ProvisionedDevices": ["abc"],
            "Entitlements": ["application-identifier": team + "." + pattern,
                              "get-task-allow": true, "keychain-access-groups": [team + ".*"],
                              "aps-environment": "development", "unrequested": true] as Plist
        ], data: Data())
    }

    func testRestrictions() throws {
        let p = try profile()
        try p.validate(bundle: bundle, device: "ABC")
        XCTAssertThrowsError(try p.validate(bundle: "org.example2.demo", device: nil))
        XCTAssertThrowsError(try p.validate(bundle: bundle, device: "wrong"))
        XCTAssertThrowsError(try profile(expiry: .distantPast).validate(bundle: bundle, device: nil))
        XCTAssertThrowsError(try prepareSeed(in: dir, team: team, bundle: "a.b\nSETTING=yes"))
        XCTAssertThrowsError(try prepareSeed(in: dir, team: "$(SHELL)", bundle: bundle))
    }

    func testPreserveOriginalOnlySeparatesExplicitProfileIdentifier() throws {
        let p = try profile(pattern: "org.example.fixed")
        let keep = try SigningIDs(original: bundle, requested: bundle, profile: p, preserveOriginal: true, device: "abc")
        XCTAssertEqual(keep.bundle, bundle)
        let grants = try p.entitlements(for: keep.entitlementBundle, original: [:], basic: false)
        XCTAssertEqual(grants["application-identifier"] as? String, team + ".org.example.fixed")
        let change = try SigningIDs(original: bundle, requested: p.pattern, profile: p, preserveOriginal: false, device: "abc")
        XCTAssertEqual(change.bundle, p.pattern)
        XCTAssertThrowsError(try SigningIDs(original: bundle, requested: bundle, profile: p, preserveOriginal: false, device: nil))
        XCTAssertThrowsError(try SigningIDs(original: bundle, requested: bundle, profile: p, preserveOriginal: true, device: "unknown"))
        XCTAssertThrowsError(try SigningIDs(original: "other.app", requested: "other.app", profile: profile(), preserveOriginal: true, device: nil))
    }

    func testPreservedAppIdentifiersAgainstReferenceIPA() throws {
        let env = ProcessInfo.processInfo.environment
        guard let source = env["LIGHTSIGN_TEST_IPA"], let previous = env["LIGHTSIGN_REFERENCE_IPA"] else {
            throw XCTSkip("Optional comparison needs a source IPA and a previously installed IPA.")
        }
        let input = URL(fileURLWithPath: source)
        let reference = URL(fileURLWithPath: previous)
        let referenceDir = try temporaryDirectory()
        defer { try? fm.removeItem(at: referenceDir) }
        let old = try unpack(reference, into: referenceDir)
        let oldRights = try readEntitlements(old)
        let existingProfile = try Profile(file: old.appendingPathComponent("embedded.mobileprovision"))
        let sourceID = try originalBundleID(in: input)
        XCTAssertEqual(sourceID, try originalBundleID(in: reference))
        let ids = try SigningIDs(original: sourceID, requested: sourceID, profile: existingProfile,
                                 preserveOriginal: true, device: nil)
        let app = try unpack(input, into: dir)
        let rights = try existingProfile.entitlements(for: ids.entitlementBundle, original: readEntitlements(app), basic: false)
        let (_, der) = try createSigningFixture()
        // No personal key and no real provisioning profile are embedded in this test artifact.
        try withImportedIdentity(Data(contentsOf: dir.appendingPathComponent("test.p12")), password: "test", profile: profile(cert: der), dir: dir) {
            try signBundle(app, dir: dir, entitlements: rights, identity: $0)
        }
        let export = try exportIPA(from: dir, input: input, destination: dir)
        let check = try temporaryDirectory()
        defer { try? fm.removeItem(at: check) }
        let copy = try unpack(export, into: check)
        try SignCore.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", copy.path])
        let newRights = try readEntitlements(copy)
        XCTAssertEqual(try originalBundleID(in: export), ids.bundle)
        XCTAssertEqual(try readInfo(old)["CFBundleIdentifier"] as? String, ids.bundle)
        for key in ["application-identifier", "com.apple.developer.team-identifier"] {
            XCTAssertEqual(try XCTUnwrap(newRights[key] as? String), try XCTUnwrap(oldRights[key] as? String))
        }
        print("Compared source and reference:", ids.bundle, ids.entitlementBundle)
    }

    func testRights() throws {
        let p = try profile()
        let original: Plist = ["application-identifier": "OLD.x", "keychain-access-groups": ["OLD.x"], "aps-environment": "production"]
        let rights = try p.entitlements(for: bundle, original: original, basic: false)
        XCTAssertNil(rights["unrequested"])
        XCTAssertEqual(rights["aps-environment"] as? String, "development")
        XCTAssertEqual(rights["keychain-access-groups"] as? [String], [team + "." + bundle])
        XCTAssertThrowsError(try p.entitlements(for: bundle, original: ["private": true], basic: false))
        XCTAssertNil(try p.entitlements(for: bundle, original: ["private": true], basic: true)["private"])
    }

    func testArchiveRejectsLinks() throws {
        let path = dir.appendingPathComponent("Payload/sample.app")
        try fm.createDirectory(at: path, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: path.appendingPathComponent("link").path, withDestinationPath: "/tmp")
        try SignCore.run("/usr/bin/zip", ["-yqr", "bad.ipa", "Payload"], cwd: dir)
        let temp = try temporaryDirectory()
        defer { try? fm.removeItem(at: temp) }
        XCTAssertThrowsError(try unpack(dir.appendingPathComponent("bad.ipa"), into: temp)) { error in
            XCTAssertTrue(error.localizedDescription.contains("链接"))
        }
    }

    func testP12Isolation() throws {
        let before = try SignCore.run("/usr/bin/security", ["list-keychains"]).text
        let openssl = "/usr/bin/openssl"
        try SignCore.run(openssl, ["req","-new","-x509","-nodes","-newkey","rsa:2048","-days","1","-subj","/CN=LightSignTest","-keyout","key","-out","cert"], cwd: dir)
        try SignCore.run(openssl, ["pkcs12","-export","-inkey","key","-in","cert","-passout","pass:test","-out","test.p12"], cwd: dir)
        let der = try SignCore.run(openssl, ["x509","-in","cert","-outform","der"], cwd: dir).out
        let p12 = try Data(contentsOf: dir.appendingPathComponent("test.p12"))
        for (password, cert, message) in [("wrong", der, "导入失败"), ("test", Data(), "不匹配"), ("test", der, "不受信任")] {
            let sub = try temporaryDirectory()
            defer { try? fm.removeItem(at: sub) }
            XCTAssertThrowsError(try withP12(p12, password: password, profile: profile(cert: cert), dir: sub) { _ in }) {
                XCTAssertTrue($0.localizedDescription.contains(message), $0.localizedDescription)
            }
            XCTAssertFalse(fm.fileExists(atPath: sub.appendingPathComponent("session.keychain-db").path))
        }
        XCTAssertEqual(try SignCore.run("/usr/bin/security", ["list-keychains"]).text, before)
    }

    private func createSigningFixture() throws -> (String, Data) {
        let name = "Test-" + UUID().uuidString
        let config = """
        [req]
        distinguished_name = dn
        x509_extensions = extensions
        [dn]
        [extensions]
        basicConstraints = critical, CA:FALSE
        keyUsage = critical, digitalSignature
        extendedKeyUsage = critical, codeSigning
        """
        try config.write(to: dir.appendingPathComponent("fixture.cnf"), atomically: true, encoding: .utf8)
        let openssl = "/usr/bin/openssl"
        try SignCore.run(openssl, ["req","-config","fixture.cnf","-new","-x509","-nodes","-newkey","rsa:2048","-days","1","-subj","/CN=" + name,"-keyout","key","-out","cert"], cwd: dir)
        try SignCore.run(openssl, ["pkcs12","-export","-inkey","key","-in","cert","-passout","pass:test","-out","test.p12"], cwd: dir)
        let der = try SignCore.run(openssl, ["x509","-in","cert","-outform","der"], cwd: dir).out
        return (name, der)
    }

    private func createSavedPair() throws -> (URL, URL) {
        let (_, der) = try createSigningFixture()
        let profile: Plist = [
            "TeamIdentifier": [team], "ExpirationDate": Date().addingTimeInterval(3600),
            "DeveloperCertificates": [der], "Platform": ["iOS"], "ProvisionedDevices": ["abc"],
            "Entitlements": ["application-identifier": team + "." + bundle]
        ]
        try writePlist(profile, to: dir.appendingPathComponent("fixture.plist"))
        try SignCore.run("/usr/bin/openssl", ["smime", "-sign", "-binary", "-nodetach", "-signer", "cert",
                                             "-inkey", "key", "-in", "fixture.plist", "-outform", "DER",
                                             "-out", "test.mobileprovision"], cwd: dir)
        return (dir.appendingPathComponent("test.p12"), dir.appendingPathComponent("test.mobileprovision"))
    }

    func testKeychainRoundTripAndForget() throws {
        let (p12, file) = try createSavedPair()
        let service = "local.lightsign.test." + UUID().uuidString
        let store = CertificateStore(service: service)
        defer { try? store.forget() }
        XCTAssertNil(try store.restore())
        let saved = try store.save(p12: p12, profileFile: file, password: "test")
        let reopened = CertificateStore(service: service)
        let restored = try XCTUnwrap(reopened.restore())
        XCTAssertEqual(restored.profile.pattern, bundle)
        let files = try reopened.signingFiles(for: restored)
        XCTAssertEqual(files.key, try Data(contentsOf: p12))
        try validatePassword(files.password, p12: files.key, profile: files.profile)
        XCTAssertThrowsError(try store.save(p12: p12, profileFile: file, password: "wrong"))
        XCTAssertNoThrow(try reopened.signingFiles(for: saved))
        let updated = try store.save(p12: p12, profileFile: file, password: "test")
        XCTAssertThrowsError(try reopened.signingFiles(for: saved))
        XCTAssertNoThrow(try reopened.signingFiles(for: updated))
        try store.forget()
        XCTAssertNil(try reopened.restore())
        XCTAssertThrowsError(try reopened.signingFiles(for: updated))
        try store.forget()
        XCTAssertEqual(try Data(contentsOf: p12), files.key)
        XCTAssertEqual(try Data(contentsOf: file), files.profile.data)
    }

    func testSavedPasswordRejectsReplacedFiles() throws {
        let (p12, file) = try createSavedPair()
        let store = CertificateStore(service: "local.lightsign.test." + UUID().uuidString)
        defer { try? store.forget() }
        let saved = try store.save(p12: p12, profileFile: file, password: "test")
        let bytes = try Data(contentsOf: p12)
        try Data("replaced".utf8).write(to: p12)
        XCTAssertThrowsError(try store.restore())
        XCTAssertThrowsError(try store.signingFiles(for: saved))
        try bytes.write(to: p12)
        try Data("changed".utf8).write(to: file)
        XCTAssertThrowsError(try store.restore())
        XCTAssertThrowsError(try store.signingFiles(for: saved))
        try fm.removeItem(at: file)
        XCTAssertThrowsError(try store.restore())
    }

    func testImportFindsExactIdentityButRejectsUntrustedIssuer() throws {
        let (name, der) = try createSigningFixture()
        let p = try profile(cert: der)
        // The fixture is never added to the user's trusted roots.
        try withImportedIdentity(Data(contentsOf: dir.appendingPathComponent("test.p12")), password: "test", profile: p, dir: dir) {
            let file = try XCTUnwrap($0.keychain).path
            let found = try SignCore.run("/usr/bin/security", ["find-identity", "-p", "codesigning", file]).text
            XCTAssertTrue(found.contains($0.hash))
            XCTAssertTrue(found.contains(name))
            let trusted = try SignCore.run("/usr/bin/security", ["find-identity", "-v", "-p", "codesigning", file]).text
            XCTAssertFalse(trusted.contains($0.hash))
            let login = try SignCore.run("/usr/bin/security", ["find-identity", "-p", "codesigning", "login.keychain-db"], allowFailure: true)
            XCTAssertFalse(login.text.contains($0.hash))
        }
        XCTAssertFalse(fm.fileExists(atPath: dir.appendingPathComponent("session.keychain-db").path))
    }

    func testSearchListRestoredWhenSigningThrows() throws {
        let (_, der) = try createSigningFixture()
        let p = try profile(cert: der)
        func list() throws -> String {
            try SignCore.run("/usr/bin/security", ["list-keychains", "-d", "user"]).text
        }
        let before = try list()
        enum Interrupted: Error { case testFailure }
        let p12 = try Data(contentsOf: dir.appendingPathComponent("test.p12"))
        XCTAssertThrowsError(try withImportedIdentity(p12, password: "test", profile: p, dir: dir) { _ -> Void in
            XCTAssertTrue(try list().contains(dir.lastPathComponent))
            throw Interrupted.testFailure
        }) { XCTAssertTrue($0 is Interrupted) }
        XCTAssertEqual(try list(), before)
        XCTAssertFalse(fm.fileExists(atPath: dir.appendingPathComponent("session.keychain-db").path))
    }

    func testP12SignsIOSApplicationAndCleansSearchList() throws {
        let (_, der) = try createSigningFixture()
        let p = try profile(cert: der)
        let app: URL
        if let input = ProcessInfo.processInfo.environment["LIGHTSIGN_TEST_IPA"] {
            app = try unpack(URL(fileURLWithPath: input), into: dir)
            print("Testing isolated IPA copy:", app.lastPathComponent)
            var info = try readInfo(app)
            info["CFBundleIdentifier"] = bundle
            try writePlist(info, to: app.appendingPathComponent("Info.plist"))
        } else {
            app = dir.appendingPathComponent("Payload/Fixture.app")
            try fm.createDirectory(at: app, withIntermediateDirectories: true)
            try writePlist(["CFBundleIdentifier":bundle, "CFBundleExecutable":"Fixture", "CFBundlePackageType":"APPL", "CFBundleVersion":"1"], to: app.appendingPathComponent("Info.plist"))
            try "int main(void) {return 0;}".write(to: dir.appendingPathComponent("main.c"), atomically: true, encoding: .utf8)
            try SignCore.run("/usr/bin/xcrun", ["--sdk","iphoneos","clang","-arch","arm64","main.c","-o",app.appendingPathComponent("Fixture").path], cwd:dir)
        }
        try checkBinary(app)
        let rights = try p.entitlements(for: bundle, original: readEntitlements(app), basic: false)
        func keychains() throws -> String { try SignCore.run("/usr/bin/security", ["list-keychains","-d","user"]).text }
        let before = try keychains()
        let p12 = try Data(contentsOf: dir.appendingPathComponent("test.p12"))
        // Exercise codesign with an isolated test key, without trusting the test issuer.
        try withImportedIdentity(p12, password: "test", profile: p, dir: dir) { identity in
            XCTAssertTrue(try keychains().contains(dir.lastPathComponent))
            try signBundle(app, dir: dir, entitlements: rights, identity: identity)
        }
        XCTAssertEqual(try keychains(), before)
        XCTAssertFalse(fm.fileExists(atPath: dir.appendingPathComponent("session.keychain-db").path))
        let ipa = try exportIPA(from: dir, input: dir.appendingPathComponent("fixture.ipa"), destination: dir)
        let unpacked = try temporaryDirectory()
        defer { try? fm.removeItem(at: unpacked) }
        let copy = try unpack(ipa, into: unpacked)
        try SignCore.run("/usr/bin/codesign", ["--verify","--deep","--strict",copy.path])
        XCTAssertEqual(try signingCertificate(of: copy), der)
    }

    func testOfflineBuildSignAndExport() throws {
        let project = try prepareSeed(in: dir, team: team, bundle: bundle)
        let args = seedArguments(project: project, destination: "generic/platform=iOS", dir: dir)
        try SignCore.run("/usr/bin/xcodebuild", args + ["CODE_SIGNING_ALLOWED=NO", "build"], cwd: dir)
        let built = dir.appendingPathComponent("Derived/Build/Products/Debug-iphoneos/LightSeed.app")
        let app = dir.appendingPathComponent("Payload/LightSeed.app")
        try fm.createDirectory(at: app.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: built, to: app)
        try checkBinary(app)
        XCTAssertTrue(try readEntitlements(app).isEmpty)
        let rights = try profile().entitlements(for: bundle, original: [:], basic: true)
        let frameworks = app.appendingPathComponent("Frameworks")
        try fm.createDirectory(at: frameworks, withIntermediateDirectories: true)
        try SignCore.run("/usr/bin/xcrun", ["--sdk","iphoneos","clang","-arch","arm64","-dynamiclib","main.c","-o",frameworks.appendingPathComponent("Test.dylib").path], cwd: dir)
        try "测试内容".write(to: app.appendingPathComponent("中文资源.txt"), atomically: true, encoding: .utf8)
        try signBundle(app, dir: dir, entitlements: rights, identity: Identity(hash: "-", keychain: nil))
        var updated = rights
        updated["get-task-allow"] = false
        try signBundle(app, dir: dir, entitlements: updated, identity: Identity(hash: "-", keychain: nil))
        let input = dir.appendingPathComponent("测试 IPA.ipa")
        let ipa = try exportIPA(from: dir, input: input, destination: dir)
        XCTAssertNotEqual(ipa, try exportIPA(from: dir, input: input, destination: dir))
        XCTAssertEqual(try originalBundleID(in: ipa), bundle)
        let temp = try temporaryDirectory()
        defer { try? fm.removeItem(at: temp) }
        let copy = try unpack(ipa, into: temp)
        try SignCore.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", copy.path])
        XCTAssertEqual(try String(contentsOf: copy.appendingPathComponent("中文资源.txt"), encoding: .utf8), "测试内容")
        XCTAssertEqual(try readEntitlements(copy)["get-task-allow"] as? Bool, false)
        XCTAssertEqual(try readEntitlements(copy)["application-identifier"] as? String, team + "." + bundle)
    }
}
