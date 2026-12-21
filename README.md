# Desket Pocket for iOS

这是从 Android 移植的首个可运行版本。各项实现进度、平台限制、悬浮交互及验收计划见 [Android 对照评估](docs/android-parity.md)。

## 运行

在 Xcode 打开 `desket-pocket-ios.xcodeproj`，选择同名 scheme 和 iPhone 或 iPad，按 ⌘R。工程的 iOS 部署下限为 27.3，无需外部 Swift 包。主应用会自动构建并嵌入 CompanionWidgets 扩展。

模拟器可直接使用 [Signing.xcconfig](Configuration/Signing.xcconfig) 的默认配置。真机调试时，将 [Local.xcconfig.example](Configuration/Local.xcconfig.example) 复制为同目录下的 `Local.xcconfig`，填写开发团队 ID（`DEVELOPMENT_TEAM`）和主应用标识（`DESKET_BUNDLE_ID`）。该本机文件已被 Git 忽略。请在这个文件里修改个人签名设置，避免 Xcode 把团队信息写回共享工程。

Debug 和 Release 共用这份配置。主应用和小组件扩展使用同一团队自动签名。扩展的标识追加 `.widgets`，共享组添加 `group.` 前缀。团队须支持 App Groups。更换主应用标识会创建独立的应用和共享存储空间。

1. 在「我的空间」点「从“文件”导入角色包」选取 v4 `.petpkg`，或直接点「扫码连接电脑同步角色」配对桌面端自动同步角色包与集合包。
2. 在「角色库」可先查看任意角色的档案、随包文档、相处设置与环形人物关系网，再点击「启动角色」。轻触立绘互动，或从右上角「陪伴菜单」进入分组衣柜、情景背景与日常互动。
3. 在「设置」可配置沉浸式背景（跟随角色光晕 / 集合背景 / 自定义相册图片）、集合主题对话配色、应用内迷你陪伴（支持底部陪伴栏或可贴边探头、底部坐下的悬浮角色）、主屏幕小组件与限时实时活动。
4. 在「管理 → 设备同步」支持扫描电脑端 Desket Bound Code 圆环码 / 二维码、局域网 8 位配对码或文本邀请，双向同步 13 类资料、对话记录、多人记录与资源包。
5. 在「管理 → 链接与模型」配置 HTTPS 服务、检索模型列表、测试连接，并进一步配置「对话辅助」（自动标题、推荐回复、1.2s 输入补全与自定义提示词）、「主动关心」（间隔、北京时间免打扰与通知快捷回复）以及查看脱敏「用量明细」与「问题反馈与诊断」。

## 对照测试

在本仓根目录运行以下命令。测试会逐字节对照 Android 的两份脚本和 vendor.json，通过桌面 CLI 在临时目录制包，再用 macOS JavaScriptCore 和 Swift 宿主验证协议。无需真实模型或网络连接。

~~~sh
./Tests/run.sh
~~~

默认使用同级 desket 和 desket-pocket-android。可用 DESKET_DESKTOP、DESKET_ANDROID 指定仓库路径。桌面 CLI 需要已构建的 dist/runtime/platform/package-cli.cjs 和 Bun。角色夹具仅有一个像素，适合验证合同。视觉和手势验收应另用有可见立绘的多图层角色包。

## 同步 Core

先在 Android 侧完成 Core 更新，再将 app/src/main/assets 下的 desket-core.js、pocket-host.js、vendor.json 作为同一批次复制到 desket-pocket-ios/Runtime/，重新跑测试和 Xcode 构建。导入的角色和集合仅作为数据读取。不要把外部脚本拼接到 JSContext。
