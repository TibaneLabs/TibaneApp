# Cryptography review handoff for libwallet 0.5.21

This packet identifies the components and binaries a reviewer should receive. Use the [mobile release record](mobile-release-assurance.md) for device behavior, release decisions and follow-up owners. **Independent assessment remains pending.**

## Reference inputs

| Component | Reference |
| --- | --- |
| Tibane source baseline | The commit that moves the app to libwallet 0.5.21, on top of [Build 101, commit 0ee8891](https://github.com/TibaneLabs/TibaneApp/tree/0ee889123a5351dcc234674d5b2a0eedc60cc095). Use the build commit that follows it for a store candidate. |
| Upstream source | [KarpelesLab/libwallet at 0eb0968](https://github.com/KarpelesLab/libwallet/tree/0eb0968c4ea61c509e667813669967589d013c54), tag v0.5.21 |
| [Pub package](https://pub.dev/packages/libwallet/versions/0.5.21) | The [app lockfile](../pubspec.lock) pins the archive SHA-256 to `ca81a4206e4512d0a14b6848879535a3f009073fc4a7db3c6c3030c14e407894`. |
| Published native manifest | The resolved package's `native_checksums.json` has SHA-256 `51bf442b3961e89a2a7bc024cfedad83d71f4a3277ceea9b146cb92f8264a806`. The [build hook](https://github.com/KarpelesLab/libwallet/blob/0eb0968c4ea61c509e667813669967589d013c54/dart/hook/build.dart) describes how the published package supplies these pins. |
| [Rust lockfile](https://github.com/KarpelesLab/libwallet/blob/0eb0968c4ea61c509e667813669967589d013c54/rust/Cargo.lock) | SHA-256 `135f3f51a798e6e776738bb36bbfd677538b107c259eb6bf27310bfe15bd43af`. Its 150 records include purecrypto 0.10.7, bottlers 0.1.5, tsslib 0.2.18 and outscript 0.2.8 and 0.4.2. Record the actual target and enabled features separately. |
| [iOS pod lock](../ios/Podfile.lock) | libwallet 0.5.21, spec checksum `72c6d15dc65ddd1c0a9843d028b6ee3a6c574282`. The device static archive and final signed build have separate identities. |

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

A local universal debug APK, built on macOS from the libwallet 0.5.21 change before the build-number bump, reported `net.tibane.tibaneapp` version 0.1.14+101 and had SHA-256 `361804703d4a13c839e1d14af3be9563806613155de9a2091555a8be04142c16`. It used the macOS (`darwin-x86_64`) NDK 28.2.13676358 `llvm-strip` and build-tools 36.0.0 `aapt`. All three stripped outputs matched the corresponding APK entry.

| ABI | Input SHA-256 | Packaged SHA-256 |
| --- | --- | --- |
| arm64-v8a | `a0bfcc7db6ae6789f18410d95bc7fadfe451241fe23ef6b0dd39e728794ab14b` | `62039d915e8acf5b2be5c28f6bedb7f0e7523d38c690495666b7a81e525e2f05` |
| armeabi-v7a | `2c393490e651abf8770ff3ae062475836e0d6d1be766cae9121c08ca3395edf8` | `a07f3596b3ea2ce63853d166f0e57dc5306f1b4505237c0ec0dba5da580f137d` |
| x86_64 | `0536fd10c18d7ae968a6ec4f076dd8a06cf6f9fbff9d1ab521ad21f7f46918c5` | `abf0418c1a3d723dd25b8bf72b5c15b0c4f094da274c8f7c17dc62b65bf6f070` |

The separately downloaded [Pub archive](https://pub.dev/api/archives/libwallet-0.5.21.tar.gz) matched the lockfile hash above. The [iOS ARM64 archive](https://github.com/KarpelesLab/libwallet/releases/download/v0.5.21/liblibwallet-ios-arm64.a) matched the native manifest SHA-256 `b493f7d07e6819e340371f23fdf084bd59ed07cf66cf57cfec84773978334991`. Confirm the actual device build links that input when reviewing its signed artifact.

The source revision in each report identifies the checkout at measurement time. Bind the actual candidate to its source with a clean build record from CI, including commit, toolchain, target features, package provenance and signing identity. These measurements leave the provenance of any future store build and the relationship between the upstream Rust source and its published binary to be verified.

## Independent reviewer brief

1. **Signing and key lifecycle.** Cover key creation and derivation, sealing and recovery, threshold signing, device authorization and transaction encoding. Account for both outscript versions in the lockfile. Identify which components are actually linked for each target. Use [libwallet's stated review scope](https://github.com/KarpelesLab/libwallet/blob/v0.5.21/docs/wallet-security-framework.md#g15-third-party-crypto-audit) as context.
2. **App integration.** Trace responsibility across [signing policy](../lib/services/wallet/signing.dart), [device storage](../lib/services/wallet/secure_keystore.dart), [biometric authorization](../lib/services/wallet/normal_wallet_biometrics.dart), Dart bindings and platform code. Include the relationship between the user-approved transaction and its final native representation.
3. **Evidence and conclusions.** Provide the reviewer with the exact source references, JSON reports, retained build inputs and restricted build records. Request a signed or otherwise attributable report listing independence, scope, exclusions, component revisions, artifact hashes, conclusions and any items requiring follow-up. Track the review of any revised candidate separately.

Use synthetic fixtures only. Exclude user wallet data, private signing material, backups and credentials from the handoff. When libwallet changes, review the new source, package and native pins together before updating the inventory tool.
