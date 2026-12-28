# LocalMedia

Isolated iOS development scaffold. P1 is **not started** and requires both the Master Decision and Master Task before implementation.

- Swift + SwiftUI; iOS deployment target **16.0**.
- Preferred and CI-pinned toolchain: **Xcode 16.4**, **Swift compiler 6.1.2**, **iOS SDK 18.5**.
- Swift language mode is `6.0` (the Xcode setting for Swift 6, distinct from the compiler patch version).
- No third-party runtime or build dependencies; no FFmpeg.
- MiniCC environments, repositories, and workflows must not be used or modified.

## Build

On a Mac with Xcode 16.4:

```sh
DEVELOPER_DIR=/Applications/Xcode_16.4.app/Contents/Developer bash scripts/build-unsigned.sh
```

Open `LocalMedia.xcodeproj` and select the shared `LocalMedia` scheme for local Xcode development. The initial app only displays its name to allow build validation. Bundle identifier `com.localmedia.app` is provisional for setup.

## GitHub Actions

`.github/workflows/ios-unsigned.yml` builds on `macos-15` for pushes and pull requests to `main`, plus manual dispatch. It verifies the exact toolchain and fails explicitly if unavailable; it does not install a replacement. No signing secrets or certificates are needed.

The artifact contains `LocalMedia-unsigned.ipa` and its SHA-256 checksum. This unsigned package needs appropriate signing and provisioning before installation on a physical device; it is not an App Store distribution package.

## Setup status

The current Cloud workspace is Linux and has no Xcode/iOS SDK. Build validation must occur in GitHub Actions or on a Mac. Repository creation was blocked by the current GitHub integration's `createRepository` permission. Until a private remote is created and this scaffold is pushed, CI has not run and no IPA has been produced.
