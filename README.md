<div align="center">

<img src="docs/assets/logo/desket-pocket-b1-framed-bg-light.png" height="80" alt="Desket Pocket">

### for Apple

Desket Pocket 的 Apple 平台原生客户端，面向 iPhone 与 iPad 打造流畅的移动端角色陪伴体验

**简体中文** · [English](README.en.md)

[![Platform](https://img.shields.io/badge/platform-iPhone%20%7C%20iPad-1D1815?style=flat-square)](#获取与安装)
[![Stack](https://img.shields.io/badge/stack-SwiftUI%20%C2%B7%20JavaScriptCore-4A423C?style=flat-square)](#从源码构建)
[![License](https://img.shields.io/badge/license-MITNC--1.0-1D1815?style=flat-square)](LICENSE)

[功能](#功能) · [获取与安装](#获取与安装) · [快速上手](#快速上手) · [从源码构建](#从源码构建)

</div>

## 功能

- **原生 SwiftUI 体验**：基于 SwiftUI 与 JavaScriptCore 构建，适配 iPhone 窄屏、iPad 分栏、深浅色外观、动态字体与 VoiceOver 辅助功能。
- **应用内迷你陪伴**：在「设置 → 陪伴与交互 → 应用内迷你陪伴」中开启「底部陪伴栏」或可拖动、贴边探头的「悬浮角色」，浏览对话记录与档案时角色持续陪伴。
- **主屏幕小组件与灵动岛限时陪伴**：开启共享陪伴状态后可添加主屏幕小组件；启动角色后可开启 30 / 60 分钟限时陪伴，在锁屏与支持灵动岛的设备上实时显示倒计时。
- **衣柜换装与背景定制**：可视化试穿服装、配饰、姿态与表情并按住对比；支持跟随角色、指定合集或相册图片作为应用背景，提供流畅 / 均衡 / 省电三档省电与流畅度设置。
- **离线台词与在线 AI 聊天**：本地互动、台词与换装离线可用；接入兼容 OpenAI 协议的 AI 聊天服务后，解锁逐字显示回复、长期记忆、背景资料（世界书）、对话辅助、主动关心与 2–4 人群聊。
- **点对点设备同步与钥匙串保护**：通过配对码与 Desket 桌面端或 Android 端组成设备组，在局域网（Bonjour）或 Tailscale 下点对点同步数据；访问密钥由系统 Keychain 保护，资源包经 Ed25519 来源验证。

## 获取与安装

当前可通过 Xcode 从源码编译安装到模拟器或真机，后续发行包将发布于 [GitHub Releases](https://github.com/Time-Inside-Studio/desket-pocket-apple/releases)。

| 平台 | 运行要求 | 说明 |
| --- | --- | --- |
| iPhone / iPad | iOS / iPadOS（当前工程部署目标 27.3+） | 仓库包含主应用与 `CompanionWidgets` 小组件扩展 |

**仓库更名说明**

本仓库已从 `desket-pocket-ios` 更名为 `desket-pocket-apple`。当前 Xcode 工程文件与主构建方案仍沿用 `desket-pocket-ios.xcodeproj` 和 `desket-pocket-ios`。

**从旧版迁移**

更换应用标识（Bundle ID：`app.desket.pocket`）后，系统会为新版分配独立的应用与 App Group 存储空间。请保留旧应用，先将所需数据同步到可信设备，再为新版重新配对；核对角色、聊天记录、模型密钥和小组件后再移除旧成员。仅保存在旧应用中的本地数据不会自动迁移。

## 快速上手

使用前请先准备一份保存在系统「文件」中的 v4 角色包（`.petpkg`）。

1. **导入角色包**：在「我的空间」点击「从“文件”导入角色包」，选取 `.petpkg` 文件，核对来源、版本与签名状态后确认安装。首次信任发布者时，先通过独立渠道核对作者指纹。
2. **启动角色**：打开「角色库」，选择已安装的角色并点击「启动角色」。进入陪伴页后，轻触立绘可触发内置本地台词，点击右上角「陪伴菜单」可打开衣柜、切换陪伴背景与执行日常互动。
3. **配置在线聊天（可选）**：在「设置 → 聊天与智能 → AI 聊天服务」填写服务地址与访问密钥并保存，检索或填写聊天模型后执行连通性测试，测试通过即可在陪伴页发送消息。

更多使用说明见[使用手册](docs/user-guide.md)、[设备同步](docs/user-guide.md#设备同步)与[问题排查](docs/user-guide.md#问题排查)。

## 从源码构建

开发环境需要 macOS、支持当前部署目标的 Xcode 以及 iOS 27.3 或更高版本的模拟器。仓库包含主应用、`CompanionWidgets` 小组件扩展及跨端对照测试脚本。

```sh
git clone https://github.com/Time-Inside-Studio/desket-pocket-apple.git
cd desket-pocket-apple
open desket-pocket-ios.xcodeproj
```

在 Xcode 中选择 `desket-pocket-ios` 方案与 iPhone 或 iPad 模拟器，按 `⌘R` 运行。首次启动进入「我的空间」，将测试角色包放入模拟器的「文件」目录即可导入验证。

| 任务 | 方式 / 命令 | 说明 |
| --- | --- | --- |
| 真机签名配置 | 复制 `Configuration/Local.xcconfig.example` 为 `Local.xcconfig` | 填写 `DEVELOPMENT_TEAM` 并为应用与小组件启用 App Groups |
| 跨端对照测试 | `./Tests/run.sh` | 需 Bun 与同级 `desket` / `desket-pocket-android` 仓库，校验协议与同步一致性 |

真机签名、App Groups、内置脚本更新及完整测试流程见[开发指南](docs/contributing/README.md)。

## 相关仓库

| 仓库 | 说明 |
| --- | --- |
| [desket](https://github.com/Time-Inside-Studio/desket) | Windows 与 macOS 桌面客户端（含资源包制作工具） |
| [desket-core](https://github.com/Time-Inside-Studio/desket-core) | 跨端共享的 TypeScript 核心库 |
| [desket-pocket-android](https://github.com/Time-Inside-Studio/desket-pocket-android) | Desket Pocket Android 原生客户端 |

## 支持与反馈

给仓库点一个 Star 是支持项目最直接的方式。使用中遇到问题可在应用内「设置 → 帮助与关于 → 问题反馈与诊断」生成脱敏报告，Bug 反馈与功能建议请提交至 [GitHub Issues](https://github.com/Time-Inside-Studio/desket-pocket-apple/issues)。

## 许可证

本项目自有代码采用 [MIT + NO CLAUDE License (MITNC-1.0)](LICENSE)。随项目提供的第三方组件及资源分别适用其各自的许可条款。
