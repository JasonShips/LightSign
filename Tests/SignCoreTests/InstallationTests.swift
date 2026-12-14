import XCTest
@testable import LightSign
@testable import SignCore

extension SignCoreTests {
    func testDeviceCommandTargetsOnlySelectedUDID() throws {
        let app = dir.appendingPathComponent("A B.app")
        for id in ["00000001-0000000000000001", String(repeating: "a", count: 40)] {
            let phone = Device(name: "Phone", id: id)
            XCTAssertEqual(try phone.installArguments(for: app),
                           ["devicectl", "device", "install", "app", "--device", id, "--timeout", "180", app.path])
            XCTAssertThrowsError(try phone.installArguments(for: dir.appendingPathComponent("input.ipa")))
        }
        XCTAssertThrowsError(try Device(name: "Phone", id: "").installArguments(for: app))
    }

    @MainActor
    func testInstallIsOptInAndDeviceBound() async throws {
        let phone = Device(name: "Phone", id: "00000001-0000000000000001")
        let other = Device(name: "Phone", id: "00000001-0000000000000002")
        let model = Model()
        model.devices = [phone, other]
        model.deviceID = phone.id
        model.apple = true
        model.team = team
        model.ipa = dir.appendingPathComponent("input.ipa")
        model.sourceID = bundle
        model.appleBundle = bundle
        let app = dir.appendingPathComponent("Signed.app")
        let saved = dir.appendingPathComponent("output.ipa")
        let signer: Model.Signer = { job, _, afterExport in
            XCTAssertEqual(job.device, phone.id)
            try Data("signed".utf8).write(to: saved)
            afterExport(app)
            return saved
        }
        XCTAssertFalse(model.autoInstall)
        let export = try XCTUnwrap(model.sign(install: { _, _ in XCTFail("Unexpected install") }, using: signer))
        await export.value
        XCTAssertEqual(model.installation, .idle)
        XCTAssertEqual(model.result, saved)
        model.autoInstall = true
        let success = try XCTUnwrap(model.sign(install: { device, url in
            XCTAssertEqual(device.id, phone.id)
            XCTAssertEqual(url, app)
        }, using: signer))
        await success.value
        XCTAssertEqual(model.installation, .installed(phone.name))
        XCTAssertEqual(model.result, saved)
        let failure = try XCTUnwrap(model.sign(install: { _, _ in throw Failure("disconnected") }, using: signer))
        await failure.value
        XCTAssertEqual(model.installation, .failed(phone.name, "disconnected"))
        XCTAssertFalse(model.busy)
        XCTAssertNil(model.failure)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(model.result)), Data("signed".utf8))
        let notSigned = try XCTUnwrap(model.sign(install: { _, _ in XCTFail("No signed app") },
                                                  using: { _, _, _ in throw Failure("sign failed") }))
        await notSigned.value
        XCTAssertNil(model.result)
        XCTAssertEqual(model.installation, .idle)
        XCTAssertEqual(model.failure, "sign failed")
        model.deviceID = other.id
        XCTAssertFalse(model.autoInstall)
        model.autoInstall = true
        model.devices = []
        XCTAssertFalse(model.ready)
        model.deviceID = ""
        XCTAssertFalse(model.autoInstall)
    }

    @MainActor
    func testWindowCloseKeepsApplicationRunning() {
        let delegate = AppDelegate()
        var opens = 0
        delegate.reopen = { opens += 1 }
        XCTAssertFalse(delegate.applicationShouldTerminateAfterLastWindowClosed(.shared))
        _ = delegate.applicationShouldHandleReopen(.shared, hasVisibleWindows: true)
        XCTAssertEqual(opens, 0)
        _ = delegate.applicationShouldHandleReopen(.shared, hasVisibleWindows: false)
        XCTAssertEqual(opens, 1)
    }
}
