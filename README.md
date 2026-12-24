<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/logo/desket-pocket-b1-framed-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="docs/assets/logo/desket-pocket-b1-framed-light.png">
  <img src="docs/assets/logo/desket-pocket-b1-framed-light.png" height="72" alt="Desket Pocket">
</picture>

### for Apple

简体中文 · [English](README.en.md)

Desket Pocket 的 Apple 平台原生客户端（SwiftUI + JavaScriptCore），当前主要面向 iPhone 与 iPad。支持导入 v4 角色包（`.petpkg`）、本地与在线对话、衣柜换装、应用内迷你陪伴、主屏幕小组件、锁屏实时活动及多设备同步。

[使用快速上手](#使用快速上手) · [平台特性](#平台特性) · [开发快速上手](#开发快速上手) · [相关仓库](#相关仓库)

</div>

> 仓库已从 `desket-pocket-ios` 更名为 `desket-pocket-apple`。当前 Xcode 工程文件与主构建方案仍沿用 `desket-pocket-ios.xcodeproj` 和 `desket-pocket-ios`。

## 使用快速上手

运行前准备一份保存在系统「文件」中的 v4 角色包（`.petpkg`）。如需从源码运行，请先查看[开发快速上手](#开发快速上手)。

1. **导入角色包**。在「我的空间」点击「从“文件”导入角色包」，选取 `.petpkg` 文件，核对来源、版本和签名状态后确认安装。首次信任发布者时，先通过独立渠道核对公钥指纹。
2. **启动角色**。打开「角色库」，选择已安装的角色并点击「启动角色」。进入陪伴页后，轻触立绘可触发包内本地台词，点击右上角「陪伴菜单」可打开衣柜、切换背景及执行日常互动。
3. **配置在线聊天（可选）**。在「管理 → 链接与模型」填写 HTTPS 服务地址与 API Key 并保存；开启「在线文字聊天」，检索或填写模型名称，保存后点击「测试文字聊天模型」。测试通过后即可在陪伴页发送消息。

## 平台特性

- **应用内迷你陪伴**：在「设置 → 应用内迷你陪伴」中可选择「底部陪伴栏」或「悬浮角色」，在浏览对话记录与角色资料时保持角色显示。
- **主屏幕小组件**：在「设置」中开启「共享陪伴状态」，随后从系统小组件列表添加 Desket Pocket。
- **锁屏与灵动岛实时活动**：启动角色后，在「实时活动」选择时长并开启限时陪伴；支持灵动岛的设备将同步显示倒计时。

更多说明见[使用手册](docs/user-guide.md)、[设备同步](docs/user-guide.md#设备同步)与[问题排查](docs/user-guide.md#问题排查)。

> **从旧版迁移**：更换应用标识（Bundle ID）后，系统会为新版分配独立的应用与 App Group 存储空间。请保留旧应用，先将所需数据同步到可信设备，再为新版重新配对；核对角色、聊天记录、模型密钥和小组件后再移除旧成员。仅保存在旧应用中的本地数据不会自动迁移。

## 开发快速上手

开发环境需要 macOS、支持当前部署目标的 Xcode 以及 iOS 27.3 或更高版本的模拟器。仓库包含主应用、`CompanionWidgets` 小组件扩展及跨端对照测试脚本。

```sh
git clone https://github.com/Time-Inside-Studio/desket-pocket-apple.git
cd desket-pocket-apple
open desket-pocket-ios.xcodeproj
```

在 Xcode 中选择 `desket-pocket-ios` 方案与 iPhone 或 iPad 模拟器，按 `⌘R` 运行。首次启动进入「我的空间」，将测试角色包放入模拟器的「文件」目录即可导入验证。

真机签名（`Local.xcconfig`）、App Groups、内置脚本更新及跨端对照测试（`./Tests/run.sh`）见[开发指南](docs/contributing/README.md)。

## 相关仓库

| 仓库 | 说明 |
| --- | --- |
| [desket](https://github.com/Time-Inside-Studio/desket) | Windows 与 macOS 桌面客户端（含资源包制作工具） |
| [desket-core](https://github.com/Time-Inside-Studio/desket-core) | 跨端共享的 TypeScript 核心库 |
| [desket-pocket-android](https://github.com/Time-Inside-Studio/desket-pocket-android) | Android 客户端 |
