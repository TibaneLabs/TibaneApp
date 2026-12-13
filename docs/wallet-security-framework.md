# Tibane mobile wallet • Coinspect control review

**14 December 2026 · [Tibane 0.1.14+96][app] · [libwallet 0.5.19][lw] · [Coinspect revision 9b70706][wsf]**

## Release decision

The evidence supports specific claims about how Tibane asks for permission, previews a payment and protects recovery screens. **It does not establish a Coinspect score, certification or comparative rank.** The strongest evidence here is for local app behavior. A release decision also needs evidence from signed builds on devices and independent assurance about the cryptography.

| What a user can expect | Evidence in build 96 | Boundary of the claim |
| --- | --- | --- |
| A site asks for access and signing is a separate decision. | The [request bridge][bridge] routes requests to distinct sheets. The [coordinator][queue] associates each approval with its origin or WalletConnect session. [Tests][queue-test] exercise request ownership and serialization. | User comprehension of the final prompts needs observation on each transport. |
| The send review distinguishes the asset amount, a Token-2022 deduction, the amount received and the SOL fee. | [Review screen][send], [transaction construction][builder] and [review tests][review-test]. The app carries the reviewed transfer fee and compute budget into signing. | A direct transfer preview cannot establish the clarity of every contract call or message signature. |
| App lock can protect the whole interface, including dialogs. | The [root gate][gate] and [controller][lock] cover startup and background transitions when enabled. [Widget tests][lock-test] exercise the covered state. | App lock is **off by default**. It is distinct from [authorization for each signing operation][auth]. The tests substitute OS authentication. |
| Recovery information has a deliberate reveal flow. | [Seed creation][seed] starts with words hidden. [Private key export][key] requires acknowledgement and authorization, and clears the reveal on backgrounding. [Export tests][key-test] cover cancellation and lifecycle changes. | Capture protection, clipboard behavior, platform storage and successful restoration each require their own evidence. |

### Priorities before making a broad safety claim

1. **Product and mobile QA** — Collect evidence on signed Android and iOS builds for connection consent, clear signing and recovery. A user should be able to identify the requesting site, selected account, network, recipient or spender, amount or allowance, and effects before agreeing. Include WalletConnect and the embedded browser as separate results. Record which wallet types and lock settings were used.
2. **Wallet engineering and independent reviewers** — Obtain independent assurance for the exact versions of signing, key protection and threshold signing used in the build. The [libwallet 0.5.19 assessment][crypto] explicitly reports test vectors and fuzzing and says the underlying cryptography had no third-party human audit at that revision. Record scope, revision, reviewer and disposition of any findings.
3. **Release engineering and privacy** — Retain the signed artifact identifiers, data-flow inventory, device evidence for authentication and capture behavior, and recovery evidence for seed, imported-key and MPC wallets. Use disposable, empty test wallets. Keep recovery material and identifiable account data out of the evidence.

## Scope and interpretation

[Coinspect][wsf] separates [50 Wallet Security Controls][wsc] (WSC) from [34 Wallet Security Benchmark variants][wsb] (WSB). This is a source and regression-evidence review for the mobile app. It covers the in-app wallet, embedded browser and WalletConnect integration. External wallets reached through Mobile Wallet Adapter control their own signing UI. Their behavior, remote services, device hardware, production configuration and native cryptographic correctness are outside this review.

Each control appears once. The labels describe the evidence available for each control. They do not indicate a pass, a failure or a defect.

| Evidence | Controls | Meaning |
| --- | ---: | --- |
| App | 25 | Tibane code demonstrates at least part of the control. |
| Library | 8 | The [versioned dependency documentation][lw] describes the behavior or capability. End-to-end evidence is still required. |
| Review | 13 | The row specifies the evidence needed before drawing a conclusion. |
| Extension | 4 | The control is specific to a browser extension outside the mobile scope. |

WSB references use the family and number from Coinspect, with the mobile variant explicitly marked. The crosswalk includes the 29 shared or mobile variants. The five browser-specific variants are listed separately below. A benchmark reference denotes a related user outcome. **No WSB result is claimed.**

## Control evidence

### Privacy, permission and authentication

| WSC | Evidence | Observation or acceptance criterion | Related WSB |
| --- | --- | --- | --- |
| 1.1 | Extension | Browser extension manifest permissions are outside the mobile build. | — |
| 1.2 | Extension | Chrome extension resource declarations are outside the mobile build. | — |
| 1.3 | Review | Obtain a release data-flow inventory covering diagnostics, network services, identifiers and third-party processors. The [export UI][key] uses a generic failure message for native errors. That example covers one flow. | — |
| 1.4 | Extension | Extension content-script timing is outside scope. See 6.1–6.4 for the embedded browser. | — |
| 2.1 | App | The [connection handler][connect] asks for the current account. [Site access][sites] is scoped to accounts. The [library][lw] documents per-origin permissions. | PERM-010~Mobile |
| 2.2 | App | [Requests][bridge] have separate transaction and message approval paths. [WalletConnect][wc] and the [embedded browser][browser] share the [approval queue][queue]. | PERM-007~Mobile, PERM-010~Mobile |
| 2.3 | App | [App lock][gate] wraps the navigator. Confirm the locked-state experience for both transports with the feature enabled. | PERM-002~Mobile |
| 2.4 | Library | [libwallet][lw] documents refusal of raw eth_sign. Distinguish this from supported message-signing prompts. | PERM-006 |
| 2.5 | Review | Document the user's choice and applicable privacy policy for remote media, token artwork and other metadata. | — |
| 2.6 | App | The [dashboard][tokens] hides selected low-value promotional token holdings and offers visibility controls. Assess NFT coverage separately. | THRE-007 |
| 3.1 | Review | Record a user-initiated lock and its visible effect on the running wallet. Keep this separate from configuring [app lock][settings]. | PHYS-004 |
| 3.2 | App | [App authentication][lock] and [wallet biometrics][biometric] use device APIs. Verify each supported platform policy on real hardware. | PHYS-002~Mobile |
| 3.3 | App | [Seed creation][seed-pw] checks minimum length and confirmation. Assess the complete credential policy across creation, import and password changes. | PHYS-002~Mobile |
| 3.4 | App | The [lifecycle controller][lifecycle] covers inactive content and relocks on background when enabled. Record foreground inactivity, OS lock and background behavior separately. | PHYS-006~Mobile |

### What users see and approve

| WSC | Evidence | Observation or acceptance criterion | Related WSB |
| --- | --- | --- | --- |
| 4.1 | Review | On a first connection the user should recognize that they are granting access to a new site. Retain evidence of the [connection prompt][prompt]. | THRE-004 |
| 4.2 | Review | The consent text should explain what the site may read and what it can ask the user to sign. Distinguish ongoing permissions from single actions. | THRE-004 |
| 4.3 | Review | Show how users distinguish a recognized site, an unknown origin and self-reported app details. [WalletConnect proposals][proposal] label peer information as [unverified][strings]. | THRE-001 |
| 4.4 | Review | Document the source, update policy and release behavior of site reputation decisions. A library API alone cannot demonstrate deployment. | THRE-003 |
| 4.5 | Review | Show how familiar, new and labeled destinations are distinguished. [Name resolution][names] and address reputation answer different questions. | THRE-005 |
| 4.6 | Review | Record the policy, data provenance and visible outcome for recipient safety decisions. The [send review][send-warning] consumes simulation warnings. | THRE-002 |
| 4.7 | Review | A first payment to a destination should be unmistakable before confirmation. Record the distinct user-facing cue. | THRE-005 |
| 4.8 | App | [Connected sites and sessions][sites] are scoped to wallet accounts. The [management screen][revoke] supports individual and bulk revocation. Treat on-chain spending allowances as a separate product capability requiring their own evidence. | PERM-004, PERM-005 |
| 4.9 | App | [Name resolution][names] carries a typed name and its resolved address through to [review][send]. Confirm reverse-name behavior separately for address input. | — |
| 4.10 | App | The [transaction sheet][tx] presents the supplied method, account, network, effects, fee and warnings. [Send review][send] separates transfer deductions from fees. Confirm the spender, unit, limit and duration are understandable for approvals. | VERI-003, VERI-005 |
| 4.11 | App | [Message signing][message] distinguishes typed data, sign-in messages and plain text. The typed-data view separates domain, primary type and signed message. The [library][lw] documents sign-in domain checks. | PERM-001, VERI-006 |
| 4.12 | App | [Browser prompts][host] place origin under a wallet title. The [WalletConnect sheet][proposal] groups peer-supplied details separately from requested privileges and account selection. | THRE-004 |
| 4.13 | Library | [libwallet][lw] documents typed-data summaries for familiar protocols. Confirm that the final display explains the resulting action and permission in everyday language. | VERI-004 |
| 4.14 | App | The [browser sheet][host] passes the origin to a text widget. Confirm readability at supported text scales and device widths. | THRE-006 |
| 4.15 | Review | Obtain UI evidence that users must finish reviewing the material before signing. A scrollable sheet alone does not establish this outcome. | VERI-007 |
| 4.16 | App | The [send receipt][explorer] derives the transaction explorer link from the network and transaction hash. Confirm link coverage for review and history separately. | VERI-002 |
| 4.17 | App | [Seed export][phrase] presents a warning and requires acknowledgement before revelation. Verify clipboard-specific guidance and safe offline backup advice at the point of copying. | PHYS-001, PHYS-003 |
| 4.18 | Review | Document the operating system's handling of screenshots and recording on recovery screens. Treat hiding on background as a separate control. | PHYS-001 |
| 4.19 | App | [Seed creation][seed] starts concealed and hides words on leaving the foreground. [Export][phrase] has a separate reveal step. | PHYS-003, PHYS-005 |
| 4.20 | App | [Send review][send] presents the destination in full and uses exact token units for the deduction and net amount. Include every abbreviated field in the final readability review. | VERI-006 |
| 4.21 | Library | [libwallet][lw] describes origin warning data for internationalized names. Capture how a user is informed in the final connection experience. | THRE-006 |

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
| 6.4 | App | The [Flutter bridge][bridge] and [native library][lw] handle authorization outside the page. [Chain changes][chain] go through a wallet sheet. | PERM-009 |
| 6.5 | Extension | Extension-to-extension messaging is outside this mobile distribution. | — |
| 6.6 | App | The [origin helper][origin] uses the URI origin, including nondefault ports. [Tests][origin-test] cover canonicalization. | PERM-010~Mobile |
| 7.1 | Library | [libwallet][lw] documents protection of seed-derived shares. The app's [device-share store][store] has a distinct role. Verify each supported wallet type against its storage design. | PHYS-005 |
| 7.2 | Review | Obtain an independent review of the exact cryptographic dependencies as described in the [library's own assessment][crypto]. | — |
| 7.3 | App | The [device-share implementation][derive] uses PBKDF2-HMAC-SHA256 and AES-GCM for its password-protected fallback. [libwallet][lw] describes Argon2id for new library password shares. Evaluate the cost and migration policy for each format independently. | — |
| 7.4 | App | The [backup screen][backup] prompts for a password. [Grouped backups][backup-write] use library backup entries and [versioned storage][archive]. Confirm the platform destination, risk disclosure and recovery outcome for each supported configuration. | — |
| 7.5 | App | The [private-key flow][key] and [phrase flow][phrase] include deliberate authorization steps. [Tests][key-test] cover reveal, cancellation and lifecycle behavior. Broader data-flow assurance requires separate evidence. | PHYS-003, PHYS-005 |

The remaining WSB variants apply to browser wallets in Coinspect's classification. PERM-002~Browser, PERM-008~Browser, PERM-010~Browser, PHYS-002~Browser and PHYS-006~Browser were excluded from mobile scoring considerations. Tibane's embedded browser remains in scope under PERM-010~Mobile. A wallet connection and a token spending allowance are independent, so PERM-005 needs its own evidence even if PERM-004 is demonstrated.

## Regression evidence

Flutter 3.47.9 on Linux, using the locked dependencies of [build 96][app]. **325 tests passed across 27 files.** The initial selection of 313 tests was extended with [12 approval-sheet tests](../test/browser_approval_sheets_test.dart). The final run includes all 325. The totals include localized and layout variants, so they cannot be converted into a percentage of Coinspect coverage.

The new tests cover English, French, Japanese and Portuguese. For WSC 2.1 they check the displayed site and account and the result of declining a connection. For WSC 4.11 they check that the typed message domain and signed content appear under their respective headings. For WSC 4.10 they check recipient, amount, fee and the disabled approval button for a simulated transaction predicted to fail. These are widget results with fixture data. Choosing the sign button in the test returns the dialog decision without signing a message.

| Group | Files | Tests passed |
| --- | ---: | ---: |
| App lock, device authentication and storage | 8 | 78 |
| Seed creation, key export and signing prompts | 4 | 111 |
| Backup and recovery | 4 | 48 |
| Web origins, approval sheets, request routing and site management | 5 | 22 |
| Send review, construction and history | 6 | 66 |
| **Total** | **27** | **325** |

The tests include simulated platform calls and fixture data. They establish the tested Dart and Flutter behavior only. No live-wallet interactions or Coinspect benchmark runs were performed. The earlier full Linux suite for build 96 had one unrelated icon snapshot mismatch, also reproduced on unmodified build 95.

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
  test/create_seed_wallet_screen_test.dart \
  test/inapp_export_screen_test.dart \
  test/private_key_export_screen_test.dart \
  test/wallet_password_dialog_test.dart \
  test/backup_bundle_test.dart \
  test/auto_backup_store_test.dart \
  test/mpc_recovery_guidance_test.dart \
  test/wallet_recovery_screen_test.dart \
  test/web3_origin_test.dart \
  test/web3_document_session_test.dart \
  test/web3_request_coordinator_test.dart \
  test/connected_dapps_test.dart \
  test/browser_approval_sheets_test.dart \
  test/send_review_sheet_test.dart \
  test/send_simulation_test.dart \
  test/send_transaction_test.dart \
  test/send_address_family_test.dart \
  test/send_success_screen_test.dart \
  test/transaction_history_scope_test.dart
```

</details>

## Evidence to retain for release

For each applicable WSB variant, record the signed artifact hash, app and native dependency versions, device and OS, wallet type, transport, lock setting, locale, observed user outcome, redacted evidence and reviewer. Distinguish observed, pending and inapplicable outcomes. Record the reason for every exclusion. Keep production credentials, real funds and recovery screens out of recorded evidence.

[app]: https://github.com/TibaneLabs/TibaneApp/tree/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab
[wsf]: https://github.com/coinspect/wallet-security-framework/tree/9b707066ffb37182683bd4e36f19cfd891694a54
[wsc]: https://github.com/coinspect/wallet-security-framework/tree/9b707066ffb37182683bd4e36f19cfd891694a54/WSC
[wsb]: https://github.com/coinspect/wallet-security-framework/tree/9b707066ffb37182683bd4e36f19cfd891694a54/WSB
[lw]: https://github.com/KarpelesLab/libwallet/blob/v0.5.19/docs/wallet-security-framework.md
[crypto]: https://github.com/KarpelesLab/libwallet/blob/v0.5.19/docs/wallet-security-framework.md#g15-third-party-crypto-audit
[bridge]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/lib/services/wallet/libwallet_request_bridge.dart#L43-L193
[queue]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/lib/services/wallet/web3_request_coordinator.dart#L7-L89
[queue-test]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/test/web3_request_coordinator_test.dart#L54-L164
[send]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/lib/screens/wallet/send_screen.dart#L1391-L1600
[builder]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/lib/services/wallet/send_transaction.dart#L57-L73
[review-test]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/test/send_review_sheet_test.dart#L194-L352
[gate]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/lib/widgets/app_lock_gate.dart#L49-L103
[lock]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/lib/services/app_lock_controller.dart#L57-L130
[lock-test]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/test/app_lock_gate_test.dart#L71-L238
[auth]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/lib/screens/wallet/widgets/authorize_and_sign.dart#L58-L130
[seed]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/lib/screens/wallet/create_seed_wallet_screen.dart#L29-L47
[key]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/lib/screens/wallet/export_private_key_screen.dart#L47-L159
[key-test]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/test/private_key_export_screen_test.dart#L225-L389
[connect]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/lib/services/wallet/libwallet_request_bridge.dart#L90-L107
[sites]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/lib/services/wallet/connected_dapps.dart#L90-L111
[wc]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/lib/services/wallet/walletconnect_bridge.dart#L223-L249
[browser]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/lib/screens/browser/dapp_browser_view.dart#L175-L202
[tokens]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/lib/screens/wallet/wallet_dashboard.dart#L1081-L1095
[settings]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/lib/screens/settings/app_lock_settings_tile.dart#L8-L25
[biometric]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/lib/services/wallet/normal_wallet_biometrics.dart#L37-L92
[seed-pw]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/lib/screens/wallet/create_seed_wallet_screen.dart#L100-L123
[lifecycle]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/lib/services/app_lock_controller.dart#L276-L291
[prompt]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/lib/screens/browser/approval_sheets.dart#L80-L94
[proposal]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/lib/screens/walletconnect/wc_proposal_sheet.dart#L88-L129
[strings]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/lib/l10n/app_en.arb#L2368-L2374
[names]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/lib/screens/wallet/send_screen.dart#L692-L711
[send-warning]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/lib/screens/wallet/send_screen.dart#L1551-L1600
[revoke]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/lib/screens/wallet/web3_connections_screen.dart#L73-L143
[tx]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/lib/screens/browser/approval_sheets.dart#L20-L75
[message]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/lib/screens/browser/approval_sheets.dart#L143-L303
[host]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/lib/screens/browser/approval_sheets.dart#L362-L375
[explorer]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/lib/screens/wallet/send_screen.dart#L1867-L1893
[phrase]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/lib/screens/wallet/inapp_export_screen.dart#L586-L642
[chain]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/lib/services/wallet/libwallet_request_bridge.dart#L210-L227
[document]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/lib/services/wallet/web3_document_session.dart#L6-L83
[doc-test]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/test/web3_document_session_test.dart#L8-L54
[origin]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/lib/services/wallet/web3_origin.dart#L1-L11
[origin-test]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/test/web3_origin_test.dart#L5-L19
[store]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/lib/services/wallet/secure_keystore.dart#L97-L155
[derive]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/lib/services/wallet/secure_keystore.dart#L378-L440
[backup]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/lib/screens/wallet/cloud_backup_screen.dart#L73-L100
[backup-write]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/lib/services/wallet/libwallet_backend.dart#L3529-L3564
[archive]: https://github.com/TibaneLabs/TibaneApp/blob/1d7ca092cd9424ac0a8bb1d6c7c9c7547b206dab/lib/services/wallet/auto_backup_store.dart#L17-L60
