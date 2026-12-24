<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/logo/desket-pocket-b1-framed-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="docs/assets/logo/desket-pocket-b1-framed-light.png">
  <img src="docs/assets/logo/desket-pocket-b1-framed-light.png" height="72" alt="Desket Pocket">
</picture>

### for Apple

[简体中文](README.md) · English

Native Apple client for Desket Pocket (SwiftUI + JavaScriptCore), currently targeting iPhone and iPad. Supports importing v4 character packages (`.petpkg`), offline and online chat, wardrobe switching, in-app mini companion, Home Screen widgets, Lock Screen Live Activities, and multi-device sync.

[Quick Start](#quick-start) · [Platform Features](#platform-features) · [Development](#development) · [Related Repositories](#related-repositories)

</div>

> This repository was renamed from `desket-pocket-ios` to `desket-pocket-apple`. The Xcode project file and primary scheme currently remain `desket-pocket-ios.xcodeproj` and `desket-pocket-ios`.

## Quick Start

Prepare a v4 character package (`.petpkg`) stored in the system **Files** app. To build and run from source, see [Development](#development).

1. **Import a package**. On the home screen, tap import from Files, pick a `.petpkg` archive, and review its source, version, and signature before installing. When trusting a publisher for the first time, verify the public key fingerprint through an independent channel.
2. **Launch a character**. Open the character library, select an installed character, and launch it. Tap the character artwork to trigger built-in lines, and use the top-right companion menu for wardrobe, backgrounds, and daily interactions.
3. **Configure online chat (optional)**. Open **Manage → Connections & Models**, enter an HTTPS API endpoint and API key, and save. Enable online text chat, fetch or enter a model name, save, and run the model test before chatting.

## Platform Features

- **In-app mini companion**: Enable the mini companion in Settings and choose between the bottom bar or floating character mode to keep the character visible while browsing other tabs.
- **Home Screen widgets**: Enable companion state sharing in Settings, then add the Desket Pocket widget from the system widget gallery.
- **Lock Screen & Dynamic Island Live Activities**: After launching a character, start a timed companion session under Live Activities to display the countdown on the Lock Screen and Dynamic Island (on supported devices).

See the [User Guide](docs/user-guide.md), [Device Sync](docs/user-guide.md#设备同步), and [Troubleshooting](docs/user-guide.md#问题排查) (Chinese) for details.

> **Migrating from older builds**: Changing the Bundle ID assigns a separate app container and App Group storage. Keep the older app installed, sync required data to a trusted peer first, then pair the new build and verify characters, chats, model keys, and widgets before removing the old device entry. Data stored only on the old app is not migrated automatically.

## Development

Requires macOS, Xcode supporting the current deployment target, and an iOS 27.3+ simulator. The repository includes the main app, the `CompanionWidgets` extension, and cross-platform parity tests.

```sh
git clone https://github.com/Time-Inside-Studio/desket-pocket-apple.git
cd desket-pocket-apple
open desket-pocket-ios.xcodeproj
```

Select the `desket-pocket-ios` scheme and an iPhone or iPad simulator in Xcode, then press `⌘R`. Place a test `.petpkg` file into the simulator's Files directory to import and test.

See the [Contributing Guide](docs/contributing/README.md) (Chinese) for device signing (`Local.xcconfig`), App Groups, updating bundled scripts, and running cross-platform parity tests (`./Tests/run.sh`).

## Related Repositories

| Repository | Description |
| --- | --- |
| [desket](https://github.com/Time-Inside-Studio/desket) | Desktop client for Windows and macOS (includes package authoring tools) |
| [desket-core](https://github.com/Time-Inside-Studio/desket-core) | Shared TypeScript core library |
| [desket-pocket-android](https://github.com/Time-Inside-Studio/desket-pocket-android) | Android client |
