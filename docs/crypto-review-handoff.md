# Cryptography review handoff for libwallet 0.5.19

This packet identifies the components and binaries a reviewer should receive. Use the [mobile release record](mobile-release-assurance.md) for device behavior, release decisions and follow-up owners. **Independent assessment remains pending.**

## Reference inputs

| Component | Reference |
| --- | --- |
| Tibane source baseline | [Build 99, commit cfbda11](https://github.com/TibaneLabs/TibaneApp/tree/cfbda11ab14b00065ccf2f5f5e7c334fd5307750), app version 0.1.14+99 |
| Upstream source | [KarpelesLab/libwallet at 66634a5](https://github.com/KarpelesLab/libwallet/tree/66634a5e56972495b27a164e5535739abecad8d8), tag v0.5.19 |
| [Pub package](https://pub.dev/packages/libwallet/versions/0.5.19) | The [app lockfile](../pubspec.lock) pins the archive SHA-256 to `3232ba2cf343be4364a808eca4fae2c6bbd87231948e1752c5e9d93e2f94bf85`. |
| Published native manifest | The resolved package's `native_checksums.json` has SHA-256 `9ddde7162b6cf514dbc9281a47ff3afa49f536d22d16296ce352a6e39db0d46b`. The [build hook](https://github.com/KarpelesLab/libwallet/blob/66634a5e56972495b27a164e5535739abecad8d8/dart/hook/build.dart) describes how the published package supplies these pins. |
| [Rust lockfile](https://github.com/KarpelesLab/libwallet/blob/66634a5e56972495b27a164e5535739abecad8d8/rust/Cargo.lock) | SHA-256 `38e1a74921574aecf64df75ecb21c996e888d615050dfd9baaeacda1e1752431`. Its 150 records include purecrypto 0.10.7, bottlers 0.1.5, tsslib 0.2.18 and outscript 0.2.8 and 0.4.2. Record the actual target and enabled features separately. |
| [iOS pod lock](../ios/Podfile.lock) | libwallet 0.5.19, spec checksum `cfca70d676e0cfa95d2fbc6554cb8ad2820d99ce`. The device static archive and final signed build have separate identities. |

## Generate evidence offline

Use Python 3.11 or later, Git, a complete local clone of each repository and an app checkout with dependencies already resolved. The [inventory tool](../scripts/libwallet_inventory.py) reads local inputs only. Run it at the app root. Store output outside the checkout so the report itself cannot change the clean-tree indicator.

```sh
python3 -B scripts/test_libwallet_inventory.py
python3 scripts/libwallet_inventory.py --source ../libwallet > ../tibane-source.json
```

The default checks cover the app constraint, the resolved package version, Pub lock and pod lock pins, and the published native manifest digest. The JSON includes the selected Pub components and app input hashes. With `--source`, Git reads the pinned upstream commit regardless of its current branch. The tool compares the upstream Dart manifest, hook, library and mobile integration files with the resolved package and inventories the Rust lockfile. This comparison covers the 86 source files present under those upstream paths. The release-generated manifest is checked separately.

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

The local universal debug APK reported `net.tibane.tibaneapp` version 0.1.14+99 and had SHA-256 `a561afd398845a813c03338d46d31d0b206c3761633cb8d8e0fcd786601cf003`. All three stripped outputs matched the corresponding APK entry.

| ABI | Input SHA-256 | Packaged SHA-256 |
| --- | --- | --- |
| arm64-v8a | `389289ed63082faa06a7c44f5999ac3d895b53e4b95f30feb27ad7c408d217cb` | `585c9ce2f479bb03b5f1b583e7f1e5d6c464649f2cd1a45e55cb984a6a4d9e53` |
| armeabi-v7a | `b96b39c942fbe21772385830246ef96508f00879eaf35d16497cfa1cc4c0021f` | `b59d4dd74ae80fe8224f4aafcc18982729d3ad9154ffc6d8bcbfc7d62168c2bf` |
| x86_64 | `d47fd24fc5a0bed02bf3f8594067384873d7cc1927bd67e95584003617d2c262` | `9efcfb793c2d628b73b15d47ddbb7d9afa33f75220050db57ed3dd7373b42382` |

The separately downloaded [Pub archive](https://pub.dev/api/archives/libwallet-0.5.19.tar.gz) matched the lockfile hash above. The [iOS ARM64 archive](https://github.com/KarpelesLab/libwallet/releases/download/v0.5.19/liblibwallet-ios-arm64.a) matched the native manifest SHA-256 `3ce8400b8c1450d9bde8af61f754341818ff86802c7154d436efffccd9ffb9d4`. Confirm the actual device build links that input when reviewing its signed artifact.

The source revision in each report identifies the checkout at measurement time. Bind the actual candidate to its source with a clean build record from CI, including commit, toolchain, target features, package provenance and signing identity. These measurements leave the provenance of any future store build and the relationship between the upstream Rust source and its published binary to be verified.

## Independent reviewer brief

1. **Signing and key lifecycle.** Cover key creation and derivation, sealing and recovery, threshold signing, device authorization and transaction encoding. Account for both outscript versions in the lockfile. Identify which components are actually linked for each target. Use [libwallet's stated review scope](https://github.com/KarpelesLab/libwallet/blob/v0.5.19/docs/wallet-security-framework.md#g15-third-party-crypto-audit) as context.
2. **App integration.** Trace responsibility across [signing policy](../lib/services/wallet/signing.dart), [device storage](../lib/services/wallet/secure_keystore.dart), [biometric authorization](../lib/services/wallet/normal_wallet_biometrics.dart), Dart bindings and platform code. Include the relationship between the user-approved transaction and its final native representation.
3. **Evidence and conclusions.** Provide the reviewer with the exact source references, JSON reports, retained build inputs and restricted build records. Request a signed or otherwise attributable report listing independence, scope, exclusions, component revisions, artifact hashes, conclusions and any items requiring follow-up. Track the review of any revised candidate separately.

Use synthetic fixtures only. Exclude user wallet data, private signing material, backups and credentials from the handoff. When libwallet changes, review the new source, package and native pins together before updating the inventory tool.
