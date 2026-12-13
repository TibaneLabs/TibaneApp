# Tibane mobile wallet • Coinspect control review

**14 December 2026 · [Tibane 0.1.14+98][app] (source revision `ca440e9`) · [libwallet 0.5.19][lw] · [Coinspect revision 9b70706][wsf]**

## Build 99 update

[Source revision eb584b5](https://github.com/TibaneLabs/TibaneApp/tree/eb584b5bb36e5c0cfcec755f089d4303b025a18a) adds **Settings → Security Center**. The tables below retain the build 98 baseline and its original test results. The following evidence supplements that review.

| Area | Behavior in build 99 | Verification boundary |
| --- | --- | --- |
| WSC 3.1 and 3.4 | The [Security Center](../lib/screens/settings/security_center_screen.dart) shows the configured lock mode and timeout, and offers **Lock now** when enabled. | [Widget tests](../test/security_center_test.dart) cover navigation and the selected wallet. Device authentication still needs hardware evidence. |
| WSC 4.8 and WSB PERM-004 | Users can open the existing site and WalletConnect management screen from the selected wallet's connection summary. | Disconnecting a site leaves on-chain grants unchanged. |
| WSB PERM-005 | [Token approvals](../lib/screens/wallet/token_allowances_screen.dart) offers an explicit EVM scan. It reports the account, network, block range and incomplete results. A revocation goes through fee review and a separate signing decision. | The screen explains that the query shares a public address with the RPC provider. The last scan is a session-only snapshot. [Local tests](../test/token_allowances_test.dart) cover scope and review. No live revocation was performed. |
| WSC 7.4 | The [recovery check](../lib/services/wallet/backup_check.dart) compares encrypted local files and the wallet group manifest where applicable. Phrase and imported-key wallets get private readiness checklists. | [Matching files](../test/backup_check_test.dart) establish local consistency only. Password validity, off-device availability and successful recovery require separate evidence. |

On Linux with Flutter 3.47.9, dependency lockfile enforcement, static analysis and the Android debug build succeeded. The Flutter suite passed 1,373 tests. The only failure was the app icon snapshot, with a 605-pixel difference. The generated PNG matched build 96 byte for byte. The reference image was left unchanged.

Five additional [native EVM and ERC-20 cases](../test/multichain_transfer_audit_test.dart) passed with the Linux libwallet 0.5.19 binary and a loopback RPC fixture. For this run a temporary copy selected Linux and its shared library in place of the usual macOS target. The approval case used a view-only account and stopped at the revocation preview.

Signed device builds, a complete Coinspect benchmark and independent cryptographic review remain pending. Use the [release evidence template](mobile-release-assurance.md) to track these separately.

## Build 98 release decision

The evidence supports specific claims about how Tibane asks for permission, previews a payment, protects recovery screens and keeps the device key on the device. **It does not establish a Coinspect score, certification or comparative rank.** The strongest evidence here is for local app behavior. A release decision also needs evidence from signed builds on devices and independent assurance about the cryptography.

| What a user can expect | Evidence in build 98 | Boundary of the claim |
| --- | --- | --- |
| A site asks for access and signing is a separate decision. | The [request bridge][bridge] routes requests to distinct sheets. The [coordinator][queue] associates each approval with its origin or WalletConnect session. [Tests][queue-test] exercise request ownership and serialization. | User comprehension of the final prompts needs observation on each transport. |
| The send review distinguishes the asset amount, a Token-2022 deduction, the amount received and the SOL fee. | [Review screen][send], [transaction construction][builder] and [review tests][review-test]. The app carries the reviewed transfer fee and compute budget into signing. | A direct transfer preview cannot establish the clarity of every contract call or message signature. |
| App lock can protect the whole interface, including dialogs. | The [root gate][gate] and [controller][lock] cover startup and background transitions when enabled. The user can [lock at once][manual-lock] and choose an [idle timeout][idle] of 1 to 15 minutes. [Touches, keys and on-screen keyboard input][activity] count as activity. [Widget tests][lock-test] exercise the covered state. | App lock is **off by default**. It is distinct from [authorization for each signing operation][auth]. The tests substitute OS authentication. |
| Recovery information has a deliberate reveal flow. | [Seed creation][seed] starts with words hidden. [Private key export][key] requires acknowledgement and authorization, and clears the reveal on backgrounding. Recovery screens turn on [capture protection][capture] and copies need a [confirmation and a sensitive, short-lived clipboard entry][clipboard]. [Export tests][key-test] cover cancellation and lifecycle changes. | iOS cannot block a single screenshot: it hides the screen in the app switcher and while recording or mirroring. Platform behavior and successful restoration need device evidence. |
| The device key stays on the device. | The password-protected copy of the device share is kept in [device-only storage][device-only] that iCloud and Google backups skip, and [copies from older builds move there][device-only-move] at startup. [Tests][keystore-test] cover the move and verify-before-delete. | A phone backup restored elsewhere needs the 2FA device setup. Confirm the backup exclusion on signed builds. |
| A web page cannot send the user to another app on its own. | The [browser][external-nav] [refuses][external-policy] links to other apps from embedded frames and local or code schemes, and asks before opening any other app link. [Tests][external-test] cover the policy and the prompt. | The prompt shows the destination scheme and host, not what the other app will do. |

### Priorities before making a broad safety claim

1. **Product and mobile QA** — Collect evidence on signed Android and iOS builds for connection consent, clear signing and recovery. A user should be able to identify the requesting site, selected account, network, recipient or spender, amount or allowance, and effects before agreeing. Include WalletConnect and the embedded browser as separate results. Record which wallet types and lock settings were used.
2. **Wallet engineering and independent reviewers** — Obtain independent assurance for the exact versions of signing, key protection and threshold signing used in the build. The [libwallet 0.5.19 assessment][crypto] explicitly reports test vectors and fuzzing and says the underlying cryptography had no third-party human audit at that revision. Record scope, revision, reviewer and disposition of any findings.
3. **Release engineering and privacy** — Retain the signed artifact identifiers, data-flow inventory, device evidence for authentication and capture behavior, and recovery evidence for seed, imported-key and MPC wallets. Use disposable, empty test wallets. Keep recovery material and identifiable account data out of the evidence.

## Scope and interpretation

[Coinspect][wsf] separates [50 Wallet Security Controls][wsc] (WSC) from [34 Wallet Security Benchmark variants][wsb] (WSB). This is a source and regression-evidence review for the mobile app. It covers the in-app wallet, embedded browser and WalletConnect integration. External wallets reached through Mobile Wallet Adapter control their own signing UI. Their behavior, remote services, device hardware, production configuration and native cryptographic correctness are outside this review.

Each control appears once. The labels describe the evidence available for each control. They do not indicate a pass, a failure or a defect.

| Evidence | Controls | Meaning |
| --- | ---: | --- |
| App | 34 | Tibane code demonstrates at least part of the control. |
| Library | 7 | The [versioned dependency documentation][lw] describes the behavior or capability. End-to-end evidence is still required. |
| Review | 5 | The row specifies the evidence needed before drawing a conclusion. |
| Extension | 4 | The control is specific to a browser extension outside the mobile scope. |

WSB references use the family and number from Coinspect, with the mobile variant explicitly marked. The crosswalk includes the 29 shared or mobile variants. The five browser-specific variants are listed separately below. A benchmark reference denotes a related user outcome. **No WSB result is claimed.**

## Control evidence

### Privacy, permission and authentication

| WSC | Evidence | Observation or acceptance criterion | Related WSB |
| --- | --- | --- | --- |
| 1.1 | Extension | Browser extension manifest permissions are outside the mobile build. | — |
| 1.2 | Extension | Chrome extension resource declarations are outside the mobile build. | — |
| 1.3 | Review | Obtain a release data-flow inventory covering diagnostics, network services, identifiers and third-party processors. Release builds [drop debug logging][release-log], so error text, wallet and account identifiers, addresses and library log lines stay out of the device log. The [export UI][key] uses a generic failure message for native errors. | — |
| 1.4 | Extension | Extension content-script timing is outside scope. See 6.1–6.4 for the embedded browser. | — |
| 2.1 | App | The [connection handler][connect] asks for the current account. [Site access][sites] is scoped to accounts. The [library][lw] documents per-origin permissions. | PERM-010~Mobile |
| 2.2 | App | [Requests][bridge] have separate transaction and message approval paths. [WalletConnect][wc] and the [embedded browser][browser] share the [approval queue][queue]. | PERM-007~Mobile, PERM-010~Mobile |
| 2.3 | App | [App lock][gate] wraps the navigator. Confirm the locked-state experience for both transports with the feature enabled. | PERM-002~Mobile |
| 2.4 | Library | [libwallet][lw] documents refusal of raw eth_sign. Distinguish this from supported message-signing prompts. | PERM-006 |
| 2.5 | Review | Document the user's choice and applicable privacy policy for remote media, token artwork and other metadata. | — |
| 2.6 | App | The [dashboard][tokens] hides selected low-value promotional token holdings and offers visibility controls. Assess NFT coverage separately. | THRE-007 |
| 3.1 | App | The [app lock settings][manual-lock] offer an immediate lock, which [requires a deliberate unlock tap][manual-lock-ctrl] rather than reopening through Face ID at once. Record the visible effect on a running wallet on each platform. | PHYS-004 |
| 3.2 | App | [App authentication][lock] and [wallet biometrics][biometric] use device APIs. Verify each supported platform policy on real hardware. | PHYS-002~Mobile |
| 3.3 | App | [Seed creation][seed-pw] checks minimum length and confirmation. Assess the complete credential policy across creation, import and password changes. | PHYS-002~Mobile |
| 3.4 | App | The [lifecycle controller][lifecycle] covers inactive content and relocks on background when enabled. The [idle timer][idle] locks after 1, 5, 10 or 15 minutes without [touches, keys or text input][activity]. Record foreground inactivity, OS lock and background behavior separately. | PHYS-006~Mobile |

### What users see and approve

| WSC | Evidence | Observation or acceptance criterion | Related WSB |
| --- | --- | --- | --- |
| 4.1 | App | The [connection prompt][consent] labels a site the wallet has not seen as new, and a recognized site with its known name. [Tests][consent-test] cover the labels in all four languages. Retain device evidence for each transport. | THRE-004 |
| 4.2 | App | The [consent text][consent-perms] states what the site may read and whether it can ask the user to sign, send or both. Approving a connection does not approve any transaction. | THRE-004 |
| 4.3 | App | The [connection identity][consent] distinguishes a recognized site, an unknown origin, a blocked site and WalletConnect peers, whose self-reported details are labeled [unverified][strings]. | THRE-001 |
| 4.4 | Review | Document the source, update policy and release behavior of site reputation decisions. A library API alone cannot demonstrate deployment. | THRE-003 |
| 4.5 | App | The [send review][recipient] marks a first payment to an address and lists similar addresses from the history. [Name resolution][names] and address reputation answer different questions. [Tests][recipient-test] cover the states. | THRE-005 |
| 4.6 | Review | A [denylisted recipient][recipient-send] disables sending. Record the policy and data provenance behind recipient safety decisions. | THRE-002 |
| 4.7 | App | A first payment to a destination shows a [distinct cue][recipient] in the review before confirmation. | THRE-005 |
| 4.8 | App | [Connected sites and sessions][sites] are scoped to wallet accounts. The [management screen][revoke] supports individual and bulk revocation. Treat on-chain spending allowances as a separate product capability requiring their own evidence. | PERM-004, PERM-005 |
| 4.9 | App | [Name resolution][names] carries a typed name and its resolved address through to [review][send]. Confirm reverse-name behavior separately for address input. | — |
| 4.10 | App | The [transaction sheet][tx] presents the supplied method, account, network, effects, fee and warnings. [Send review][send] separates transfer deductions from fees. Confirm the spender, unit, limit and duration are understandable for approvals. | VERI-003, VERI-005 |
| 4.11 | App | [Message signing][message] distinguishes typed data, sign-in messages and plain text. The typed-data view separates domain, primary type and signed message. The [library][lw] documents sign-in domain checks. | PERM-001, VERI-006 |
| 4.12 | App | [Browser prompts][host] place origin under a wallet title. The [WalletConnect sheet][proposal] groups peer-supplied details separately from requested privileges and account selection. | THRE-004 |
| 4.13 | Library | [libwallet][lw] documents typed-data summaries for familiar protocols. Confirm that the final display explains the resulting action and permission in everyday language. | VERI-004 |
| 4.14 | App | The [browser sheet][host] passes the origin to a text widget. Confirm readability at supported text scales and device widths. | THRE-006 |
| 4.15 | App | Signing reviews keep the approve button disabled until the user has [scrolled to the end][review-gate] of the material. Raw payloads are [bounded][payload] so a large request cannot bury the decision. | VERI-007 |
| 4.16 | App | The [send receipt][explorer] derives the transaction explorer link from the network and transaction hash. Confirm link coverage for review and history separately. | VERI-002 |
| 4.17 | App | [Seed export][phrase] presents a warning and requires acknowledgement before revelation. Copying recovery material asks for [confirmation][clipboard], then marks the clipboard entry sensitive on Android and local-only with a 60-second expiry on iOS. | PHYS-001, PHYS-003 |
| 4.18 | App | Recovery screens enable [capture protection][capture]: [FLAG_SECURE][capture-android] on Android, and on iOS a [cover][capture-ios] in the app switcher and while the screen is recorded or mirrored. iOS does not let an app block a single screenshot. | PHYS-001 |
| 4.19 | App | [Seed creation][seed] starts concealed and hides words on leaving the foreground. [Export][phrase] has a separate reveal step. | PHYS-003, PHYS-005 |
| 4.20 | App | [Send review][send] presents the destination in full and uses exact token units for the deduction and net amount. Include every abbreviated field in the final readability review. | VERI-006 |
| 4.21 | App | The [connection identity][consent] warns about internationalized names, punycode, look-alike scripts, user information in the origin, IP addresses and plain HTTP, using the [library's][lw] origin warnings. | THRE-006 |

### Ethereum, communication and storage

| WSC | Evidence | Observation or acceptance criterion | Related WSB |
| --- | --- | --- | --- |
| 5.1 | Library | [libwallet][lw] documents chain-bound EVM signing. The app's [chain selection prompt][chain] is a separate user decision. | PERM-009 |
| 5.2 | Library | [libwallet][lw] documents checking the typed-data domain against the selected chain. The [typed-data sheet][message] displays the provided domain. | PERM-003 |
| 5.3 | Library | The [library][lw] documents validation of mixed-case EVM checksums. Confirm the final feedback is understandable. | VERI-001 |
| 5.4 | Library | The [library][lw] documents an informational warning for addresses without a checksum. The [send sheet][send-warning] renders simulation warnings. | VERI-001 |
| 6.1 | App | The [document session][document] accepts HTTPS and explicit local development origins for its browser integration. | PERM-010~Mobile |
| 6.2 | App | [Document ownership][document] and [request routing][queue] bind the web interaction to the active origin. [Tests][doc-test] cover document and account-event scoping. | PERM-010~Mobile |
| 6.3 | App | The [document session][document] checks the structure of incoming requests before forwarding them to the library. | PERM-010~Mobile |
| 6.4 | App | The [Flutter bridge][bridge] and [native library][lw] handle authorization outside the page. [Chain changes][chain] go through a wallet sheet. The page cannot [leave the browser][external-nav] for another app without a prompt. | PERM-009 |
| 6.5 | Extension | Extension-to-extension messaging is outside this mobile distribution. | — |
| 6.6 | App | The [origin helper][origin] uses the URI origin, including nondefault ports. [Tests][origin-test] cover canonicalization. | PERM-010~Mobile |
| 7.1 | Library | [libwallet][lw] documents protection of seed-derived shares. The app's [device-share store][store] keeps the device share in the platform keystore or behind biometrics, with its password-protected copy in [device-only storage][device-only]. Verify each supported wallet type against its storage design. | PHYS-005 |
| 7.2 | Review | Obtain an independent review of the exact cryptographic dependencies as described in the [library's own assessment][crypto]. | — |
| 7.3 | App | The [device-share implementation][derive] uses PBKDF2-HMAC-SHA256 and AES-GCM for its password-protected copy, which stays out of phone backups. [libwallet][lw] seals new library password shares with Argon2id and the app re-seals older ones when the password is next entered. Evaluate the cost of each format independently. | — |
| 7.4 | App | The [backup screen][backup] prompts for a password. [Grouped backups][backup-write] use library backup entries and [versioned storage][archive]. Confirm the platform destination, risk disclosure and recovery outcome for each supported configuration. | — |
| 7.5 | App | The [private-key flow][key] and [phrase flow][phrase] include deliberate authorization steps. [Tests][key-test] cover reveal, cancellation and lifecycle behavior. Broader data-flow assurance requires separate evidence. | PHYS-003, PHYS-005 |

The remaining WSB variants apply to browser wallets in Coinspect's classification. PERM-002~Browser, PERM-008~Browser, PERM-010~Browser, PHYS-002~Browser and PHYS-006~Browser were excluded from mobile scoring considerations. Tibane's embedded browser remains in scope under PERM-010~Mobile. A wallet connection and a token spending allowance are independent, so PERM-005 needs its own evidence even if PERM-004 is demonstrated.

## Regression evidence

Flutter 3.47.6 on macOS, using the locked dependencies of [source revision `ca440e9`][app]. **375 tests passed across 34 files.** The selection extends the 27 files of the build 96 review with the connection consent, signing review, recipient review, external link, release logging and funds recovery tests. The full suite passed at the same revision: 1,445 tests, 12 skipped. The totals include localized and layout variants, so they cannot be converted into a percentage of Coinspect coverage.

The tests cover English, French, Japanese and Portuguese. For WSC 2.1 they check the displayed site and account and the result of declining a connection. For WSC 4.1–4.3 they check the labels of new, recognized and blocked sites. For WSC 4.11 they check that the typed message domain and signed content appear under their respective headings. For WSC 4.10 and 4.15 they check recipient, amount, fee, the disabled approval button for a simulated transaction predicted to fail, and that approval waits for the end of the review. For WSC 7.3 they check that the device share's password-protected copy never reaches backed-up storage and that older copies move only after verification. These are widget and unit results with fixture data. Choosing the sign button in a test returns the dialog decision without signing a message.

| Group | Files | Tests passed |
| --- | ---: | ---: |
| App lock, device authentication, storage and logging | 9 | 86 |
| Seed creation, key export, funds recovery and signing prompts | 5 | 118 |
| Backup and recovery | 4 | 48 |
| Web origins, consent, approval sheets, request routing and site management | 9 | 48 |
| Send review, recipients, construction and history | 7 | 75 |
| **Total** | **34** | **375** |

The tests include simulated platform calls and fixture data. They establish the tested Dart and Flutter behavior only. The native capture protection and backup exclusion were built for iOS and Android but not observed on devices. No live-wallet interactions or Coinspect benchmark runs were performed.

<details>
<summary>Reproduce the selected Flutter tests from the repository root</summary>

```sh
flutter pub get --enforce-lockfile
flutter test --no-pub --reporter expanded \
  test/app_lock_controller_test.dart \
  test/app_lock_gate_test.dart \
  test/app_lock_settings_test.dart \
  test/biometric_test.dart \
  test/normal_wallet_biometrics_test.dart \
  test/normal_wallet_biometrics_backend_test.dart \
  test/normal_wallet_biometrics_tile_test.dart \
  test/secure_keystore_test.dart \
  test/release_logging_test.dart \
  test/create_seed_wallet_screen_test.dart \
  test/inapp_export_screen_test.dart \
  test/private_key_export_screen_test.dart \
  test/wallet_password_dialog_test.dart \
  test/recover_funds_screen_test.dart \
  test/backup_bundle_test.dart \
  test/auto_backup_store_test.dart \
  test/mpc_recovery_guidance_test.dart \
  test/wallet_recovery_screen_test.dart \
  test/web3_origin_test.dart \
  test/web3_document_session_test.dart \
  test/web3_request_coordinator_test.dart \
  test/connected_dapps_test.dart \
  test/browser_approval_sheets_test.dart \
  test/browser_signing_review_test.dart \
  test/connect_consent_test.dart \
  test/browser_external_link_test.dart \
  test/app_audit_browser_bridge_test.dart \
  test/send_review_sheet_test.dart \
  test/send_simulation_test.dart \
  test/send_transaction_test.dart \
  test/send_address_family_test.dart \
  test/send_success_screen_test.dart \
  test/transaction_history_scope_test.dart \
  test/send_recipient_review_test.dart
```

</details>

## Evidence to retain for release

For each applicable WSB variant, record the signed artifact hash, app and native dependency versions, device and OS, wallet type, transport, lock setting, locale, observed user outcome, redacted evidence and reviewer. Distinguish observed, pending and inapplicable outcomes. Record the reason for every exclusion. Keep production credentials, real funds and recovery screens out of recorded evidence.

[app]: https://github.com/TibaneLabs/TibaneApp/tree/ca440e9e66f4bdffe73e274cac73d3b30e57ef94
[wsf]: https://github.com/coinspect/wallet-security-framework/tree/9b707066ffb37182683bd4e36f19cfd891694a54
[wsc]: https://github.com/coinspect/wallet-security-framework/tree/9b707066ffb37182683bd4e36f19cfd891694a54/WSC
[wsb]: https://github.com/coinspect/wallet-security-framework/tree/9b707066ffb37182683bd4e36f19cfd891694a54/WSB
[lw]: https://github.com/KarpelesLab/libwallet/blob/v0.5.19/docs/wallet-security-framework.md
[crypto]: https://github.com/KarpelesLab/libwallet/blob/v0.5.19/docs/wallet-security-framework.md#g15-third-party-crypto-audit
[bridge]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/services/wallet/libwallet_request_bridge.dart#L43-L195
[queue]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/services/wallet/web3_request_coordinator.dart#L7-L89
[queue-test]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/test/web3_request_coordinator_test.dart#L54-L164
[send]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/screens/wallet/send_screen.dart#L1428-L1677
[builder]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/services/wallet/send_transaction.dart#L57-L73
[review-test]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/test/send_review_sheet_test.dart#L194-L352
[gate]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/widgets/app_lock_gate.dart#L92-L157
[lock]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/services/app_lock_controller.dart#L57-L137
[lock-test]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/test/app_lock_gate_test.dart#L71-L305
[auth]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/screens/wallet/widgets/authorize_and_sign.dart#L58-L130
[seed]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/screens/wallet/create_seed_wallet_screen.dart#L30-L48
[key]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/screens/wallet/export_private_key_screen.dart#L47-L159
[key-test]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/test/private_key_export_screen_test.dart#L225-L392
[connect]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/services/wallet/libwallet_request_bridge.dart#L90-L109
[sites]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/services/wallet/connected_dapps.dart#L90-L111
[wc]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/services/wallet/walletconnect_bridge.dart#L223-L249
[browser]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/screens/browser/dapp_browser_view.dart#L193-L220
[tokens]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/screens/wallet/wallet_dashboard.dart#L1081-L1095
[biometric]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/services/wallet/normal_wallet_biometrics.dart#L37-L92
[seed-pw]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/screens/wallet/create_seed_wallet_screen.dart#L101-L124
[lifecycle]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/services/app_lock_controller.dart#L328-L343
[proposal]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/screens/walletconnect/wc_proposal_sheet.dart#L82-L129
[strings]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/l10n/app_en.arb#L2406-L2445
[names]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/screens/wallet/send_screen.dart#L694-L713
[send-warning]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/screens/wallet/send_screen.dart#L1615-L1677
[revoke]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/screens/wallet/web3_connections_screen.dart#L73-L143
[tx]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/screens/browser/signing_review.dart#L280-L414
[message]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/screens/browser/approval_sheets.dart#L141-L314
[host]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/screens/browser/approval_sheets.dart#L381-L387
[explorer]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/screens/wallet/send_screen.dart#L1944-L1970
[phrase]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/screens/wallet/inapp_export_screen.dart#L591-L647
[chain]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/services/wallet/libwallet_request_bridge.dart#L212-L229
[document]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/services/wallet/web3_document_session.dart#L6-L83
[doc-test]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/test/web3_document_session_test.dart#L8-L54
[origin]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/services/wallet/web3_origin.dart#L1-L11
[origin-test]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/test/web3_origin_test.dart#L5-L19
[store]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/services/wallet/secure_keystore.dart#L164-L221
[derive]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/services/wallet/secure_keystore.dart#L445-L507
[backup]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/screens/wallet/cloud_backup_screen.dart#L73-L100
[backup-write]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/services/wallet/libwallet_backend.dart#L3536-L3571
[archive]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/services/wallet/auto_backup_store.dart#L17-L60
[manual-lock]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/screens/settings/app_lock_settings_tile.dart#L171-L197
[manual-lock-ctrl]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/services/app_lock_controller.dart#L292-L300
[idle]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/services/app_lock_controller.dart#L302-L325
[activity]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/widgets/app_lock_gate.dart#L25-L62
[consent]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/screens/browser/connect_consent.dart#L11-L114
[consent-perms]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/screens/browser/connect_consent.dart#L116-L162
[consent-test]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/test/connect_consent_test.dart
[recipient]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/screens/wallet/widgets/send_recipient_status.dart#L9-L95
[recipient-send]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/screens/wallet/send_screen.dart#L1432-L1436
[recipient-test]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/test/send_recipient_review_test.dart
[review-gate]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/screens/browser/signing_review.dart#L5-L75
[payload]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/screens/browser/approval_sheets.dart#L316-L338
[capture]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/screens/wallet/widgets/recovery_privacy.dart#L11-L43
[capture-android]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/android/app/src/main/kotlin/net/tibane/tibaneapp/MainActivity.kt#L46-L80
[capture-ios]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/ios/Runner/AppDelegate.swift#L162-L237
[clipboard]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/screens/wallet/widgets/recovery_privacy.dart#L44-L75
[device-only]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/services/wallet/device_share_blob_store.dart#L7-L103
[device-only-move]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/services/wallet/secure_keystore.dart#L65-L119
[keystore-test]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/test/secure_keystore_test.dart
[external-nav]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/screens/browser/dapp_browser_view.dart#L161-L191
[external-policy]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/screens/browser/external_link.dart#L8-L33
[external-test]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/test/browser_external_link_test.dart
[release-log]: https://github.com/TibaneLabs/TibaneApp/blob/ca440e9e66f4bdffe73e274cac73d3b30e57ef94/lib/utils/log.dart#L30-L37
