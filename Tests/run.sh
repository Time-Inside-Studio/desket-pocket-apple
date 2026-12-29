#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
desktop="${DESKET_DESKTOP:-../desket}"
android="${DESKET_ANDROID:-../desket-pocket-android}"
work=$(mktemp -d)
work=$(cd "$work" && pwd -P)
trap 'rm -rf "$work"' EXIT
for asset in desket-core.js pocket-host.js vendor.json authority.json; do
    cmp "$android/app/src/main/assets/$asset" "desket-pocket-apple/Runtime/$asset"
done
core_sha=$(plutil -extract coreSha256 raw -o - desket-pocket-apple/Runtime/vendor.json)
printf '%s  %s\n' "$core_sha" desket-pocket-apple/Runtime/desket-core.js | shasum -a 256 -c -
for kind in character collection; do
    (
        cd "$desktop"
        KIND="$kind" OUT="$work/$kind.json" bun -e '
            const dir = process.cwd() + "/docs/package-examples/" + process.env.KIND;
            await Bun.write(process.env.OUT, JSON.stringify({ format: "pet-package-manager-project",
                version: 1, source: dir + "/payload", manifest: await Bun.file(dir + "/manifest.json").json() }));'
        bun tools/manage-packages.cts pack --project="$work/$kind.json" --output="$work/$kind.petpkg"
    )
done
signed_archives=()
for index in {1..5}; do
    DESKET_TEST_SIGNING_KEY="$work/test-key-$index.pem" bun -e '
        import { generateKeyPairSync } from "node:crypto";
        const { privateKey } = generateKeyPairSync("ed25519");
        await Bun.write(process.env.DESKET_TEST_SIGNING_KEY, privateKey.export({ format: "pem", type: "pkcs8" }));'
    (
        cd "$desktop"
        bun tools/manage-packages.cts pack --project="$work/character.json" --output="$work/signed-$index.petpkg" --key="$work/test-key-$index.pem" --key-id=example.key > /dev/null
    )
    signed_archives+=("$work/signed-$index.petpkg")
done
xcrun swiftc desket-pocket-apple/Runtime/*.swift desket-pocket-apple/ModelService.swift CompanionShared/WidgetAvatarMode.swift Tests/main.swift -o "$work/check"
"$work/check" "$work/character.petpkg" "$work/collection.petpkg" "${signed_archives[@]}"
xcrun swiftc desket-pocket-apple/Runtime/*.swift Tests/PackageReceiving.swift -o "$work/receiving"
"$work/receiving" "$work/character.petpkg" "$work/collection.petpkg"
if [[ -f "$desktop/dist/runtime/platform/pocket-sync.cjs" ]]; then
    mkdir "$work/desktop"
    xcrun swiftc desket-pocket-apple/Runtime/*.swift desket-pocket-apple/ModelService.swift Tests/Loopback.swift -o "$work/loopback"
    "$work/loopback" "$desktop" "$work/desktop" "${signed_archives[0]}" "$work/collection.petpkg"
fi
