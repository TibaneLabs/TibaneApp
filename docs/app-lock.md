# Optional App Lock

Open **Settings → Security Center → App lock** or use **Security & Privacy**.
The welcome screen also offers setup before a wallet exists. The same lock
covers seed, imported-key, MPC, external-wallet and onboarding screens.

The default is Off. Enabling biometric mode verifies enrolled biometrics.
Unlocking supports the system device-passcode fallback. Existing biometric
opt-ins are preserved.

With app lock enabled, **Lock now** is available in the Security Center and
app lock settings. The app also locks after five minutes of inactivity by
default. Choose 1, 5, 10 or 15 minutes. Touches, scrolling, hardware key
presses and edits in a focused text field count as activity. Manual and
idle locks wait for an explicit tap on **Unlock** before prompting.

On iOS, iPhone passcode only uses a fresh Keychain read restricted by Apple's
device-passcode access control. The app uses a temporary non-secret marker
for the check. It never handles the device passcode or falls back to
biometrics in this mode. A passcode is required to switch away from that mode
or turn it off. The app saves the selected mode and idle interval.

No wallet password, recovery words or signing credentials are collected by
this feature. Wallet transaction authorization remains separate and unchanged.

The MaterialApp builder wraps the root Navigator. Until the saved setting
loads, protected content is hidden. When enabled, a cold launch or return
from the background requires authentication. Route pushes, dialogs,
deep links and app messages cannot cover the lock screen. Flutter content
is also obscured while inactive, without treating the OS authentication prompt
itself as another background lock.

Cancelled or failed authentication keeps the app locked, with an explicit
retry action and no prompt loop. A timed-out prompt is cancelled. An
authentication response from before a background transition cannot unlock
the new session. Configuration-loading failure hides content until retry.

App lock controls access to the interface on this installation. It persists
across wallet removal. Key protection, screen capture controls and recovery
are separate. Automated tests simulate OS authentication. Use the
[release checklist](mobile-release-assurance.md) to record device results.
