# Tibane mobile release evidence by Coinspect variant

**All 29 applicable variants await signed-device evidence on both Android and iOS.** The [pinned Coinspect index](https://github.com/coinspect/wallet-security-framework/blob/9b707066ffb37182683bd4e36f19cfd891694a54/WSB/README.md) lists 24 shared variants, five marked `~Mobile` and five marked `~Browser`. The last five apply to browser wallets. Tibane’s embedded browser is covered by the mobile record.

The Wallet Security Benchmark (WSB) identifiers below use Coinspect’s spelling. Each related Wallet Security Control (WSC) number refers to the [Tibane control review](wallet-security-framework.md). The links identify relevant code, tests and open review questions. This worksheet records product outcomes. It carries no benchmark result, score or certification.

## How to use this record

1. Keep the repository copy blank. For each candidate, attach a copy to its [mobile release record](mobile-release-assurance.md). Use the same signed artifact hashes, app revision, native library versions and configuration.
2. In that release record, keep a separate observation for each variant, platform, wallet type and applicable transport. Distinguish the embedded browser from WalletConnect. Include the OS, device, locale, text size, lock setting, observed outcome, date, reviewer and redacted evidence reference. Identify any steps owned by an external wallet.
3. In the copy below, link each platform cell to its observations. Keep **Pending** for missing evidence, use **Needs work** for an unmet outcome and use **Met** only when the evidence covers the stated scope. Explain every **Not applicable** decision. Record a follow-up owner for gaps and keep differences between configurations visible.
4. Use empty, disposable test wallets. Keep identifiers, recovery material, credentials and unredacted logs out of the evidence. Describe sensitive screens in words.

## Permissions and requests

| WSB variant | Related WSC | Outcome to record | Reference | Android | iOS |
| --- | --- | --- | --- | --- | --- |
| WSB-PERM-001 | 4.11 | The sign-in review identifies the requesting site and the domain named in the message. Record how the wallet communicates domain agreement. | [Sign-in sheet](../lib/screens/browser/approval_sheets.dart) | Pending | Pending |
| WSB-PERM-002~Mobile | 2.3 | With app lock enabled, users unlock the wallet before acting on a request. Record the lock setting and the result of cancellation for each transport. | [Lock gate](../test/app_lock_gate_test.dart) | Pending | Pending |
| WSB-PERM-003 | 5.2 | The typed-data domain and selected chain are clear. Retain separate evidence of how the bundled library checks chain agreement. | [Typed-data display](../test/browser_approval_sheets_test.dart) | Pending | Pending |
| WSB-PERM-004 | 4.8 | Users can identify and disconnect sites and WalletConnect sessions for the selected account. The UI distinguishes access from token spending rights. | [Connection management](../lib/screens/wallet/web3_connections_screen.dart) | Pending | Pending |
| WSB-PERM-005 | 4.8 | Users decide whether to share an address for an EVM scan, see the scope, spender and limit, and review fees before revocation. Record submission and confirmed allowance changes separately. | [Approval management](../test/token_allowances_test.dart) | Pending | Pending |
| WSB-PERM-006 | 2.4 | The bundled wallet disables raw `eth_sign`. Record the enabled signing options and the native version that enforces the policy. | [Library policy](https://github.com/KarpelesLab/libwallet/blob/v0.5.19/docs/wallet-security-framework.md) | Pending | Pending |
| WSB-PERM-007~Mobile | 2.2 | Users can recognize the WalletConnect peer and accept or decline each signing decision separately from the initial connection. | [Session bridge](../lib/services/wallet/walletconnect_bridge.dart) | Pending | Pending |
| WSB-PERM-009 | 5.1, 6.4 | Users can identify the requested network and decide whether to switch. Record the network shown after the decision. | [Request routing](../lib/services/wallet/libwallet_request_bridge.dart) | Pending | Pending |
| WSB-PERM-010~Mobile | 2.1, 2.2, 6.1, 6.2, 6.3, 6.6 | The embedded browser identifies the active site and account. Users decide separately on access, signing and sending. | [Site consent](../test/connect_consent_test.dart) and [document scope](../test/web3_document_session_test.dart) | Pending | Pending |

## Transaction and message review

| WSB variant | Related WSC | Outcome to record | Reference | Android | iOS |
| --- | --- | --- | --- | --- | --- |
| WSB-VERI-001 | 5.3, 5.4 | Record the EVM address checksum guidance and whether users can distinguish an invalid address from one without checksum information. | [Send warnings](../lib/screens/wallet/send_screen.dart) | Pending | Pending |
| WSB-VERI-002 | 4.16 | Explorer links identify the right network and transaction. Record link availability in review, receipt and history separately. | [Receipt](../test/send_success_screen_test.dart) | Pending | Pending |
| WSB-VERI-003 | 4.10 | Before confirmation, users can see estimated asset changes, fees and any limits on what the simulation could determine. Record unavailable and failed estimates separately. | [Simulation](../test/send_simulation_test.dart) and [signing review](../test/browser_signing_review_test.dart) | Pending | Pending |
| WSB-VERI-004 | 4.13 | Users can understand what an EIP-712 signature authorizes and inspect the domain, type and message. Record which requests receive a plain-language summary. | [Typed-data summaries](../lib/screens/browser/signing_review.dart) | Pending | Pending |
| WSB-VERI-005 | 4.10 | The approval review identifies the token, spender, exact limit or unlimited access, and expiry where supplied. | [Spending limits](../test/browser_signing_review_test.dart) | Pending | Pending |
| WSB-VERI-006 | 4.11, 4.20 | Users can tell who is asking, which account would sign and what the message says. Record which fields can be inspected in full and where preview limits apply. | [Message review](../lib/screens/browser/approval_sheets.dart) | Pending | Pending |
| WSB-VERI-007 | 4.15 | Record when approval becomes available relative to the end of the message review, including with larger text. Users can still decline. | [Review controls](../test/browser_signing_review_test.dart) | Pending | Pending |

## Site, recipient and asset information

| WSB variant | Related WSC | Outcome to record | Reference | Android | iOS |
| --- | --- | --- | --- | --- | --- |
| WSB-THRE-001 | 4.3 | Users can distinguish recognized sites, unknown origins and self-reported WalletConnect identities. | [Identity labels](../lib/screens/browser/connect_consent.dart) | Pending | Pending |
| WSB-THRE-002 | 4.6 | Record how a recipient safety decision affects sending and which address reputation information the release uses. | [Recipient review](../test/send_recipient_review_test.dart) | Pending | Pending |
| WSB-THRE-003 | 4.4 | Record the site reputation policy, its source and update date, and the visible effect of a blocking advisory. | [Advisory display](../test/connect_consent_test.dart) | Pending | Pending |
| WSB-THRE-004 | 4.1, 4.2, 4.12 | Before connecting, users can identify the requester, selected accounts, shared information and permissions. Record what changes when they decline. | [Connection consent](../test/connect_consent_test.dart) | Pending | Pending |
| WSB-THRE-005 | 4.5, 4.7 | The send review distinguishes a first payment, a known recipient and unavailable history. Record what users see for similar addresses. | [Recipient status](../lib/screens/wallet/widgets/send_recipient_status.dart) | Pending | Pending |
| WSB-THRE-006 | 4.14, 4.21 | Record the full site identity visible at each decision, including which URL components and domain spellings are shown at supported text sizes. | [Origin display](../lib/screens/browser/connect_consent.dart) | Pending | Pending |
| WSB-THRE-007 | 2.6 | Record which unsolicited holdings are hidden, how users can change visibility and whether the behavior covers NFTs separately. | [Wallet holdings](../lib/screens/wallet/wallet_dashboard.dart) | Pending | Pending |

## Authentication and recovery

| WSB variant | Related WSC | Outcome to record | Reference | Android | iOS |
| --- | --- | --- | --- | --- | --- |
| WSB-PHYS-001 | 4.17, 4.18 | Record the recovery-copy warning, user choice and clipboard lifetime on each OS. Describe capture and app-switcher behavior separately. iOS cannot block individual screenshots. | [Recovery privacy](../lib/screens/wallet/widgets/recovery_privacy.dart) | Pending | Pending |
| WSB-PHYS-002~Mobile | 3.2, 3.3 | Record password requirements and device authentication choices for each wallet type. Distinguish unlocking the app from authorizing a signature. | [Wallet authentication](../lib/services/wallet/normal_wallet_biometrics.dart) and [seed setup](../lib/screens/wallet/create_seed_wallet_screen.dart) | Pending | Pending |
| WSB-PHYS-003 | 4.17, 4.19, 7.5 | Users see a warning and make an explicit choice before revealing recovery material. Record phrase and private-key flows separately. | [Phrase export](../test/inapp_export_screen_test.dart) and [key export](../test/private_key_export_screen_test.dart) | Pending | Pending |
| WSB-PHYS-004 | 3.1 | With lock enabled, users can lock immediately and see protected content covered until they choose to unlock. | [Lock settings](../test/app_lock_settings_test.dart) | Pending | Pending |
| WSB-PHYS-005 | 4.19, 7.1, 7.5 | Record the authorization needed to reveal a phrase or key and when the app hides it again. Keep native storage assurance separate. | [Phrase export](../test/inapp_export_screen_test.dart) and [key export](../test/private_key_export_screen_test.dart) | Pending | Pending |
| WSB-PHYS-006~Mobile | 3.4 | Record the selected timeout and actual lock behavior during inactivity, app switching, device lock and return to the app. | [Lock controller](../test/app_lock_controller_test.dart) | Pending | Pending |

## Browser-only variants

The distribution under review is a mobile wallet. These five variants concern a browser wallet or extension. The WSC numbers below show related topics for comparison. The mobile observations belong in the tables above.

| WSB variant | Related WSC | Browser wallet outcome | Mobile counterpart | Android | iOS |
| --- | --- | --- | --- | --- | --- |
| WSB-PERM-002~Browser | 2.3 | Unlock before acting on requests | PERM-002~Mobile | Not applicable | Not applicable |
| WSB-PERM-008~Browser | 2.1 | Consent to site access | PERM-010~Mobile and THRE-004 | Not applicable | Not applicable |
| WSB-PERM-010~Browser | 2.2, 6.2 | Confirmation of site requests | PERM-010~Mobile | Not applicable | Not applicable |
| WSB-PHYS-002~Browser | 3.2, 3.3 | Browser wallet authentication | PHYS-002~Mobile | Not applicable | Not applicable |
| WSB-PHYS-006~Browser | 3.4 | Automatic browser wallet lock | PHYS-006~Mobile | Not applicable | Not applicable |

## Maintaining the template

Run `python3 scripts/check_coinspect_evidence.py` from the project root to check the variant inventory, control references, local links and blank platform fields offline. When adopting a different Coinspect revision, reconcile the inventory and control review together. The checker reads documentation and file paths only.
