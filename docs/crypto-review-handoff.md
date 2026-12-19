# Cryptography review handoff for libwallet 0.5.20

This packet identifies the components and binaries a reviewer should receive. Use the [mobile release record](mobile-release-assurance.md) for device behavior, release decisions and follow-up owners. **Independent assessment remains pending.**

## Reference inputs

| Component | Reference |
| --- | --- |
| Tibane source baseline | The commit that moves the app to libwallet 0.5.20, on top of [Build 100, commit aa56bb8](https://github.com/TibaneLabs/TibaneApp/tree/aa56bb8a53810f5d58e0ab39055ccfb924bf08c8). Use the build commit that follows it for a store candidate. |
| Upstream source | [KarpelesLab/libwallet at 7b21bda](https://github.com/KarpelesLab/libwallet/tree/7b21bda57572a0f5f53519e1acb7a49425e9d565), tag v0.5.20 |
| [Pub package](https://pub.dev/packages/libwallet/versions/0.5.20) | The [app lockfile](../pubspec.lock) pins the archive SHA-256 to `556f8de3afe63d701b607de96d082ab732c59bc924274f88595e53061005880d`. |
| Published native manifest | The resolved package's `native_checksums.json` has SHA-256 `a7925348ba7e73fcf0b656e78c7780b0c29b7ad136716a30e32edc92890a51b5`. The [build hook](https://github.com/KarpelesLab/libwallet/blob/7b21bda57572a0f5f53519e1acb7a49425e9d565/dart/hook/build.dart) describes how the published package supplies these pins. |
| [Rust lockfile](https://github.com/KarpelesLab/libwallet/blob/7b21bda57572a0f5f53519e1acb7a49425e9d565/rust/Cargo.lock) | SHA-256 `b42ecb0912531c9a656e9f739f1c0cc9b58818e4b1a6b89c4538ee6e74ff0179`. Its 150 records include purecrypto 0.10.7, bottlers 0.1.5, tsslib 0.2.18 and outscript 0.2.8 and 0.4.2. Record the actual target and enabled features separately. |
| [iOS pod lock](../ios/Podfile.lock) | libwallet 0.5.20, spec checksum `882484a8e8b423831aaf4cb772df9b620bf1fdfd`. The device static archive and final signed build have separate identities. |

## Generate evidence offline

Use Python 3.11 or later, Git, a complete local clone of each repository and an app checkout with dependencies already resolved. The [inventory tool](../scripts/libwallet_inventory.py) reads local inputs only. Run it at the app root. Store output outside the checkout so the report itself cannot change the clean-tree indicator.

```sh
python3 -B scripts/test_libwallet_inventory.py
python3 scripts/libwallet_inventory.py --source ../libwallet > ../tibane-source.json
```

The default checks cover the app constraint, the resolved package version, Pub lock and pod lock pins, and the published native manifest digest. The JSON includes the selected Pub components and app input hashes. With `--source`, Git reads the pinned upstream commit regardless of its current branch. The tool compares the upstream Dart manifest, hook, library and mobile integration files with the resolved package and inventories the Rust lockfile. This comparison covers the 88 source files present under those upstream paths. The release-generated manifest is checked separately.

Supply `--pub-archive PATH` to hash the original Pub archive directly. Use `--ios-input PATH` for the unlinked device slice `liblibwallet-ios-arm64.a`. Retain the Xcode link record and signed artifact digest separately. A null result means the corresponding input was omitted.

For a universal Android APK, use the SDK and NDK from the build. The following example uses the paths from the Linux debug build. Set `ANDROID_HOME` to the installed SDK directory. Select the matching variant and host toolchain paths for a release.

```sh
python3 scripts/libwallet_inventory.py --source ../libwallet \
  --apk build/app/outputs/flutter-apk/app-debug.apk \
  --android-inputs build/app/intermediates/flutter/debug/native_assets/jniLibs/lib \
  --aapt "$ANDROID_HOME/build-tools/36.0.0/aapt" \
  --llvm-strip "$ANDROID_HOME/ndk/28.2.13676358/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-strip" \
  > ../tibane-android.json
```

The tool checks the package ID and version against the app, checks each unstripped ABI input against the published pin, and compares the packaged bytes with either the input or a fresh `llvm-strip --strip-unneeded` result. It records the APK and tool hashes. A mismatch exits with an error. Keep the input files for any investigation. Split APKs and app bundles require separate packaging evidence.

### Observed debug build

A local universal debug APK, built on macOS from the libwallet 0.5.20 change before the build-number bump, reported `net.tibane.tibaneapp` version 0.1.14+100 and had SHA-256 `13d7f7e09eda30f482e712aef39c0b3527a752ae9a567c8ce26f8386eac301ec`. It used the macOS (`darwin-x86_64`) NDK 28.2.13676358 `llvm-strip` and build-tools 36.0.0 `aapt`. All three stripped outputs matched the corresponding APK entry.

| ABI | Input SHA-256 | Packaged SHA-256 |
| --- | --- | --- |
| arm64-v8a | `233b5e39b073350d122bb326ef0cb7c81369d5aa5c65cdba6985a937056eb647` | `e9a50aaff6062b86cebf0a7cea9e0e63142461a2c111ba856712ff3b30844a47` |
| armeabi-v7a | `fe4b3b2ac71a8d6f70d02a30e1a469b70b9b347dffa95797d69df6de42e1e847` | `fb26a57c6c55a0027b9a8d29bcef649fc235d1c698a6805938a42ae67300f37e` |
| x86_64 | `e2eacb3c510c080de6521fc87164b452a36b190e78cc2f786fec928d08305df3` | `e2c9c8e2174747356c25005a50e3559877a4330a79f0dc43ed1336a4c57fdd18` |

The separately downloaded [Pub archive](https://pub.dev/api/archives/libwallet-0.5.20.tar.gz) matched the lockfile hash above. The [iOS ARM64 archive](https://github.com/KarpelesLab/libwallet/releases/download/v0.5.20/liblibwallet-ios-arm64.a) matched the native manifest SHA-256 `f4960cb310b83305b0142314786030deeba93cb94c0c81052300b7c83153cecd`. Confirm the actual device build links that input when reviewing its signed artifact.

The source revision in each report identifies the checkout at measurement time. Bind the actual candidate to its source with a clean build record from CI, including commit, toolchain, target features, package provenance and signing identity. These measurements leave the provenance of any future store build and the relationship between the upstream Rust source and its published binary to be verified.

## Independent reviewer brief

1. **Signing and key lifecycle.** Cover key creation and derivation, sealing and recovery, threshold signing, device authorization and transaction encoding. Account for both outscript versions in the lockfile. Identify which components are actually linked for each target. Use [libwallet's stated review scope](https://github.com/KarpelesLab/libwallet/blob/v0.5.20/docs/wallet-security-framework.md#g15-third-party-crypto-audit) as context.
2. **App integration.** Trace responsibility across [signing policy](../lib/services/wallet/signing.dart), [device storage](../lib/services/wallet/secure_keystore.dart), [biometric authorization](../lib/services/wallet/normal_wallet_biometrics.dart), Dart bindings and platform code. Include the relationship between the user-approved transaction and its final native representation.
3. **Evidence and conclusions.** Provide the reviewer with the exact source references, JSON reports, retained build inputs and restricted build records. Request a signed or otherwise attributable report listing independence, scope, exclusions, component revisions, artifact hashes, conclusions and any items requiring follow-up. Track the review of any revised candidate separately.

Use synthetic fixtures only. Exclude user wallet data, private signing material, backups and credentials from the handoff. When libwallet changes, review the new source, package and native pins together before updating the inventory tool.
