import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../l10n/l10n.dart';
import '../../services/wallet_service.dart';
import '../../services/app_lock_controller.dart';
import 'app_lock_settings_tile.dart';
import '../../services/wallet/normal_wallet_biometrics.dart';
import 'normal_wallet_biometrics_tile.dart';
import '../../theme/tibane_theme.dart';
import '../../widgets/tibane_card.dart';
import '../../widgets/gradient_button.dart';
import '../settings_screen.dart' show SettingsTile;
import '../wallet/cloud_backup_screen.dart';
import '../wallet/inapp_unlock_screen.dart';
import '../wallet/inapp_export_screen.dart';
import '../wallet/mpc_key_operation_intro_screen.dart';
import '../wallet/new_recovery_contact_screen.dart';
import '../wallet/post_create_backup_screen.dart';
import '../wallet/widgets/authorize_and_sign.dart' show collectManagementKeys;
import '../../utils/log.dart';
import '../../widgets/wallet_error_display.dart';
import '../../utils/context_extensions.dart';

bool _hasActiveMpcWallet(WalletService wallet) {
  if (wallet.kind != WalletKind.inapp || !wallet.libwallet.hasWallet) {
    return false;
  }
  final active = wallet.accountsService.walletsById[wallet.libwallet.walletId];
  return active != null &&
      active.protocol != 'mnemonic' &&
      active.threshold > 0 &&
      active.keys.length > 1;
}

void _showMpcOnlyNotice(BuildContext context) {
  final messenger = ScaffoldMessenger.of(context);
  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(
    SnackBar(
      content: Text(context.l10n.securityMpcWalletsOnly),
      duration: const Duration(seconds: 3),
    ),
  );
}

class SecurityPrivacyScreen extends StatelessWidget {
  const SecurityPrivacyScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final appLock = context.watch<AppLockController?>();
    final wallet = context.watch<WalletService>();
    final inapp = wallet.kind == WalletKind.inapp;
    final hasInappWallet = inapp && wallet.libwallet.hasWallet;
    final accountWallet =
        wallet.accountsService.walletsById[wallet.libwallet.walletId];
    final mpcAvailable = _hasActiveMpcWallet(wallet);
    // Keep cloud restore reachable before a wallet has been loaded.
    final canOpenMpc = mpcAvailable || !wallet.libwallet.hasWallet;

    return Scaffold(
      backgroundColor: context.tibaneColors.background,
      appBar: AppBar(title: Text(l10n.settingsSecurityPrivacyTitle)),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            children: [
              if (appLock != null) ...[
                SettingsTile(
                  key: const Key('app-lock-settings-entry'),
                  icon: Icons.lock_outline,
                  title: l10n.appLockSettingTitle,
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) =>
                          AppLockSettingsScreen(controller: appLock),
                    ),
                  ),
                ),
                const SizedBox(height: 6),
              ],
              if (hasInappWallet &&
                  accountWallet != null &&
                  supportsNormalWalletBiometrics(accountWallet)) ...[
                NormalWalletBiometricsTile(
                  key: ValueKey('normal-biometrics-${accountWallet.id}'),
                  backend: wallet.libwallet,
                  wallet: accountWallet,
                ),
                const SizedBox(height: 6),
              ],
              Opacity(
                opacity: canOpenMpc ? 1 : 0.45,
                child: SettingsTile(
                  key: const Key('mpc-wallet-settings-entry'),
                  icon: Icons.shield_outlined,
                  title: l10n.securityMpcWalletTitle,
                  onTap: () {
                    if (!canOpenMpc) {
                      _showMpcOnlyNotice(context);
                      return;
                    }
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => const MpcWalletSettingsScreen(),
                      ),
                    );
                  },
                ),
              ),
              if (!hasInappWallet) ...[
                const SizedBox(height: 6),
                TibaneCard(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    l10n.securityExternalWalletNotice,
                    style: TextStyle(color: context.tibaneColors.textMuted),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class MpcWalletSettingsScreen extends StatelessWidget {
  const MpcWalletSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final wallet = context.watch<WalletService>();
    final isMpc = _hasActiveMpcWallet(wallet);
    final active =
        wallet.accountsService.walletsById[wallet.libwallet.walletId];
    final hasStore = active?.keys.any((key) => key.isStoreKey) ?? false;
    final hasRemote = active?.keys.any((key) => key.isRemoteKey) ?? false;
    final hasPassword = active?.keys.any((key) => key.isPassword) ?? false;

    Widget option({
      required Key key,
      required IconData icon,
      required String title,
      required String subtitle,
      required VoidCallback onTap,
      required bool enabled,
    }) => Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Opacity(
        opacity: enabled ? 1 : 0.45,
        child: SettingsTile(
          key: key,
          icon: icon,
          title: title,
          subtitle: subtitle,
          onTap: enabled ? onTap : () => _showMpcOnlyNotice(context),
        ),
      ),
    );

    return Scaffold(
      backgroundColor: context.tibaneColors.background,
      appBar: AppBar(title: Text(l10n.securityMpcWalletTitle)),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            children: [
              option(
                key: const Key('mpc-change-password'),
                icon: Icons.password_outlined,
                title: l10n.securityChangePasswordTitle,
                subtitle: l10n.securityChangePasswordSubtitle,
                enabled: isMpc && hasPassword,
                onTap: () => _changePassword(context, wallet),
              ),
              option(
                key: const Key('mpc-reset-device-key'),
                icon: Icons.refresh,
                title: l10n.securityResetDeviceKeyTitle,
                subtitle: l10n.securityResetDeviceKeySubtitle,
                enabled: isMpc && hasStore,
                onTap: () => _rotateDeviceShare(context, wallet),
              ),
              option(
                key: const Key('mpc-reset-2fa'),
                icon: Icons.sms_outlined,
                title: l10n.securityReset2faTitle,
                subtitle: l10n.securityReset2faSubtitle,
                enabled: isMpc && hasStore && hasRemote,
                onTap: () => _rotateRemoteKey(context, wallet),
              ),
              option(
                key: const Key('mpc-change-contact'),
                icon: Icons.contact_mail_outlined,
                title: l10n.securityChangeContactTitle,
                subtitle: l10n.securityChangeContactSubtitle,
                enabled: isMpc && hasStore && hasRemote && hasPassword,
                onTap: () => _changeContact(context, wallet),
              ),
              option(
                key: const Key('mpc-set-up-signing'),
                icon: Icons.healing_outlined,
                title: l10n.securitySetUpSigningTitle,
                subtitle: l10n.securitySetUpSigningSubtitle,
                enabled: isMpc && hasStore,
                onTap: () => _recoverDeviceShare(context, wallet),
              ),
              option(
                key: const Key('mpc-cloud-backup'),
                icon: Icons.cloud_outlined,
                title: l10n.securityCloudBackupTitle,
                subtitle: l10n.securityCloudBackupSubtitle,
                enabled: isMpc || !wallet.libwallet.hasWallet,
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const CloudBackupScreen()),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Run a slow key-management op behind a non-dismissible progress dialog, so
  /// tapping "OK" gives immediate feedback instead of a silently-closed modal
  /// (the reshare is a networked TSS ceremony that can take several seconds).
  /// The dialog is torn down when [op] settles, whatever the outcome.
  Future<T> _withProgress<T>(
    BuildContext context,
    String message,
    Future<T> Function() op,
  ) async {
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (BuildContext context) => PopScope(
          canPop: false,
          child: AlertDialog(
            backgroundColor: context.tibaneColors.card,
            content: Row(
              children: [
                SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: context.tibaneColors.orange,
                  ),
                ),
                const SizedBox(width: 18),
                Expanded(
                  child: Text(
                    message,
                    style: TextStyle(color: context.tibaneColors.textMuted),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    try {
      return await op();
    } finally {
      if (context.mounted) {
        Navigator.of(context, rootNavigator: true).pop();
      }
    }
  }

  Future<void> _changePassword(
    BuildContext context,
    WalletService wallet,
  ) async {
    final pending = await wallet.libwallet.hasPendingPasswordRotation();
    if (!context.mounted) return;
    final result = await showDialog<_PasswordChange>(
      context: context,
      builder: (_) => _ChangePasswordDialog(incomplete: pending),
    );
    if (result == null) return;
    if (!context.mounted) return;
    final l10n = context.l10n;
    final messenger = context.messenger;
    // A reshare re-splits the wallet secret, so the RemoteKey share must be
    // re-pushed under a fresh, active session — minting it sends a 2FA code.
    // Each wallet of the group (Solana + EVM/Bitcoin) gets its own session,
    // so the user enters one code per wallet; the progress dialog is lowered
    // while a code is asked for.
    var cancelled = false;
    final progress = _ProgressDialog(context, l10n.securitySendingCode);
    final ok = await wallet.libwallet.changePassword(
      oldPassword: result.oldPassword,
      newPassword: result.newPassword,
      requestCode: (session, step, steps) async {
        progress.hide();
        if (!context.mounted) return null;
        final code = await showDialog<String>(
          context: context,
          builder: (_) => _CodeEntryDialog(
            length: session.length,
            step: steps > 1 ? step : null,
            steps: steps,
          ),
        );
        if (code == null || code.isEmpty || !context.mounted) {
          cancelled = true;
          return null;
        }
        progress.show(l10n.securityChangingPassword);
        return code;
      },
    );
    progress.hide();
    if (!context.mounted) return;
    if (!ok &&
        cancelled &&
        !await wallet.libwallet.hasPendingPasswordRotation()) {
      return;
    }
    if (!context.mounted) return;
    if (ok) {
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.securityPasswordChanged)),
      );
    } else {
      logError(
        '[SecurityPrivacy._changePassword] failed: ${wallet.libwallet.error}',
      );
      showWalletError(
        context,
        wallet.libwallet.error ?? 'Change password failed',
      );
    }
  }

  Future<void> _changeContact(
    BuildContext context,
    WalletService wallet,
  ) async {
    final backend = wallet.libwallet;
    final walletId = backend.walletId;
    if (walletId == null) return;
    final l10n = context.l10n;
    final confirmed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => MpcActivationWarningScreen(
          body: l10n.securityChangeContactBackupWarning,
        ),
      ),
    );
    if (confirmed != true || !context.mounted || backend.walletId != walletId) {
      return;
    }
    final contact = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const NewRecoveryContactScreen()),
    );
    if (contact == null || !context.mounted || backend.walletId != walletId) {
      return;
    }
    final creds = await collectManagementKeys(
      context,
      title: l10n.securityChangeContactTitle,
      purpose: l10n.securityChangeContactPurpose,
    );
    if (creds == null || !context.mounted) return;
    final device = creds.storeKeyPriv;
    if (device == null) {
      showWalletError(context, l10n.authSignNotSetUpManage);
      return;
    }
    final progress = _ProgressDialog(context, l10n.securitySendingCode);
    ({Set<String> changed, Set<String> backupIds, bool backupReady}) result;
    try {
      result = await backend.changeRecoveryContact(
        identifier: contact,
        password: creds.password,
        devicePrivate: device,
        expectedWalletId: walletId,
        confirmActiveOnly: () async {
          progress.hide();
          if (!context.mounted) return false;
          final confirmed =
              await showDialog<bool>(
                context: context,
                builder: (dialog) => AlertDialog(
                  title: Text(l10n.securityChangeContactActiveOnlyTitle),
                  content: Text(l10n.securityChangeContactActiveOnlyBody),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(dialog, false),
                      child: Text(l10n.actionCancel),
                    ),
                    TextButton(
                      onPressed: () => Navigator.pop(dialog, true),
                      child: Text(l10n.actionConfirm),
                    ),
                  ],
                ),
              ) ==
              true;
          if (confirmed && context.mounted) {
            progress.show(l10n.securitySendingCode);
            return true;
          }
          return false;
        },
        requestCode: (session, step, steps) async {
          progress.hide();
          if (!context.mounted) return null;
          final code = await showDialog<String>(
            context: context,
            builder: (_) => _CodeEntryDialog(
              length: session.length,
              step: steps > 1 ? step : null,
              steps: steps,
            ),
          );
          if (code != null && context.mounted) {
            progress.show(l10n.securityChangeContactProgress);
          }
          return code;
        },
      );
    } finally {
      progress.hide();
    }
    if (!context.mounted) return;
    if (result.changed.isEmpty) {
      if (backend.error != null) showWalletError(context, backend.error!);
      return;
    }
    if (!result.backupReady) {
      showWalletError(context, l10n.securityChangeContactBackupUnverified);
      return;
    }
    final backup = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(
          backend.error == null
              ? l10n.securityChangeContactSuccess
              : l10n.securityChangeContactPartial,
        ),
        content: Text(l10n.securityChangeContactSaveBackup),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(l10n.actionCancel),
          ),
          GradientButton(
            label: l10n.postCreateBackupButton,
            onPressed: () => Navigator.pop(dialog, true),
          ),
        ],
      ),
    );
    if (backup != true || !context.mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => InAppExportScreen(walletIds: result.backupIds),
      ),
    );
  }

  Future<void> _rotateRemoteKey(
    BuildContext context,
    WalletService wallet,
  ) async {
    final l10n = context.l10n;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: context.tibaneColors.card,
        title: Text(l10n.securityRotate2faDialogTitle),
        content: Text(
          l10n.securityRotate2faDialogBody,
          style: TextStyle(color: context.tibaneColors.textMuted),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(l10n.actionCancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(
              l10n.securityRotate2faStart,
              style: TextStyle(color: context.tibaneColors.orange),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    if (!context.mounted) return;
    final messenger = context.messenger;
    final session = await wallet.libwallet.startRemoteKeyReshare();
    if (session == null) {
      logError(
        '[SecurityPrivacy._rotateRemoteKey] reshare start failed: ${wallet.libwallet.error}',
      );
      if (!context.mounted) return;
      showWalletError(
        context,
        wallet.libwallet.error ?? 'Reshare start failed',
      );
      return;
    }
    if (!context.mounted) return;
    final code = await showDialog<String>(
      context: context,
      builder: (_) => _CodeEntryDialog(length: session.length),
    );
    if (code == null || code.isEmpty) return;
    final ok = await wallet.libwallet.completeRemoteKeyReshare(
      session: session.session,
      code: code,
    );
    if (!context.mounted) return;
    if (ok) {
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.security2faShareRotated)),
      );
    } else {
      logError(
        '[SecurityPrivacy._rotateRemoteKey] reshare failed: ${wallet.libwallet.error}',
      );
      showWalletError(context, wallet.libwallet.error ?? 'Reshare failed');
    }
  }

  /// Explicit 2FA device-share recovery (Atonline-parity §4.8). Routes to the
  /// unlock screen's recovery mode, which re-mints this device's StoreKey share
  /// via 2FA. Reachable when signing can't read the device key (cross-device).
  Future<void> _recoverDeviceShare(
    BuildContext context,
    WalletService wallet,
  ) async {
    final walletId = wallet.libwallet.walletId;
    if (walletId == null) return;
    final confirmed = await showMpcActivationWarning(context);
    if (!confirmed || !context.mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) =>
            InAppUnlockScreen(walletId: walletId, startActivation: true),
      ),
    );
  }

  Future<void> _rotateDeviceShare(
    BuildContext context,
    WalletService wallet,
  ) async {
    final l10n = context.l10n;
    final confirmed = await showMpcKeyOperationIntro(
      context,
      MpcKeyOperation.resetDeviceKey,
    );
    if (confirmed != true) return;
    if (!context.mounted) return;
    // 6D: collect the wallet credentials (biometric StoreKey + password) via the
    // management-auth sheet instead of the legacy full-screen unlock.
    final creds = await collectManagementKeys(
      context,
      title: 'Rotate device share',
      purpose: "rotate this device's key share",
    );
    if (creds == null || !context.mounted) return;
    final messenger = context.messenger;
    // Rotation is a reshare → needs a fresh RemoteKey session (2FA code).
    final session = await _withProgress(
      context,
      l10n.securitySendingCode,
      () => wallet.libwallet.startRemoteKeyReshare(),
    );
    if (!context.mounted) return;
    if (session == null) {
      logError(
        '[SecurityPrivacy._rotateDeviceShare] reshare start failed: ${wallet.libwallet.error}',
      );
      showWalletError(context, wallet.libwallet.error ?? 'Could not send code');
      return;
    }
    final code = await showDialog<String>(
      context: context,
      builder: (_) => _CodeEntryDialog(length: session.length),
    );
    if (code == null || code.isEmpty) return;
    if (!context.mounted) return;
    final ok = await _withProgress(
      context,
      l10n.securityRotatingDeviceShare,
      () => wallet.libwallet.rotateDeviceShare(
        sessionToken: session.session,
        code: code,
        password: creds.password,
        storeKeyPriv: creds.storeKeyPriv,
      ),
    );
    if (!context.mounted) return;
    if (ok) {
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.securityDeviceShareRotated)),
      );
    } else {
      logError(
        '[SecurityPrivacy._rotateDeviceShare] rotate failed: ${wallet.libwallet.error}',
      );
      showWalletError(context, wallet.libwallet.error ?? 'Rotate failed');
    }
  }
}

class _PasswordChange {
  final String oldPassword;
  final String newPassword;

  const _PasswordChange(this.oldPassword, this.newPassword);
}

class _ChangePasswordDialog extends StatefulWidget {
  const _ChangePasswordDialog({this.incomplete = false});
  final bool incomplete;

  @override
  State<_ChangePasswordDialog> createState() => _ChangePasswordDialogState();
}

class _ChangePasswordDialogState extends State<_ChangePasswordDialog> {
  final _oldCtrl = TextEditingController();
  final _newCtrl = TextEditingController();
  final _confirmCtrl = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _oldCtrl.dispose();
    _newCtrl.dispose();
    _confirmCtrl.dispose();
    super.dispose();
  }

  void _submit() {
    final l10n = context.l10n;
    final oldPw = _oldCtrl.text;
    final newPw = _newCtrl.text;
    final confirm = _confirmCtrl.text;
    if (oldPw.isEmpty) {
      logError(
        '[SecurityPrivacy._ChangePasswordDialog] validation error: current password empty',
      );
      setState(() => _error = l10n.securityPwEnterCurrent);
      return;
    }
    if (newPw.length < 8) {
      logError(
        '[SecurityPrivacy._ChangePasswordDialog] validation error: new password too short',
      );
      setState(() => _error = l10n.securityPwTooShort);
      return;
    }
    if (newPw != confirm) {
      logError(
        '[SecurityPrivacy._ChangePasswordDialog] validation error: new passwords do not match',
      );
      setState(() => _error = l10n.securityPwNoMatch);
      return;
    }
    Navigator.of(context).pop(_PasswordChange(oldPw, newPw));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      backgroundColor: context.tibaneColors.card,
      title: Text(l10n.securityChangePasswordTitle),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.incomplete)
            Text(
              l10n.walletPasswordUpdateIncomplete,
              style: TextStyle(color: context.tibaneColors.orange),
            ),
          TextField(
            controller: _oldCtrl,
            obscureText: true,
            decoration: InputDecoration(labelText: l10n.securityPwCurrentLabel),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _newCtrl,
            obscureText: true,
            decoration: InputDecoration(labelText: l10n.securityPwNewLabel),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _confirmCtrl,
            obscureText: true,
            decoration: InputDecoration(labelText: l10n.securityPwConfirmLabel),
          ),
          if (_error != null) ...[
            const SizedBox(height: 10),
            Text(_error!, style: TextStyle(color: context.tibaneColors.error)),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.actionCancel),
        ),
        TextButton(
          onPressed: _submit,
          child: Text(
            l10n.securityPwChangeAction,
            style: TextStyle(color: context.tibaneColors.orange),
          ),
        ),
      ],
    );
  }
}

class _CodeEntryDialog extends StatefulWidget {
  final int length;

  /// When set, which of [steps] wallets this code is for (password changes
  /// need one code per wallet).
  final int? step;
  final int steps;

  const _CodeEntryDialog({required this.length, this.step, this.steps = 1});

  @override
  State<_CodeEntryDialog> createState() => _CodeEntryDialogState();
}

class _CodeEntryDialogState extends State<_CodeEntryDialog> {
  final _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      backgroundColor: context.tibaneColors.card,
      title: Text(l10n.securityCodeEntryTitle),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l10n.securityCodeEntryBody(widget.length),
            style: TextStyle(color: context.tibaneColors.textMuted),
          ),
          if (widget.step != null) ...[
            const SizedBox(height: 8),
            Text(
              l10n.securityCodeEntryStep(widget.step!, widget.steps),
              style: TextStyle(color: context.tibaneColors.textMuted),
            ),
          ],
          const SizedBox(height: 12),
          TextField(
            controller: _ctrl,
            keyboardType: TextInputType.number,
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(widget.length),
            ],
            autofocus: true,
            decoration: InputDecoration(labelText: l10n.securityCodeLabel),
            style: context.tibaneMono(fontSize: 18),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.actionCancel),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, _ctrl.text.trim()),
          child: Text(
            l10n.securityCodeVerify,
            style: TextStyle(color: context.tibaneColors.orange),
          ),
        ),
      ],
    );
  }
}

/// A non-dismissible progress dialog that can be lowered and raised again
/// around another dialog (the per-wallet 2FA code prompts).
class _ProgressDialog {
  _ProgressDialog(this._context, String message) {
    show(message);
  }

  final BuildContext _context;
  bool _visible = false;

  void show(String message) {
    if (_visible || !_context.mounted) return;
    _visible = true;
    unawaited(
      showDialog<void>(
        context: _context,
        barrierDismissible: false,
        builder: (context) => PopScope(
          canPop: false,
          child: AlertDialog(
            backgroundColor: context.tibaneColors.card,
            content: Row(
              children: [
                SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: context.tibaneColors.orange,
                  ),
                ),
                const SizedBox(width: 18),
                Expanded(
                  child: Text(
                    message,
                    style: TextStyle(color: context.tibaneColors.textMuted),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void hide() {
    if (!_visible) return;
    _visible = false;
    if (_context.mounted) Navigator.of(_context, rootNavigator: true).pop();
  }
}
