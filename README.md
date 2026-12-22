<div align="center">

<img src="desket-pocket-ios/Assets.xcassets/desket_icon.imageset/desket_icon.png" width="104" alt="Desket Pocket">

# Desket Pocket for iPhone & iPad

**从「文件」导入喜欢的角色，轻触互动、试穿新造型，或在锁屏上开始一段限时陪伴。**

[使用快速上手](#使用快速上手) · [主屏幕与锁屏](#主屏幕与锁屏) · [开发快速上手](#开发快速上手)

</div>

## 使用快速上手

在 iPhone 或 iPad 上打开 Desket Pocket，准备一份保存在「文件」里的 v4 角色包（`.petpkg`）。如果你下载的是源码，可以先用 [Xcode 运行应用](#开发快速上手)。

1. 在「我的空间」点「从“文件”导入角色包」，选中角色包，核对预览后点「安装」。
2. 打开「角色库」，选择想见的角色，点「启动角色」。轻触立绘即可查看包内台词，右上角「陪伴菜单」可以打开衣柜、切换背景和进行日常互动。
3. 在「设置 → 应用内迷你陪伴」选择「底部陪伴栏」或「悬浮角色」。浏览聊天记录和角色资料时，可以继续看到当前角色。

### 开启在线聊天

在「管理 → 链接与模型」填写 HTTPS 服务地址和 API Key，点「保存」。再开启「在线文字聊天」，填写或检索模型名，保存后点「测试文字聊天模型」。测试成功后，回到陪伴页发一条消息。

### 主屏幕与锁屏

- **主屏幕小组件**。在「设置」开启「共享陪伴状态」，再从系统小组件列表把 Desket Pocket 添加到主屏幕。
- **锁屏倒计时**。启动角色后，在「实时活动」点「开始限时陪伴」并选择时长。支持灵动岛的设备也会在灵动岛显示倒计时。

[使用手册](docs/user-guide.md) · [设备同步](docs/user-guide.md#设备同步) · [问题排查](docs/user-guide.md#问题排查)

> **从旧版迁移**　更换应用标识后，系统会为新版分配独立的应用和共享存储空间。保留旧应用，先将所需数据同步到可信设备，再为新版重新配对。核对角色、记录、模型密钥和小组件后再移除旧成员。仅保存在旧应用中的数据不会自动迁移。

## 开发快速上手

在 Mac 上准备支持当前部署目标的 Xcode 和 iOS 27.3 或更高版本的模拟器。仓库包含主应用、小组件扩展和运行脚本。

```sh
git clone https://github.com/Time-Inside-Studio/desket-pocket-apple.git
cd desket-pocket-apple
open desket-pocket-ios.xcodeproj
```

在 Xcode 里选择 `desket-pocket-ios` 方案和 iPhone 或 iPad 模拟器，按 ⌘R。首次启动进入「我的空间」，把角色包放进模拟器的「文件」后即可试用。

真机签名、App Groups、界面规范和测试见[开发指南](docs/contributing/README.md)。
