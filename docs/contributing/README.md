# Apple 平台开发指南

在 macOS 用 Xcode 运行主应用和 CompanionWidgets 扩展。日常开发使用仓库里的 Swift 源码、资源和内置脚本。

## 运行与签名

1. 在 Xcode 打开 `desket-pocket-apple.xcodeproj`，选择 `desket-pocket-apple` 和 iOS 27.3 或更高版本的模拟器，按 ⌘R。模拟器使用 [Signing.xcconfig](../../Configuration/Signing.xcconfig) 的默认配置。
2. 真机调试时，把 [Local.xcconfig.example](../../Configuration/Local.xcconfig.example) 复制为同目录的 `Local.xcconfig`。填写团队 ID `DEVELOPMENT_TEAM`。个人配置保存在 Git 忽略的本机文件里。
3. 选择支持 App Groups 的团队。主应用和小组件使用同一团队，并按下表为两个构建分别配置共享组。应用标识由 `Signing.xcconfig` 统一生成。

| 构建 | 应用 ID | 小组件 ID | App Group | 链接协议 |
| --- | --- | --- | --- | --- |
| Release | app.desket.pocket | app.desket.pocket.widgets | group.app.desket.pocket | desket-pocket:// |
| Debug | app.desket.pocket.debug | app.desket.pocket.debug.widgets | group.app.desket.pocket.debug | desket-pocket-debug:// |

后台同步、主动关心和资源传输的标识在应用 ID 后分别追加 `.sync`、`.care` 和 `.resource-sync`。两个版本使用独立的存储空间和链接协议。

## 设计与验证

- **界面。** `ContentView.swift` 负责主导航和安装预览，`Home.swift`、`Library.swift`、`Editors.swift` 分别处理首页、角色库和设置。SwiftUI 视图从状态推导界面，使用系统语义颜色、动态字体和可访问标签。检查 iPhone 窄屏、iPad 分栏、键盘与 VoiceOver 操作。
- **运行时。** `Runtime/PocketCore.swift` 封装 JavaScriptCore 调用。宿主加载随应用打包的脚本，把外部资源包作为数据解析。角色会话拥有播放和对话任务，切换时取消旧任务并校验异步结果的会话身份。
- **系统集成。** `ExternalCompanion.swift` 协调小组件和实时活动。主应用通过 `CompanionShared/` 定义的快照共享展示数据，扩展只读取显示所需的字段。验证切换角色、结束活动和关闭共享后的显示。
- **数据与诊断。** 模型密钥由本机安全存储管理。测试用合成对话和虚构角色，核对错误报告中的服务、设备和消息字段已脱敏。

## 单仓验收

用「文件」导入一份测试角色包，启动角色后试穿、切换后台、回到前台并重新打开应用。检查搭配和会话恢复。真机上再验证相机授权、局域网发现、小组件与实时活动。

验收记录见[平台交互与功能对照](android-parity.md)。下面的测试用于维护跨端兼容性。

## 跨端对照测试

在 macOS 准备 Bun 和两个测试数据来源。`Tests/run.sh` 默认读取同级 `desket` 和 `desket-pocket-android`，也可以用 `DESKET_DESKTOP` 与 `DESKET_ANDROID` 指定目录。先在桌面源码目录安装依赖并运行 `bun tools/build-host.cts`，确认 `dist/runtime/platform/package-cli.cjs` 已生成。

回到本仓库根目录，执行[对照测试](../../Tests/run.sh)。

```sh
./Tests/run.sh
```

脚本逐字节比对三份内置资源，用制包工具在临时目录生成角色、集合和签名测试包，再通过 JavaScriptCore 和 Swift 宿主验证协议、发布者信任、审核和双向资源同步。示例角色使用单像素图，手势和画面验收使用可见的多图层角色包。

## 更新内置脚本

将已验证的 `desket-core.js`、`pocket-host.js` 和 `vendor.json` 从 Android 的 `app/src/main/assets/` 成套复制到 `desket-pocket-apple/Runtime/`。核对清单的提交号与摘要后，执行对照测试并在 Xcode 重新构建主应用和扩展。
