# Desket Pocket for iOS

这是从 Android 移植的首个可运行版本。各项实现进度、平台限制、悬浮交互及验收计划见 [Android 对照评估](docs/android-parity.md)。

## 运行

在 Xcode 打开 `desket-pocket-ios.xcodeproj`，选择同名 scheme 和 iPhone 或 iPad，按 ⌘R。工程的 iOS 部署下限为 27.3，无需外部 Swift 包。主应用会自动构建并嵌入 CompanionWidgets 扩展。

模拟器可直接使用 [Signing.xcconfig](Configuration/Signing.xcconfig) 的默认配置。真机调试时，将 [Local.xcconfig.example](Configuration/Local.xcconfig.example) 复制为同目录下的 `Local.xcconfig`，填写开发团队 ID（`DEVELOPMENT_TEAM`）和主应用标识（`DESKET_BUNDLE_ID`）。该本机文件已被 Git 忽略。请在这个文件里修改个人签名设置，避免 Xcode 把团队信息写回共享工程。

Debug 和 Release 共用这份配置。主应用和小组件扩展使用同一团队自动签名。扩展的标识追加 `.widgets`，共享组添加 `group.` 前缀。团队须支持 App Groups。更换主应用标识会创建独立的应用和共享存储空间。

1. 在「我的空间」点「导入角色包」，从“文件”选取桌面制包工具生成的 v4 角色 .petpkg。核对名称、版本、文件数量与来源后确认安装。首装不预置角色。
2. 在「角色库」点「启动角色」。轻触立绘互动，或从右上角「陪伴菜单」进入衣柜和人物关系。点输入栏右侧的对话图标。iPhone 上下拖动面板可调整高度，宽屏 iPad 并排显示立绘和对话。聊天默认使用包内本地台词。
3. 在「设置」开启「应用内迷你陪伴」。在「管理」等列表页轻点底部陪伴栏返回角色。若选择「悬浮角色」，可以拖动、双指缩放、长按打开快捷菜单或双击隐藏。首页预览可见时自动收起。
4. 在「设置」中打开「共享陪伴状态」后，可自行添加主屏幕小组件。通过「陪伴菜单」可开始 30 或 60 分钟的限时陪伴。两项默认都关闭。点击小组件或实时活动回到当前伙伴的对话。系统可能延后刷新或移除卡片。
5. 可选的在线服务需填写 HTTPS 地址和模型名，密钥保存在本机 Keychain。在线聊天、多人发言、模型摘要会向指定服务发送所需的角色及对话资料并可能计费。安装和离线使用不需要密钥。
6. 开启在线聊天后，从输入栏的「＋」选择生成会话标题、推荐回复或补全草稿。每次请求均需确认。补全会将未发送的草稿发给所选模型。选中的候选文字会填入输入框，发送仍需手动确认。

## 对照测试

在本仓根目录运行以下命令。测试会逐字节对照 Android 的两份脚本和 vendor.json，通过桌面 CLI 在临时目录制包，再用 macOS JavaScriptCore 和 Swift 宿主验证协议。无需真实模型或网络连接。

~~~sh
./Tests/run.sh
~~~

默认使用同级 desket 和 desket-pocket-android。可用 DESKET_DESKTOP、DESKET_ANDROID 指定仓库路径。桌面 CLI 需要已构建的 dist/runtime/platform/package-cli.cjs 和 Bun。角色夹具仅有一个像素，适合验证合同。视觉和手势验收应另用有可见立绘的多图层角色包。

## 同步 Core

先在 Android 侧完成 Core 更新，再将 app/src/main/assets 下的 desket-core.js、pocket-host.js、vendor.json 作为同一批次复制到 desket-pocket-ios/Runtime/，重新跑测试和 Xcode 构建。导入的角色和集合仅作为数据读取。不要把外部脚本拼接到 JSContext。
