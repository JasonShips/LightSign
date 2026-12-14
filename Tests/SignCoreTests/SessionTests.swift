import XCTest
import Security
@testable import LightSign
@testable import SignCore

extension SignCoreTests {
    func testRememberedCertificateOnlyReadsPasswordOnRestore() throws {
        let (p12, file) = try createSavedPair()
        let service = "local.lightsign.test." + UUID().uuidString
        var reads = 0
        let store = CertificateStore(service: service) { query, result in
            if (query as NSDictionary)[kSecReturnData] as? Bool == true { reads += 1 }
            return SecItemCopyMatching(query, result)
        }
        defer { try? store.forget() }
        let saved = try store.save(p12: p12, profileFile: file, password: "test")
        for _ in 0..<2 { XCTAssertEqual(try store.signingFiles(for: saved).password, "test") }
        XCTAssertEqual(reads, 0)
        let restored = try XCTUnwrap(store.restore())
        for _ in 0..<2 { XCTAssertEqual(try store.signingFiles(for: restored).password, "test") }
        XCTAssertEqual(reads, 1)

        // v1.2 stored the same payload without a public record ID.
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword,
                                      kSecAttrService: service, kSecAttrAccount: "P12"]
        XCTAssertEqual(SecItemUpdate(query as CFDictionary, [kSecAttrGeneric: Data()] as CFDictionary), errSecSuccess)
        let legacy = try XCTUnwrap(store.restore())
        for _ in 0..<2 { XCTAssertEqual(try store.signingFiles(for: legacy).password, "test") }
        XCTAssertEqual(reads, 2)
        _ = try store.save(p12: p12, profileFile: file, password: "test")
        XCTAssertThrowsError(try store.signingFiles(for: legacy))
        try store.forget()
        XCTAssertThrowsError(try store.signingFiles(for: restored))
        XCTAssertEqual(reads, 2)
    }

    @MainActor
    func testRetryAfterBadIPAKeepsPassword() async throws {
        let model = Model()
        model.p12 = dir.appendingPathComponent("test.p12")
        model.profileFile = dir.appendingPathComponent("test.mobileprovision")
        model.profile = try profile()
        model.ipa = dir.appendingPathComponent("missing.ipa")
        model.sourceID = bundle
        model.password = "fixture"
        let task = try XCTUnwrap(model.sign())
        await task.value
        XCTAssertFalse(model.busy)
        XCTAssertNotNil(model.failure)
        XCTAssertEqual(model.password, "fixture")
    }

    @MainActor
    func testTwoIPAsUseOnePasswordUntilCertificateChanges() async throws {
        let (key, file) = try createSavedPair()
        let model = Model()
        model.p12 = key
        model.profileFile = file
        model.profile = try Profile(file: file)
        model.output = dir
        model.password = "test"

        let app = dir.appendingPathComponent("Payload/Sample.app")
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        try "int main(void) {return 0;}".write(to: dir.appendingPathComponent("main.c"), atomically: true, encoding: .utf8)
        try SignCore.run("/usr/bin/xcrun", ["--sdk", "iphoneos", "clang", "-arch", "arm64",
                                            "main.c", "-o", "Payload/Sample.app/Sample"], cwd: dir)
        for version in ["1", "2"] {
            try writePlist(["CFBundleIdentifier": bundle, "CFBundleExecutable": "Sample",
                            "CFBundlePackageType": "APPL", "CFBundleVersion": version],
                           to: app.appendingPathComponent("Info.plist"))
            let input = try exportIPA(from: dir, input: dir.appendingPathComponent("Sample-\(version).ipa"), destination: dir)
            model.accept(input)
            for _ in 0..<150 where model.sourceID.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertEqual(model.sourceID, bundle)
            // The self-signed fixture is isolated from the user's trusted identities.
            if version == "2" {
                let phone = Device(name: "Test", id: "abc")
                model.devices = [phone]
                model.deviceID = phone.id
                model.autoInstall = true
            }
            let task = try XCTUnwrap(model.sign(install: { device, signed in
                XCTAssertEqual(version, "2")
                XCTAssertEqual(device.id, "abc")
                try SignCore.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", signed.path])
            }, using: { job, _, afterExport in
                guard case let .files(p12, passphrase, profileURL) = job.credentials else {
                    throw Failure("Expected the manual certificate selection")
                }
                let work = try temporaryDirectory()
                defer { try? fm.removeItem(at: work) }
                let app = try unpack(job.input, into: work)
                let profile = try Profile(file: profileURL)
                let rights = try profile.entitlements(for: job.bundle, original: [:], basic: true)
                try withImportedIdentity(Data(contentsOf: p12), password: passphrase, profile: profile, dir: work) {
                    try signBundle(app, dir: work, entitlements: rights, identity: $0)
                }
                let target = try exportIPA(from: work, input: job.input, destination: job.output)
                afterExport(app)
                return target
            }))
            await task.value
            XCTAssertEqual(model.installation, version == "2" ? .installed("Test") : .idle)
            let output = try XCTUnwrap(model.result, model.failure ?? "No signed IPA")
            let check = try temporaryDirectory()
            defer { try? fm.removeItem(at: check) }
            let signed = try unpack(output, into: check)
            try SignCore.run("/usr/bin/codesign", ["--verify", "--strict", signed.path])
            XCTAssertEqual(try readInfo(signed)["CFBundleVersion"] as? String, version)
            XCTAssertEqual(try signingCertificate(of: signed), model.profile?.certificates.first)
            XCTAssertEqual(model.password, "test")
            XCTAssertNil(model.savedCertificate)
        }
        model.accept(dir.appendingPathComponent("different.p12"))
        XCTAssertTrue(model.password.isEmpty)
        XCTAssertTrue(Model().password.isEmpty)
    }
}
