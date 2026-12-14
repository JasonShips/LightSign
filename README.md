# 轻签

用于给自己开发或获授权的未加密 iOS 应用重新签名的原生 macOS 工具。运行环境为 macOS 14 及以上，需安装并选用完整 Xcode。当前构建适用于 Apple 芯片 Mac。

## 快速开始

打开 `dist/轻签.app`，拖入一个 IPA。原文件保留，默认将结果保存为下载目录中的 `原名-signed.ipa`，重名时追加序号。默认只导出文件。想把应用直接装到手机上，可以在「目标设备」下打开「签名后自动安装」。

点击窗口左上角的红色按钮或按 ⌘W 只会关闭窗口。轻签仍在 Dock 中运行，签名和安装会继续，临时密码也会保留。点击 Dock 图标可重新打开窗口。任务结束后，按 ⌘Q 或在 Dock 图标的右键菜单选择「退出」可完全退出。

### 使用证书文件

1. 在「证书签名」中选择 `Development.mobileprovision`。如同目录下有 `Development.p12`，会自动选中。文件名不同也可分别选择。若系统提示需要文件访问权限，可以用选择器分别选取两个文件。
2. 检查显示的证书名称、到期时间、设备和应用标识符。这里显示的是描述文件中的首个证书。保存或签名时会解锁 P12，逐字节比对其中的证书与描述文件所列证书。
3. 在本机输入 P12 的导出密码，空密码可留空。不要把密码发给他人。描述文件指定固定 App ID 时，默认选中「保留原包 ID」。选择「使用描述文件 ID」可改为与描述文件一致的 Bundle ID。通配符描述文件允许在授权范围内自选或沿用原值。
4. 连接并信任开发设备后点「刷新」。选择设备会检查其 UDID。选「只导出，不核对设备」不会改变描述文件许可的安装范围。
5. 点「开始签名」导出 IPA。也可以按下方步骤自动安装。

### 签名后自动安装

1. 连接并解锁 iPhone 或 iPad，信任这台 Mac，在轻签中点「刷新」并核对目标设备。证书签名和 Apple ID 签名均支持此选项。
2. 勾选「签名后自动安装」，确认 Bundle ID 后点「签名并安装」。切换设备或重新启动轻签后，需重新勾选。更新已有应用时请先核对应用标识和开发团队。
3. 轻签先验签并保存 IPA，再使用 [Xcode 的 devicectl](https://developer.apple.com/documentation/xcode/xcode-command-line-tool-reference) 将同一份已验签的应用安装到选定设备。请保持设备连接，直至显示安装结果。
4. 若安装失败，已导出的 IPA 仍会保留。点击「在访达中显示」可找到文件。请检查 Xcode 是否支持当前设备、设备是否解锁、开发者模式和描述文件授权，也可以通过 Apple Configurator 或 Xcode 手动安装。

### 记住证书和密码

使用同一份 P12 连续签名时，只需输入一次密码。更换 IPA 或签名失败后重试，密码都会保留在本次会话中。更换 P12、点击密码框旁的清空按钮或退出轻签后，临时密码会清除。

如需重启后也免输入，选好 P12 和描述文件并输入密码，点「记住证书和密码」。无需先添加 IPA。校验通过后会显示「已记住证书和密码」，下次启动自动载入。

- 轻签在本机 macOS 钥匙串中保存一套记录，包含两个文件的书签、SHA-256 摘要和 P12 密码。原文件需在本机可读，轻签不会另外保存私钥副本。恢复记录时从钥匙串读取一次密码，在当前选择期间保留在内存中。每次签名都会检查记录标识和文件摘要，无需再次读取钥匙串密码。更新应用后，macOS 可能再次询问钥匙串访问权限。
- 更换文件后可以临时使用新证书，也可以点「替换已存证书和密码」。密码错误或证书与描述文件不匹配时，原记录保留。点「恢复」可重新载入。
- 点「忘记」会移除这条钥匙串记录并清空输入框，当前选择的原始文件会保留。文件被替换、删除或无法读取时，请重新选择文件并保存。Apple ID 仍由 Xcode 管理。

### 更新已安装的开发包

选择原始 IPA，核对左侧原包 ID 与已安装版本的 Bundle ID。名称和图标相同的应用也可能使用不同的 ID。修改 Bundle ID 会让 iOS 将它视为另一款应用，详见 [Apple 的 CFBundleIdentifier 说明](https://developer.apple.com/documentation/bundleresources/information-property-list/cfbundleidentifier)。

- 已安装版本保留了原包 ID 时，选择「保留原包 ID」。轻签保留 Info.plist 和代码签名中的原标识符，签名权限中的 application-identifier 使用描述文件授权的值。该兼容方式用于与旧签名包保持一致，标识符不一致时，部分设备和服务可能拒绝使用。常规开发建议选用与原包 ID 匹配的描述文件。
- 已安装版本使用了固定描述文件中的 ID 时，选择「使用描述文件 ID」。这也是轻签 1.0.1 的处理方式。
- 保持同一签名团队和应用标识符。工具不会自动扩大钥匙串访问范围。覆盖安装和登录数据保留需在真机上确认。已有两个应用时，重新签名不会合并它们的数据，先备份重要数据再处理多余副本。

### 使用 Apple ID

1. 在「Apple ID 签名」点「打开 Xcode 登录 Apple ID」，在 Xcode 的 Settings → Apple Accounts 添加账号并完成双重认证。轻签不会询问或保存 Apple 账号密码和验证码。
2. 连接并信任 iPhone 或 iPad，回到轻签点「刷新」。工具根据钥匙串已有的 Apple Development 证书推断可选 Team ID。若没有识别，请在 Xcode 中选择自己的团队并创建开发证书，或手填 10 位 Team ID。此列表仅反映本机签名身份，无法证明 Xcode 会话有效。
3. 选择设备并填入自己团队可使用的 Bundle ID，建议使用自己控制的反向域名和独立后缀。应用标识符改变可能影响原有数据、钥匙串和推送。
4. 确认后，Xcode 可能向 Apple 注册设备、创建 App ID、开发证书和描述文件，消耗团队配额。免费个人团队的描述文件通常只有 7 天有效，过期后需要重新签名。参见 [Apple 账号和个人团队限制](https://developer.apple.com/help/account/basics/about-your-developer-account/) 与 [开发设备分发说明](https://developer.apple.com/documentation/xcode/distributing-apps-to-your-development-devices)。

## 参考工具与实现

在本机爱思助手 9.09.006 的可执行文件中可以看到 `CTaskSignIpa`、申请证书及描述文件的日志文本，还有对 `ios_sign_ipa2` 的引用。`libidm.dylib` 导出了相应的函数，还包含 `embedded.mobileprovision` 和 `_CodeSignature/CodeResources` 路径。这与[爱思官方签名教程](https://m.i4.cn/article/38195.html)描述的两个入口相符。上述证据来自静态检查，无法证明每个内部调用顺序或网络行为。轻签没有调用爱思组件。

- `Sources/SignCore/Certificate.swift` 用系统工具解码描述文件，检查 iOS 平台、有效期、Bundle ID、设备和可用签名身份。P12 通过 Security.framework 导入随机密码保护的临时文件钥匙串。在签名期间将其追加到用户钥匙串搜索列表以供 codesign 查找，保留原默认钥匙串。签名完成或抛出错误时，删除临时钥匙串及其搜索列表条目。P12 密码不会写进命令行参数或偏好设置。为配合系统 codesign 的钥匙串选择功能，构建时会看到旧版文件钥匙串 API 的弃用警告。
- `Sources/SignCore/Xcode.swift` 创建只包含本工具生成的最小 C 程序的临时 Xcode 工程，使用 `xcodebuild -allowProvisioningUpdates -allowProvisioningDeviceRegistration` 申请开发签名。从临时应用中提取描述文件及实际签名证书指纹，交给同一套重签流程。Xcode 自己管理的账号、证书和注册记录会保留。
- `Sources/SafeZip` 通过 macOS libarchive 只提取 Payload，拒绝链接、路径穿越和重复文件，限制 8 GiB 解压量、12 万个条目。输出只包含重签后的 Payload。
- `Sources/SignCore/Signer.swift` 检查主程序，更新 Info.plist 和嵌入的描述文件。根据原签名和新描述文件计算允许使用的权限，从深到浅签署 framework、dylib 和主应用。最后用 `codesign --verify --deep --strict` 检查签名，比对权限和证书指纹，再打包并检查 ZIP 完整性。描述文件和应用权限的关系参见 [Apple TN3125](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles)。

## 支持范围与常见问题

- 一次处理一个 IPA，要求 Payload 下只有一个主应用。不能直接处理受加密保护的 App Store 安装包。没有解密功能。
- 默认拒绝缺少授权的权限，不会自动把描述文件授予的所有能力写进应用。选择「仅保留基础权限」会舍弃推送、应用组、iCloud 等额外权限，可能导致功能不可用。Xcode 临时项目只申请基础开发签名，复杂能力应使用配置好的独立描述文件。
- 暂不支持给每个扩展分别配备描述文件。遇到 PlugIns、Watch、AppClips 或 Extensions 时默认停止。只有明确勾选「移除扩展及附属应用」才从工作副本删除这些目录，会失去对应功能。
- 发现证书不受信任时，请检查证书有效期、私钥和 Apple WWDR 中间证书。不要自行将来源不明的证书设为信任。
- 本机签名校验不能确认设备最终安装和运行，也不检查线上吊销状态。开发包不用于提交 App Store。

## 构建与测试

在项目根目录运行以下命令。

```sh
swift test
./scripts/build.sh
open dist/轻签.app
```

不需要额外的 Swift 包或 Homebrew 依赖。桌面应用使用本地临时签名，没有经过 Developer ID 公证。

测试会构建离线 iOS 样例，执行本地临时签名、重复签名、动态库签名、中文资源打包、解包后验签和同名输出保护。还会用自建 P12 在独立测试中签署 iOS 程序、比对重新解包后的签名证书，验证成功和失败时搜索列表的恢复、钥匙串隔离、密码错误、身份不匹配和不受信任的证书，以及权限、设备、日期和恶意链接检查。测试不调用 Apple 在线签发服务，不使用个人私钥，也不会安装到真机。
