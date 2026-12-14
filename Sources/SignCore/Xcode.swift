import Foundation
import Security

public struct Device: Identifiable, Hashable {
    public let name: String
    public let id: String

    func installArguments(for app: URL) throws -> [String] {
        guard matches(id, "[A-Fa-f0-9]{8}-[A-Fa-f0-9]{16}|[A-Fa-f0-9]{40}"),
              app.isFileURL, app.pathExtension == "app" else {
            throw Failure("请刷新设备并选择有效的 iPhone 或 iPad。")
        }
        return ["devicectl", "device", "install", "app", "--device", id, "--timeout", "180", app.path]
    }

    public func install(_ app: URL) throws {
        try run("/usr/bin/xcrun", installArguments(for: app))
    }

    public static func connected() throws -> [Device] {
        let bytes = try run("/usr/bin/xcrun", ["xcdevice", "list", "--timeout", "3"]).out
        let rows = try JSONSerialization.jsonObject(with: bytes) as? [Plist] ?? []
        return rows.compactMap { row in
            guard row["simulator"] as? Bool == false, row["available"] as? Bool == true,
                  row["platform"] as? String == "com.apple.platform.iphoneos",
                  let name = row["name"] as? String, let id = row["identifier"] as? String else { return nil }
            return Device(name: name, id: id)
        }
    }

    public static func developmentTeams() throws -> [String] {
        let ids = try run("/usr/bin/security", ["find-identity", "-v", "-p", "codesigning"]).text
        let pem = try run("/usr/bin/security", ["find-certificate", "-a", "-p", "-c", "Apple Development:"]).text
        var teams = Set<String>()
        for part in pem.components(separatedBy: "-----BEGIN CERTIFICATE-----").dropFirst() {
            let text = part.components(separatedBy: "-----END CERTIFICATE-----")[0]
            guard let der = Data(base64Encoded: text, options: .ignoreUnknownCharacters),
                  ids.contains(fingerprint(der)), let cert = SecCertificateCreateWithData(nil, der as CFData),
                  let attrs = SecCertificateCopyValues(cert, [kSecOIDX509V1SubjectName] as CFArray, nil) as? Plist,
                  let subject = attrs[kSecOIDX509V1SubjectName as String] as? Plist,
                  let parts = subject[kSecPropertyKeyValue as String] as? [Plist] else { continue }
            for attr in parts where attr[kSecPropertyKeyLabel as String] as? String == kSecOIDOrganizationalUnitName as String {
                if let id = attr[kSecPropertyKeyValue as String] as? String, matches(id,"[A-Z0-9]{10}") {
                    teams.insert(id)
                }
            }
        }
        return teams.sorted()
    }
}

// The temporary project contains only our own stub, never source or scripts from an IPA.
func prepareSeed(in dir: URL, team: String, bundle: String) throws -> URL {
    guard matches(team, "[A-Z0-9]{10}"), validBundle(bundle) else {
        throw Failure("请填写 10 位 Team ID 和有效的 Bundle ID，例如 com.example.demo。")
    }
    let project = dir.appendingPathComponent("LightSeed.xcodeproj")
    try fm.createDirectory(at: project, withIntermediateDirectories: false)
    let file = """
    // !$*UTF8*$!
    {
      archiveVersion = 1;
      classes = {};
      objectVersion = 56;
      objects = {
        A00000000000000000000001 = {isa = PBXProject; buildConfigurationList = A00000000000000000000002; compatibilityVersion = "Xcode 14.0"; developmentRegion = en; knownRegions = (en, Base); mainGroup = A00000000000000000000004; targets = (A00000000000000000000005,); };
        A00000000000000000000002 = {isa = XCConfigurationList; buildConfigurations = (A00000000000000000000003,); defaultConfigurationName = Debug; };
        A00000000000000000000003 = {isa = XCBuildConfiguration; buildSettings = { SDKROOT = iphoneos; IPHONEOS_DEPLOYMENT_TARGET = 16.0; }; name = Debug; };
        A00000000000000000000004 = {isa = PBXGroup; children = (A00000000000000000000006,A00000000000000000000007,); sourceTree = "<group>"; };
        A00000000000000000000005 = {isa = PBXNativeTarget; buildConfigurationList = A00000000000000000000008; buildPhases = (A0000000000000000000000A,); buildRules = (); dependencies = (); name = LightSeed; productName = LightSeed; productReference = A00000000000000000000007; productType = "com.apple.product-type.application"; };
        A00000000000000000000006 = {isa = PBXFileReference; lastKnownFileType = sourcecode.c.c; path = main.c; sourceTree = "<group>"; };
        A00000000000000000000007 = {isa = PBXFileReference; explicitFileType = wrapper.application; path = LightSeed.app; sourceTree = BUILT_PRODUCTS_DIR; };
        A00000000000000000000008 = {isa = XCConfigurationList; buildConfigurations = (A00000000000000000000009,); defaultConfigurationName = Debug; };
        A00000000000000000000009 = {isa = XCBuildConfiguration; buildSettings = { CODE_SIGN_STYLE = Automatic; DEVELOPMENT_TEAM = "\(team)"; GENERATE_INFOPLIST_FILE = YES; PRODUCT_BUNDLE_IDENTIFIER = "\(bundle)"; PRODUCT_NAME = LightSeed; CURRENT_PROJECT_VERSION = 1; MARKETING_VERSION = 1.0; TARGETED_DEVICE_FAMILY = "1,2"; }; name = Debug; };
        A0000000000000000000000A = {isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = (A0000000000000000000000B,); runOnlyForDeploymentPostprocessing = 0; };
        A0000000000000000000000B = {isa = PBXBuildFile; fileRef = A00000000000000000000006; };
      };
      rootObject = A00000000000000000000001;
    }
    """
    try file.write(to: project.appendingPathComponent("project.pbxproj"), atomically: true, encoding: .utf8)
    try "int main(void) {return 0;}".write(to: dir.appendingPathComponent("main.c"), atomically: true, encoding: .utf8)
    return project
}

func seedArguments(project: URL, destination: String, dir: URL) -> [String] {
    ["-project", project.path, "-scheme", "LightSeed", "-configuration", "Debug",
     "-destination", destination, "-derivedDataPath", dir.appendingPathComponent("Derived").path]
}

func provision(in dir: URL, team: String, bundle: String, device: String) throws -> (Profile, Identity) {
    guard matches(device, "[A-Fa-f0-9-]{20,48}") else { throw Failure("请连接并选择 iPhone 或 iPad。") }
    let project = try prepareSeed(in: dir, team: team, bundle: bundle)
    let args = seedArguments(project: project, destination: "platform=iOS,id=" + device, dir: dir)
    try run("/usr/bin/xcodebuild", args + ["-allowProvisioningUpdates", "-allowProvisioningDeviceRegistration", "build"], cwd: dir)
    let seed = dir.appendingPathComponent("Derived/Build/Products/Debug-iphoneos/LightSeed.app")
    let profile = try Profile(file: seed.appendingPathComponent("embedded.mobileprovision"))
    try profile.validate(bundle: bundle, device: device)
    let der = try signingCertificate(of: seed)
    guard profile.team == team, profile.certificates.contains(der) else { throw Failure("Xcode 返回的签名身份与团队不一致。") }
    return (profile, Identity(hash: fingerprint(der), keychain: nil))
}
