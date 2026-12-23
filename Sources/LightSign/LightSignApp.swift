import SwiftUI
import SignCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var reopen: (() -> Void)?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows visible: Bool) -> Bool {
        if !visible { reopen?() }
        return true
    }
}

@main
struct LightSignApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.openWindow) private var openWindow
    @State private var model = Model()
    var body: some Scene {
        Window("轻签", id: "sign") {
            Workspace(model: model)
                .frame(minWidth: 890, minHeight: 655)
                .onAppear {
                    delegate.reopen = { [openWindow] in openWindow(id: "sign") }
                    model.restoreOnLaunch()
                    model.refresh()
                    NSApp.activate(ignoringOtherApps: true)
                }
                .onOpenURL { model.accept($0) }
        }
        .windowResizability(.contentMinSize)
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 964, height: 728)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("打开 IPA…") { model.pick("ipa") }.keyboardShortcut("o").disabled(model.busy)
            }
        }
    }
}

struct Parcel: View {
    func face(_ points: [(Double, Double)], _ colors: [Color]) -> some View {
        Path { p in
            for (index, pair) in points.enumerated() {
                let point = CGPoint(x: pair.0, y: pair.1)
                if index == 0 { p.move(to: point) } else { p.addLine(to: point) }
            }
            p.closeSubpath()
        }.fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
    }
    var body: some View {
        ZStack(alignment: .topLeading) {
            Group {
                face([(6,34),(63,6),(120,34),(63,63)], [Color(hex:0xABDAFF),Color(hex:0x72ADFF)])
                face([(6,34),(63,63),(63,126),(6,95)], [Color(hex:0x62ACFF),Color(hex:0x2671EF)])
                face([(63,63),(120,34),(120,95),(63,126)], [Color(hex:0x3879F9),Color(hex:0x1648CC)])
                face([(26,24),(42,16),(99,45),(83,53)], [.white.opacity(0.84),.white.opacity(0.64)])
                face([(83,53),(99,45),(99,70),(83,78)], [.white.opacity(0.72),.white.opacity(0.38)])
                face([(17,76),(44,90),(44,96),(17,82)], [.white.opacity(0.8),.white.opacity(0.68)])
                face([(17,86),(34,95),(34,99),(17,90)], [.white.opacity(0.8),.white.opacity(0.68)])
            }
            .frame(width: 126, height: 126)
            Image(systemName: "checkmark.seal.fill").font(.system(size: 45))
                .symbolRenderingMode(.palette).foregroundStyle(.white, Color(hex: 0x13B394))
                .background(Circle().fill(.white).padding(-2))
                .offset(x: 87, y: 80)
        }.shadow(color: .blue.opacity(0.17), radius: 14, y: 10)
    }
}
extension Color {
    init(hex: Int) {
        self.init(red: Double((hex>>16)&255)/255, green: Double((hex>>8)&255)/255, blue: Double(hex&255)/255)
    }
}

struct Workspace: View {
    @Bindable var model: Model
    @State private var targeting = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(spacing: 10) {
                        Image(systemName: "signature").font(.system(size: 21, weight: .medium)).foregroundStyle(.white)
                            .frame(width: 35,height: 35).background(.blue.gradient, in: RoundedRectangle(cornerRadius: 10))
                        Text("轻签").font(.system(size: 23, weight: .bold))
                        Divider().frame(height: 18).padding(.horizontal, 3)
                        Text("IPA 签名").font(.system(size: 15, weight: .medium)).foregroundStyle(.secondary)
                        Spacer()
                        if model.ipa != nil {
                            Button("移除文件", systemImage: "trash") { model.clearIPA() }
                                .buttonStyle(.borderless)
                        }
                    }
                    dropZone
                    if !model.components.isEmpty { extensionSummary }
                    status
                }
                .padding(.horizontal, 30).padding(.top, 20).padding(.bottom, 22)
                .background(scheme == .light ? Color(hex: 0xF4F7FC) : Color(nsColor: .windowBackgroundColor))
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("签名设置").font(.system(size: 18, weight: .semibold))
                        Picker("签名方式", selection: $model.apple) {
                            Text("证书签名").tag(false)
                            Text("Apple ID 签名").tag(true)
                        }.pickerStyle(.segmented).labelsHidden().controlSize(.large)
                        if model.apple { appleFields } else { fileFields }
                        Divider()
                        deviceFields
                        bundleFields
                        Divider()
                        VStack(alignment: .leading, spacing: 9) {
                            Toggle("仅保留基础权限", isOn: $model.basic)
                            if model.basic {
                                Text("可能影响推送、共享数据或小组件等功能。").font(.caption).foregroundStyle(.orange)
                            }
                        }
                    }.padding(.horizontal, 24).padding(.top, 25).padding(.bottom, 20).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(width: 365).background(Color(nsColor: .controlBackgroundColor))
            }
            Divider()
            HStack(spacing: 13) {
                Image(systemName: "folder").foregroundStyle(.blue).font(.system(size: 20))
                VStack(alignment: .leading, spacing: 4) {
                    Text("保存到").font(.caption).foregroundStyle(.secondary)
                    Text(model.output.path(percentEncoded: false)).lineLimit(1).truncationMode(.middle)
                }
                Button("更改…") { model.pick("") }
                Button("打开") { NSWorkspace.shared.open(model.output) }
                Spacer()
                Button {
                    if model.apple { model.authorize = true } else { model.sign() }
                } label: {
                    Label(model.actionTitle, systemImage: model.autoInstall ? "iphone" : "pencil.and.scribble")
                        .fontWeight(.semibold).frame(width: 128, height: 23)
                }.controlSize(.large).buttonStyle(.borderedProminent).disabled(!model.ready)
            }.padding(.horizontal, 30).frame(height: 78)
        }
        .disabled(model.busy)
        .sheet(isPresented: $model.showExtensions) {
            ExtensionManager(model: model)
        }
        .alert("通过 Xcode 申请开发签名？", isPresented: $model.authorize) {
            Button("取消", role: .cancel) {}
            Button(model.autoInstall ? "继续签名并安装" : "继续签名") { model.sign() }
        } message: {
            Text("Xcode 会访问 Apple 开发者服务，可能在团队 \(model.team) 中注册所选设备、创建 App ID（\(model.appleBundle)）、证书及描述文件，并占用相应配额。")
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !model.busy else { return false }
            for url in urls { model.accept(url) }
            return !urls.isEmpty
        } isTargeted: { targeting = $0 }
    }

    var extensionSummary: some View {
        Button { model.showExtensions = true } label: {
            HStack(spacing: 10) {
                Image(systemName: "puzzlepiece.extension.fill").foregroundStyle(.blue).font(.title3)
                VStack(alignment: .leading, spacing: 3) {
                    Text("扩展及附属应用 · \(model.components.count) 项").fontWeight(.medium)
                    if model.unresolved > 0 {
                        Text("上次有 \(model.unresolved) 项签名失败，点此处理").foregroundStyle(.orange)
                    } else if !model.removed.isEmpty {
                        Text(model.result == nil ? "本次将移除 \(model.removed.count) 项" : "已移除 \(model.removed.count) 项，查看详情").foregroundStyle(.orange)
                    } else {
                        Text(model.result == nil ? "签名时自动匹配描述文件" : "已签名，查看匹配结果").foregroundStyle(.secondary)
                    }
                }.font(.callout)
                Spacer()
                Text("管理").foregroundStyle(.blue)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }.padding(12).background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    var bundleFields: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("目标 Bundle ID").fontWeight(.medium)
            if !model.apple, model.fixedProfile, let profile = model.profile {
                if !model.sourceID.isEmpty && model.sourceID != profile.pattern {
                    Picker("应用标识", selection: $model.keepOriginal) {
                        Text("保留原包 ID").tag(true)
                        Text("使用描述文件 ID").tag(false)
                    }.labelsHidden().pickerStyle(.segmented)
                }
                Text(model.targetID.isEmpty ? "选择 IPA 后显示" : model.targetID)
                    .font(.system(.body, design: .monospaced)).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if model.useOriginal && !model.sourceID.isEmpty && model.sourceID != profile.pattern {
                    Text("兼容旧签名包。签名权限沿用描述文件的 ID，部分设备可能拒绝安装。")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                TextField(model.apple ? "例如 com.example.demo" : "留空沿用原应用 ID", text: model.apple ? $model.appleBundle : $model.fileBundle)
                    .textFieldStyle(.roundedBorder).controlSize(.large)
                if !model.apple, let p = model.profile {
                    Text("允许范围  \(p.pattern)").font(.caption).foregroundStyle(.secondary)
                }
            }
            if !model.sourceID.isEmpty && !model.targetID.isEmpty && model.sourceID != model.targetID {
                Label("ID 已改变，可能安装为另一个应用。", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }

    var dropZone: some View {
        VStack(spacing: 12) {
            Spacer(minLength: 16)
            Parcel().padding(.bottom, 14)
            if let ipa = model.ipa {
                Text(ipa.lastPathComponent).font(.title2.bold()).lineLimit(1).truncationMode(.middle).help(ipa.path)
                if !model.sourceID.isEmpty {
                    Text("原包 ID   " + model.sourceID).font(.callout).foregroundStyle(.secondary)
                        .textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                }
                if let size = try? ipa.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                    Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)).foregroundStyle(.secondary)
                }
            } else {
                Text("将 IPA 文件拖到这里").font(.system(size: 20, weight: .semibold))
                Text("支持未加密的 iOS 应用安装包").foregroundStyle(.secondary)
            }
            Button { model.pick("ipa") } label: {
                Label(model.ipa == nil ? "选择 IPA 文件" : "更换 IPA 文件", systemImage: "plus")
                    .frame(minWidth: 114, minHeight: 21)
            }.controlSize(.large).padding(.top, 8)
            Spacer(minLength: 16)
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.74), in: RoundedRectangle(cornerRadius: 18))
        .background(.blue.opacity(targeting ? 0.32 : 0.01), in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.blue.opacity(targeting ? 1 : 0.32), style: StrokeStyle(lineWidth: 1.5, dash: [6,5])))
    }

    @ViewBuilder var status: some View {
        if let failure = model.failure {
            VStack(alignment: .leading, spacing: 7) {
                Label("需要处理", systemImage: "exclamationmark.circle.fill").foregroundStyle(.red)
                ScrollView { Text(failure).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 106)
            }
        } else if let target = model.result {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Label("已保存 \(target.lastPathComponent)", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green).lineLimit(2).truncationMode(.middle)
                    Spacer()
                    Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([target]) }
                }
                switch model.installation {
                case .installed(let name):
                    Label("已安装到 \(name)", systemImage: "iphone").foregroundStyle(.green)
                case .failed(let name, let reason):
                    Label("未能安装到 \(name)，已保留签名文件", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    ScrollView {
                        Text("请检查设备连接、解锁状态、开发者模式和签名授权。\n" + reason)
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 90)
                default: EmptyView()
                }
            }
        } else if case .installing(let name) = model.installation {
            HStack { ProgressView().controlSize(.small); Text("IPA 已保存，正在安装到 \(name)…") }
        } else if model.busy {
            HStack { ProgressView().controlSize(.small); Text(model.logs.last ?? "正在准备") }
        } else {
            Label("在本机处理文件，保留原始 IPA", systemImage: "lock.shield").font(.callout).foregroundStyle(.secondary)
        }
    }

    func fileRow(_ ext: String, _ url: URL?, title: String, icon: String) -> some View {
        Button { model.pick(ext) } label: {
            HStack(spacing: 10) {
                Image(systemName: icon).foregroundStyle(.blue).font(.system(size: 17)).frame(width: 21)
                Text(url?.lastPathComponent ?? title).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(url == nil ? "选择" : "更换").foregroundStyle(.blue).font(.callout)
            }
            .padding(.horizontal, 12).frame(height: 40)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).help(url?.path ?? title)
            .disabled(!model.canPickCertificate)
    }

    @ViewBuilder var passwordFields: some View {
        if let status = model.keychainOperation {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(status.rawValue).foregroundStyle(.secondary)
            }.frame(height: 28)
        } else {
            if model.savedCertificate == nil {
                HStack {
                    SecureField("P12 密码（无密码可留空）", text: $model.password)
                        .textFieldStyle(.roundedBorder).controlSize(.large)
                    if !model.password.isEmpty {
                        Button("清空密码", systemImage: "xmark.circle.fill") { model.password = "" }
                            .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                            .help("清空本次输入的密码")
                    }
                }
            }
            HStack(spacing: 12) {
                if model.savedCertificate != nil {
                    Label("已记住证书和密码", systemImage: "lock.fill").foregroundStyle(.green)
                } else {
                    Button(model.hasStoredCertificate ? "替换已存证书和密码" : "记住证书和密码", systemImage: "key.fill") {
                        model.rememberCertificate()
                    }
                    .disabled(model.p12 == nil || model.profile == nil || model.reading)
                    .help("本次使用同一证书无需重复输入。点此保存到本机钥匙串，下次启动自动恢复。")
                }
                Spacer(minLength: 0)
                if model.hasStoredCertificate {
                    if model.savedCertificate == nil {
                        Button("恢复") { model.restoreCertificate() }.disabled(model.reading)
                    }
                    Button("忘记") { model.forgetCertificate() }
                        .help("从本机钥匙串中移除保存的记录，保留原始文件。")
                }
            }.buttonStyle(.borderless).font(.callout)
        }
        if let error = model.keychainError {
            Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
        }
    }

    var fileFields: some View {
        VStack(alignment: .leading, spacing: 10) {
            fileRow("p12",model.p12,title:"签名证书  .p12",icon:"key")
            fileRow("mobileprovision",model.profileFile,title:"描述文件  .mobileprovision",icon:"doc.badge.gearshape")
            passwordFields
            if model.reading {
                HStack { ProgressView().controlSize(.small); Text("正在读取描述文件，请允许文件访问。").font(.caption) }
            } else if let p = model.profile {
                VStack(alignment: .leading, spacing: 5) {
                    Text(p.names.first ?? p.team).font(.callout.weight(.medium)).lineLimit(1)
                    Text("\(p.expires.formatted(date: .numeric, time: .omitted)) 到期   ·   \(p.allDevices ? "所有设备" : "\(p.devices.count) 台设备")")
                        .font(.caption).foregroundStyle(p.expires > Date() ? Color.secondary : Color.red)
                }.help("此处显示描述文件中的证书。签名时校验 P12 是否匹配。")
            } else {
                Text("同目录下的同名证书和描述文件会自动配对。").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    var appleFields: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button("打开 Xcode 登录 Apple ID", systemImage: "arrow.up.forward.app") {
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.dt.Xcode") {
                    NSWorkspace.shared.open(url)
                } else { model.failure = "请先安装完整的 Xcode。" }
            }.controlSize(.large)
            Text("在 Xcode 设置 → Apple Accounts 中登录。返回后刷新团队和设备，填写自己可用的 Bundle ID。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("开发团队").fontWeight(.medium)
            HStack {
                TextField("10 位 Team ID", text: $model.team).textFieldStyle(.roundedBorder).controlSize(.large)
                if !model.teams.isEmpty {
                    Menu("选择") { ForEach(model.teams, id: \.self) { id in Button(id) { model.team = id } } }.fixedSize()
                }
            }
        }
    }
    var deviceFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("目标设备").fontWeight(.medium)
                Spacer()
                if model.scanning { ProgressView().controlSize(.small) }
                Button("刷新",systemImage:"arrow.clockwise") { model.refresh() }.buttonStyle(.borderless).disabled(model.scanning)
            }
            Picker("目标设备",selection:$model.deviceID) {
                Text(model.apple ? "请选择已连接设备" : "只导出，不核对设备").tag("")
                ForEach(model.devices) { dev in Text("\(dev.name)  ·  …\(dev.id.suffix(6))").tag(dev.id) }
            }.labelsHidden().frame(maxWidth:.infinity).controlSize(.large)
            Toggle("签名后自动安装", isOn: $model.autoInstall)
                .disabled(model.selectedDevice == nil || model.scanning)
                .help("先保存 IPA，再安装到当前设备。更换设备后需重新勾选。")
            if model.selectedDevice == nil && !model.apple && model.deviceError.isEmpty {
                Text("选择已连接的 iPhone 或 iPad 后可开启自动安装。").font(.caption).foregroundStyle(.secondary)
            }
            if !model.apple, let p = model.profile, !model.deviceID.isEmpty {
                let ok = p.covers(model.deviceID)
                Label(ok ? "描述文件包含此设备" : "此设备未被授权，请换用匹配的描述文件", systemImage: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .font(.caption).foregroundStyle(ok ? Color.green : Color.red)
            } else if !model.deviceError.isEmpty {
                Text("设备读取失败，请检查 Xcode 配置。").font(.caption).foregroundStyle(.orange).help(model.deviceError)
            } else if model.apple && model.devices.isEmpty {
                Text("请连接并信任 iPhone 或 iPad 后刷新。").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
