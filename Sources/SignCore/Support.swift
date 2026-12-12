import Foundation
import SafeZip

let fm = FileManager.default

struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

func temporaryDirectory() throws -> URL {
    let dir = fm.temporaryDirectory.appendingPathComponent("LightSign-" + UUID().uuidString)
    try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    return dir
}

struct ResultData {
    let out: Data
    let err: String
    let code: Int32
    var text: String { String(decoding: out, as: UTF8.self) }
}

@discardableResult
func run(_ executable: String, _ args: [String], cwd: URL? = nil, allowFailure: Bool = false) throws -> ResultData {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = args
    process.currentDirectoryURL = cwd
    process.standardInput = FileHandle.nullDevice
    let tmp = try temporaryDirectory()
    defer { try? fm.removeItem(at: tmp) }
    func file(_ name: String) throws -> FileHandle {
        let url = tmp.appendingPathComponent(name)
        guard fm.createFile(atPath: url.path, contents: nil) else { throw Failure("无法创建日志") }
        return try FileHandle(forWritingTo: url)
    }
    let out = try file("output"), err = try file("error")
    process.standardOutput = out
    process.standardError = err
    try process.run()
    process.waitUntilExit()
    try out.close()
    try err.close()
    let result = ResultData(out: try Data(contentsOf: tmp.appendingPathComponent("output")),
                            err: try String(contentsOf: tmp.appendingPathComponent("error"), encoding: .utf8),
                            code: process.terminationStatus)
    if !allowFailure && result.code != 0 {
        let log = (result.text + "\n" + result.err).trimmingCharacters(in: .whitespacesAndNewlines)
        throw Failure("\(URL(fileURLWithPath: executable).lastPathComponent) 失败 (\(result.code))\n\(log.suffix(1800))")
    }
    return result
}

typealias Plist = [String: Any]
func plist(_ data: Data) throws -> Plist {
    guard let p = try PropertyListSerialization.propertyList(from: data, format: nil) as? Plist
    else { throw Failure("属性列表格式异常") }
    return p
}
func writePlist(_ p: Plist, to url: URL) throws {
    try PropertyListSerialization.data(fromPropertyList: p, format: .xml, options: 0).write(to: url, options: .atomic)
}
func matches(_ string: String, _ pattern: String) -> Bool {
    string.range(of: pattern, options: .regularExpression).map { $0 == string.startIndex..<string.endIndex } ?? false
}
func validBundle(_ id: String) -> Bool {
    id.utf8.count <= 255 && matches(id, "[a-zA-Z0-9-]+(\\.[a-zA-Z0-9-]+)+")
}

public func originalBundleID(in ipa: URL) throws -> String {
    let dir = try temporaryDirectory()
    defer { try? fm.removeItem(at: dir) }
    let app = try unpack(ipa, into: dir, infoOnly: true)
    return try readInfo(app)["CFBundleIdentifier"] as! String
}

func unpack(_ ipa: URL, into dir: URL, infoOnly: Bool = false) throws -> URL {
    switch extract_payload(ipa.path, dir.path, infoOnly ? 1 : 0) {
    case 0: break
    case 2: throw Failure("IPA 含链接或不安全路径，已停止解压。")
    case 3: throw Failure(infoOnly ? "应用信息超过 2 MiB 或条目过多。" : "IPA 解压后超过 8 GiB 或条目过多。")
    case 4: throw Failure("无法写入临时目录，请检查可用空间及包内是否有重名文件。")
    default: throw Failure("无法解压，请检查 IPA 是否损坏、加密或未下载。")
    }
    let payload = dir.appendingPathComponent("Payload")
    guard let apps = try? fm.contentsOfDirectory(at: payload, includingPropertiesForKeys: nil)
        .filter({ $0.pathExtension == "app" }), apps.count == 1 else {
        throw Failure("IPA 的 Payload 下需要有且仅有一个 .app。")
    }
    return apps[0]
}
