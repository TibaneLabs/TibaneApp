# Tibane mobile release evidence

Use a fresh copy of this template for each release candidate. The [source review](wallet-security-framework.md) maps Tibane to [Coinspect’s controls][wsc] and [benchmark][wsb]. Every result below starts **pending**, including device outcomes and independent review.

## Identify the candidate

| Record | Value |
| --- | --- |
| Version, build number, Git commit and release owner | |
| Signed Android artifact, SHA-256 and distribution channel | |
| Signed iOS archive, SHA-256 and distributed build identifier | |
| Flutter, Dart, locked libwallet package and bundled native versions per platform | |
| Build configuration, enabled features and changes since the last review | |
| Automated checks, results, exclusions and evidence links | |
| Coinspect revision and applicable mobile or shared IDs | |

## Run the Security Center smoke test

Use a dedicated test device or emulator without personal wallets. Flutter installs a test build under the app’s package ID and may replace an existing installation.

```sh
flutter pub get --enforce-lockfile
flutter test --no-pub test/security_center_smoke_test.dart
flutter devices
```

Set `DEVICE_ID` to the identifier of the test device listed by Flutter, then run the mobile test.

```sh
flutter test --no-pub -d "$DEVICE_ID" integration_test/security_center_smoke_test.dart
```

The [shared scenario](../test/helpers/security_center_smoke.dart) opens Security Center from Settings, enables app lock, changes the idle timeout, locks and unlocks the UI, and declines a sample site connection after checking the displayed permissions. It uses simulated authentication, in-memory preferences, system fonts and a disconnected wallet.

For build 99, the debug APK opened to onboarding offline on an Android 14 x86_64 emulator. The separate integration build passed the scenario on that emulator. Leave signed release, physical device and benchmark results pending until verified separately.

## Record actual device behavior

Use physical devices with signed builds and disposable, unfunded test wallets. Include both fresh installations and upgrades from the previous release. Use test data only. Keep recovery screens, wallet identifiers, backups, credentials and unredacted logs out of recordings and reports. Record sensitive-screen observations in words.

| Area | Acceptance criteria | Android | iOS |
| --- | --- | --- | --- |
| Lock and authentication | The selected policy is clear on first use. Manual lock, inactivity, app switching and return from the background match the setting. Cancellation leaves protected content covered. Check device authentication and transaction consent separately. | Pending | Pending |
| Connection consent | The embedded browser and WalletConnect each identify the requesting party, selected accounts and requested permissions. Users can decline, review and revoke connections. | Pending | Pending |
| Signing and spending | The screen explains the action, account, network, recipient or spender, amount, fees and net result where available. Check unlimited allowances and their management separately from site connections. Confirm that users can review the full message and decline. | Pending | Pending |
| Direct sends | The full address, resolved name if present, recipient history and warnings agree with the fixture. Unknown history and unavailable quotes are clear. A simulated failure prevents confirmation. | Pending | Pending |
| Privacy | Verify the visible result of screen capture, recording, app switcher previews and clipboard choices on recovery screens. Record platform limitations and user guidance. Check that the data inventory covers diagnostics, external media, network services and the published privacy disclosures. | Pending | Pending |
| Backup and recovery | Record the local backup status, device or cloud backup availability, recovery and signing readiness separately. Repeat for each supported wallet type and applicable account group. | Pending | Pending |
| Security Center | Displayed statuses match the active wallet and device settings. Each action opens the intended management screen. Unavailable evidence is distinguished from a positive result. | Pending | Pending |

For recovery, compare expected accounts and network selections after restoring disposable fixtures on a separate installation. Distinguish recovery phrases, imported keys and threshold wallets (MPC). Record any additional device activation or recovery contact required for MPC. A matching local backup alone cannot establish that another device can recover the wallet. For external wallets, record which steps the provider owns.

Attach a copy of the [Coinspect mobile evidence worksheet](coinspect-mobile-evidence.md) to the release record. Repeat the relevant rows for supported locales and accessible text sizes. For each applicable benchmark ID, keep one record per distinct platform, wallet type and transport. Use **Pending**, **Met**, **Needs work** or **Not applicable**. Explain exclusions and identify the owner of each follow-up.

| ID or feature | OS, device, locale | Wallet, transport, lock setting | Expected and observed outcome | Status, evidence and reviewer | Follow-up |
| --- | --- | --- | --- | --- | --- |
| | | | | Pending | |

## Independent review

Use the [cryptography review handoff](crypto-review-handoff.md) to generate an inventory for the exact candidate. Give the reviewer the source revisions, dependency lockfiles, native build provenance, architecture and supported wallet types. Use the [libwallet 0.5.20 assessment][libwallet] as background and identify any differences in the candidate.

Request a written assessment covering these responsibilities.

- **Cryptography** — Identify the versions and independent assurance for key generation, derivation, encrypted storage, signing, threshold protocols and recovery formats. Include the components [libwallet recommends for independent review][crypto].
- **Mobile integration** — Document which component owns device authentication, platform storage, key lifecycle, consent, signing and recovery. Confirm that reviewed actions and the requests handed to the signing component agree.
- **Privacy and operations** — Review data flows, release provenance, external dependencies and ownership of incident communication. Refer to [Tibane’s reporting policy](../SECURITY.md) for private coordination.

Record the reviewer’s independence, review dates, covered revisions, exclusions, conclusions, follow-up owners and evidence of resolution. A passing regression suite or an earlier dependency review cannot establish an independent review of this candidate.

## Release decision

Record the release owner, decision date, artifact identifiers, outstanding work, accepted limitations and reasons. Keep evidence in an access-controlled location. Limit public claims to the builds and outcomes actually assessed.

[wsc]: https://github.com/coinspect/wallet-security-framework/tree/9b707066ffb37182683bd4e36f19cfd891694a54/WSC
[wsb]: https://github.com/coinspect/wallet-security-framework/tree/9b707066ffb37182683bd4e36f19cfd891694a54/WSB
[libwallet]: https://github.com/KarpelesLab/libwallet/blob/v0.5.20/docs/wallet-security-framework.md
[crypto]: https://github.com/KarpelesLab/libwallet/blob/v0.5.20/docs/wallet-security-framework.md#g15-third-party-crypto-audit
