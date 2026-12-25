<div align="center">

<img src="docs/assets/logo/desket-pocket-b1-framed-bg-light.png" height="80" alt="Desket Pocket">

### for Apple

Native Apple client bringing desktop pets and deep roleplay (RP) to iPhone and iPad, with fan-made packages, seamless sync, and native low overhead

[简体中文](README.md) · **English**

[![Platform](https://img.shields.io/badge/platform-iPhone%20%7C%20iPad-1D1815?style=flat-square)](#download)
[![Stack](https://img.shields.io/badge/stack-SwiftUI%20%C2%B7%20JavaScriptCore-4A423C?style=flat-square)](#architecture-and-engineering)
[![License](https://img.shields.io/badge/license-MITNC--1.0-1D1815?style=flat-square)](LICENSE)

[Experience](#experience) · [Architecture and Engineering](#architecture-and-engineering) · [Download](#download) · [Quick Start](#quick-start) · [Build from Source](#build-from-source)

</div>

## Experience

Designed for everyday companionship on iPhone and iPad, with no technical background needed:

- **Desktop pets & roleplay (RP) on the go**: Combines interactive visual companionship with rich roleplay on iPhone and iPad. Try on outfits with hold-to-compare, customize app backdrops, keep characters visible via the in-app mini companion (docked bottom bar or draggable floating character), check status on Home Screen widgets, and run timed companion countdowns on the Lock Screen and Dynamic Island. Built-in lines work offline; connect an AI chat service for long-term memory, worldbooks, chat assist, proactive care, and 2–4 character group chats.
- **Carry fan-made character packages effortlessly**: Import `.petpkg` character and collection packages created on [Desket desktop](https://github.com/Time-Inside-Studio/desket) (via the Character Editor or AI-assisted authoring workflow) directly from the Files app to enjoy full artwork, outfits, and lore anywhere.
- **Seamless cross-device sync**: Pair with Desket desktop or Android clients using a pairing code to sync packages, chats, long-term memories, preferences, and outfits peer-to-peer over LAN or private networks. Switch devices seamlessly with no public cloud relay.

## Architecture and Engineering

For developers exploring native Apple integration, efficiency, and cross-platform architecture:

- **Pure SwiftUI & low resource footprint**: Built natively with **SwiftUI** and Apple system frameworks (no cross-platform UI wrapper), adapting cleanly to iPhone, iPad split views, Light/Dark appearance, Dynamic Type, VoiceOver, WidgetKit, and Live Activities. Smooth / Balanced / Power Saving schedules keep memory and power usage modest, and API keys are protected in the system Keychain.
- **Unified Core architecture & extensibility**: Embeds the same [`@desket/core`](https://github.com/Time-Inside-Studio/desket-core) engine shared with desktop and Android inside system JavaScriptCore, driving the native player and `CompanionWidgets` extension via Host Protocol v1 and Presentation IR / Plan. Combined with Bonjour / Tailscale discovery and Ed25519 signature verification, behavior and `.petpkg` v4 packages remain consistent and extensible across platforms.

## Download

Currently built and installed from source via Xcode for simulators and devices; prebuilt releases will be published on [GitHub Releases](https://github.com/Time-Inside-Studio/desket-pocket-apple/releases).

| Platform | Requirements | Notes |
| --- | --- | --- |
| iPhone / iPad | iOS / iPadOS (current project deployment target 27.3+) | Includes the main app and the `CompanionWidgets` widget extension |

**Repository rename note**

This repository was renamed from `desket-pocket-ios` to `desket-pocket-apple`. The Xcode project file and primary scheme currently remain `desket-pocket-ios.xcodeproj` and `desket-pocket-ios`.

**Migrating from older builds**

Changing the Bundle ID (`app.desket.pocket`) assigns a separate app container and App Group storage. Keep the older app installed, sync required data to a trusted peer first, then pair the new build and verify characters, chats, model keys, and widgets before removing the old device entry. Data stored only on the old app is not migrated automatically.

## Quick Start

Prepare a v4 character package (`.petpkg`) stored in the system **Files** app.

1. **Import a package**: On the home screen, tap import from Files, pick a `.petpkg` archive, and review its source, version, and signature before installing. When trusting a publisher for the first time, verify the publisher fingerprint through an independent channel.
2. **Launch a character**: Open the character library, select an installed character, and launch it. Tap the character artwork to trigger built-in lines, and use the top-right companion menu for wardrobe, backgrounds, and daily interactions.
3. **Configure online chat (optional)**: Open **Settings → Chat & Intelligence → AI chat service**, enter your service URL and API key, save, pick or enter a chat model, and run the connection test before chatting.

See the [User Guide](docs/user-guide.md), [Device Sync](docs/user-guide.md#设备同步), and [Troubleshooting](docs/user-guide.md#问题排查) (Chinese) for details.

## Build from Source

Requires macOS, Xcode supporting the current deployment target, and an iOS 27.3+ simulator. The repository includes the main app, the `CompanionWidgets` extension, and cross-platform parity tests.

```sh
git clone https://github.com/Time-Inside-Studio/desket-pocket-apple.git
cd desket-pocket-apple
open desket-pocket-ios.xcodeproj
```

Select the `desket-pocket-ios` scheme and an iPhone or iPad simulator in Xcode, then press `⌘R`. Place a test `.petpkg` file into the simulator's Files directory to import and test.

| Task | How / Command | Notes |
| --- | --- | --- |
| Device signing | Copy `Configuration/Local.xcconfig.example` to `Local.xcconfig` | Set `DEVELOPMENT_TEAM` and enable App Groups for both app and widget targets |
| Cross-platform parity tests | `./Tests/run.sh` | Requires Bun and sibling `desket` / `desket-pocket-android` checkouts |

See the [Contributing Guide](docs/contributing/README.md) (Chinese) for device signing, App Groups, updating bundled scripts, and test workflows.

## Related Repositories

| Repository | Description |
| --- | --- |
| [desket](https://github.com/Time-Inside-Studio/desket) | Desktop client for Windows and macOS (includes package authoring tools) |
| [desket-core](https://github.com/Time-Inside-Studio/desket-core) | Shared TypeScript core library |
| [desket-pocket-android](https://github.com/Time-Inside-Studio/desket-pocket-android) | Native Android client for Desket Pocket |

## Support

Starring the repository is the easiest way to support the project. Export a privacy-redacted diagnostic report inside the app under **Settings → Help & About → Feedback & Diagnostics**, and report bugs or feature requests on [GitHub Issues](https://github.com/Time-Inside-Studio/desket-pocket-apple/issues).

## License

The project’s own code is licensed under the [MIT + NO CLAUDE License (MITNC-1.0)](LICENSE). Third-party components and resources are governed by their respective licenses.
