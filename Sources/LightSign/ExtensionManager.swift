import SwiftUI
import UniformTypeIdentifiers
import SignCore

struct ExtensionManager: View {
    let model: Model
    @Environment(\.dismiss) private var dismiss
    @State private var removed: Set<ExtensionItem.ID>
    @State private var profiles: [URL]
    @State private var invalidFiles = Set<URL>()

    init(model: Model) {
        self.model = model
        _removed = State(initialValue: model.removed)
        _profiles = State(initialValue: model.extraProfiles)
    }

    private func add(_ urls: [URL]) {
        for url in urls where url.isFileURL && url.pathExtension.lowercased() == "mobileprovision" {
            if !profiles.contains(url) { profiles.append(url) }
        }
    }

    private func pickProfiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [UTType(filenameExtension: "mobileprovision") ?? .data]
        panel.prompt = "添加"
        if panel.runModal() == .OK { add(panel.urls) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("扩展及附属应用").font(.title2.bold())
                Spacer()
                Button("添加描述文件…", systemImage: "plus") { pickProfiles() }
            }
            Text("签名时自动匹配主描述文件、证书和 IPA 同目录中的文件、Xcode 本地描述文件及扩展自带的描述文件。也可以在此添加或拖入多个 .mobileprovision。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !profiles.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(profiles, id: \.self) { url in
                            HStack {
                                if invalidFiles.contains(url) {
                                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                                }
                                Text(url.lastPathComponent).lineLimit(1).help(url.path)
                                Button("取消添加", systemImage: "xmark.circle.fill") { profiles.removeAll { $0 == url } }
                                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                            }.padding(7).background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
                        }
                    }
                }
            }
            if !invalidFiles.isEmpty {
                Text("标记的文件无法读取、格式无效或已过期，请更换。").font(.caption).foregroundStyle(.orange)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(model.components) { item in
                        row(item)
                        Divider()
                    }
                }
            }.background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            Text(removed.isEmpty ? "默认保留全部项目。签不了的项目可补充描述文件后重试，或逐项勾选移除。" :
                    "移除后将失去对应功能及其内部组件。仅修改本次导出的副本，原始 IPA 不变。")
                .font(.callout).foregroundStyle(removed.isEmpty ? Color.secondary : Color.orange)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                if !removed.isEmpty {
                    Button("全部保留") { removed.removeAll() }.buttonStyle(.borderless)
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(removed.isEmpty ? "完成" : "确认移除 \(removed.count) 项") {
                    if model.removed != removed || model.extraProfiles != profiles {
                        model.failure = nil
                        model.result = nil
                        model.removed = removed
                        model.extraProfiles = profiles
                    }
                    dismiss()
                }.buttonStyle(.borderedProminent).tint(removed.isEmpty ? .blue : .orange)
            }
        }
        .padding(22).frame(width: 620, height: 510)
        .task(id: profiles) {
            let files = profiles
            let invalid = await Task.detached {
                Set(files.filter { url in
                    guard let profile = try? Profile(file: url) else { return true }
                    return profile.expires <= Date()
                })
            }.value
            if !Task.isCancelled { invalidFiles = invalid }
        }
        .dropDestination(for: URL.self) { urls, _ in
            add(urls)
            return urls.contains { $0.pathExtension.lowercased() == "mobileprovision" }
        }
    }

    private func row(_ item: ExtensionItem) -> some View {
        let exclude = removed.contains(item.id)
        let target = item.target(host: model.sourceID, newHost: model.targetID)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(item.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                Text(item.kind).foregroundStyle(.secondary).font(.caption)
                Spacer()
                Toggle("移除", isOn: Binding(get: { removed.contains(item.id) }, set: { value in
                    if value { removed.insert(item.id) } else { removed.remove(item.id) }
                })).toggleStyle(.checkbox).fixedSize()
            }
            Text(item.id.path).font(.caption).foregroundStyle(.secondary)
            if !item.id.bundle.isEmpty {
                Text(item.id.bundle).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
            }
            if let target, target != item.id.bundle {
                Text("目标 ID  " + target).font(.callout).foregroundStyle(.blue).textSelection(.enabled)
            }
            if exclude {
                Label("将从导出包中移除", systemImage: "minus.circle").foregroundStyle(.orange)
            } else if let problem = item.problem {
                Text("上次签名失败 · " + problem).foregroundStyle(.red).textSelection(.enabled)
            } else if let match = item.matched {
                Label("上次匹配 · " + match, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else if !item.supported {
                Text("暂不支持签名此类附属应用。").foregroundStyle(.orange)
            } else {
                Text("签名时自动匹配").foregroundStyle(.secondary)
            }
        }.font(.callout).fixedSize(horizontal: false, vertical: true).padding(14)
    }
}
