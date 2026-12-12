import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:libwallet/libwallet.dart' show RemoteKeySession;
import 'package:provider/provider.dart';

import '../../l10n/l10n.dart';
import '../../services/wallet_service.dart';
import '../../theme/tibane_theme.dart';
import '../../widgets/tibane_card.dart';
import '../../utils/log.dart';
import '../../utils/wallet_error.dart';
import '../../widgets/wallet_error_display.dart';
import 'inapp_export_screen.dart';
import 'mpc_key_operation_intro_screen.dart';

/// 2FA device-share recovery screen (Atonline-parity §4.8). Signing is lockless
/// (per-transaction via the sign sheet), so there is no "unlock" — this screen
/// exists only for the case where a wallet's StoreKey (device share) isn't on
/// this device (cross-device backup import, fresh install after a data wipe).
/// It asks for the wallet password + a 2FA code, then runs the auto-reshare to
/// mint a fresh device share locally.
class InAppUnlockScreen extends StatefulWidget {
  /// Wallet to recover. Null = the active wallet. When set and not the active
  /// wallet, its metadata is loaded into the active slot so the reshare targets
  /// it (`LibwalletBackend.loadWalletForRecovery`).
  final String? walletId;

  /// Used only after the activation backup warning has been confirmed.
  final bool startActivation;

  const InAppUnlockScreen({
    super.key,
    this.walletId,
    this.startActivation = false,
  });

  @override
  State<InAppUnlockScreen> createState() => _InAppUnlockScreenState();
}

enum _Mode { probing, recovery, ready, error }

class _InAppUnlockScreenState extends State<InAppUnlockScreen> {
  final _pwCtrl = TextEditingController();
  final _codeCtrl = TextEditingController();
  _Mode _mode = _Mode.probing;
  bool _busy = false;
  String? _error;
  Object? _errorDetail;
  String? _notice; // e.g. "2FA key repaired — now verify to set up this device"
  RemoteKeySession? _recoverySession;

  /// When true the 2FA flow repairs the desynced server-side RemoteKey share
  /// from the backup copy (libwallet 0.4.76) instead of recovering the device
  /// key. Used when a restored wallet's recovery stalls ("participant stopped
  /// responding"). Repair uses its OWN fresh 2FA session; recovery then runs
  /// with another.
  bool _repairMode = false;

  /// True while showing activation guidance and optional troubleshooting.
  bool _choosing = true;
  bool _warningOpen = false;

  @override
  void initState() {
    super.initState();
    _choosing = !widget.startActivation;
    _probe();
  }

  Future<void> _beginActivation() async {
    if (_busy || _warningOpen) return;
    setState(() => _warningOpen = true);
    final confirmed = await showMpcActivationWarning(context);
    if (!mounted) return;
    setState(() {
      _warningOpen = false;
      if (confirmed) {
        _choosing = false;
        _repairMode = false;
        _error = null;
      }
    });
  }

  Future<void> _probe() async {
    final backend = context.read<WalletService>().libwallet;
    try {
      final targetId = widget.walletId ?? backend.walletId;
      if (targetId == null) throw StateError('No in-app wallet');
      if (targetId != backend.walletId &&
          !await backend.loadWalletForRecovery(targetId)) {
        throw StateError(backend.error ?? 'Could not load wallet');
      }
      final passwordOnly = await backend.walletCanSignWithoutDeviceShare(
        targetId,
      );
      if (!mounted) return;
      setState(() => _mode = passwordOnly ? _Mode.ready : _Mode.recovery);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _mode = _Mode.error;
        _error = walletErrorMessageForContext(context, error);
        _errorDetail = error;
      });
    }
  }

  @override
  void dispose() {
    _pwCtrl.dispose();
    _codeCtrl.dispose();
    super.dispose();
  }

  Future<void> _sendRecoveryCode() async {
    if (_busy) return;
    ScaffoldMessenger.of(context).clearSnackBars();
    final l10n = context.l10n;
    // Repair doesn't need the password (it pushes the backup share copy);
    // recovery does (it re-encrypts the fresh device key under it).
    if (!_repairMode && _pwCtrl.text.isEmpty) {
      setState(() => _error = l10n.inappUnlockErrEnterPassword);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _errorDetail = null;
    });
    final wallet = context.read<WalletService>();
    final session = await wallet.libwallet.startRemoteKeyReshare(
      password: _repairMode ? null : _pwCtrl.text,
    );
    if (!mounted) return;
    if (session == null) {
      logError(
        '[InAppUnlock._sendRecoveryCode] send code failed: ${wallet.libwallet.error}',
      );
      setState(() {
        _busy = false;
        _error = walletErrorMessageForContext(
          context,
          wallet.libwallet.error ?? 'Could not send verification code',
        );
        _errorDetail = wallet.libwallet.error;
      });
      return;
    }
    setState(() {
      _busy = false;
      _recoverySession = session;
    });
  }

  Future<void> _verifyAndRecover() async {
    if (_busy) return;
    final l10n = context.l10n;
    final session = _recoverySession;
    if (session == null) return;
    if (_codeCtrl.text.isEmpty) {
      setState(() => _error = l10n.errEnterVerificationCode);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _errorDetail = null;
    });
    final wallet = context.read<WalletService>();
    final ok = await wallet.libwallet.recoverDeviceShareVia2fa(
      sessionToken: session.session,
      code: _codeCtrl.text.trim(),
      password: _pwCtrl.text,
    );
    if (!mounted) return;
    if (ok) {
      await wallet.useLibwallet();
      if (!mounted) return;
      final saveNow = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          title: Text(l10n.postCreateBackupTitle),
          content: Text(l10n.recoveryUpdatedBackupBody),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(
                l10n.backupRestoreSetupLater,
                style: TextStyle(color: context.tibaneColors.textMuted),
              ),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(l10n.postCreateBackupButton),
            ),
          ],
        ),
      );
      if (!mounted) return;
      if (saveNow == true) {
        await Navigator.of(context).push<bool>(
          MaterialPageRoute(
            builder: (_) => const InAppExportScreen(showNext: true),
          ),
        );
        if (!mounted) return;
      }
      Navigator.of(context).pop(true);
    } else {
      logError(
        '[InAppUnlock._verifyAndRecover] 2FA recovery failed: ${wallet.libwallet.error}',
      );
      setState(() {
        _busy = false;
        _error = walletErrorMessageForContext(
          context,
          wallet.libwallet.error ?? '2FA recovery failed',
        );
        _errorDetail = wallet.libwallet.error;
        _recoverySession = null;
        _codeCtrl.clear();
      });
    }
  }

  Future<void> _verifyAndRepair() async {
    if (_busy) return;
    final l10n = context.l10n;
    final session = _recoverySession;
    if (session == null) return;
    if (_codeCtrl.text.isEmpty) {
      setState(() => _error = l10n.errEnterVerificationCode);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _errorDetail = null;
    });
    final wallet = context.read<WalletService>();
    final ok = await wallet.libwallet.repairRemoteKeyVia2fa(
      sessionToken: session.session,
      code: _codeCtrl.text.trim(),
    );
    if (!mounted) return;
    if (ok) {
      // Repaired. Recovery needs ANOTHER fresh session, so land in the
      // device-setup sub-flow with a note prompting the user to verify again.
      final l10nInner = context.l10n;
      setState(() {
        _busy = false;
        _repairMode = false;
        _choosing = false;
        _recoverySession = null;
        _codeCtrl.clear();
        _error = null;
        _notice = l10nInner.inappUnlockRepairFixed;
      });
    } else {
      logError(
        '[InAppUnlock._verifyAndRepair] repair failed: ${wallet.libwallet.error}',
      );
      setState(() {
        _busy = false;
        _error = walletErrorMessageForContext(
          context,
          wallet.libwallet.error ?? 'Repair failed',
        );
        _errorDetail = wallet.libwallet.error;
        _recoverySession = null;
        _codeCtrl.clear();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      backgroundColor: context.tibaneColors.background,
      appBar: AppBar(
        title: Text(
          _mode == _Mode.ready
              ? l10n.inappUnlockReadyTitle
              : l10n.inappUnlockTitle,
        ),
      ),
      body: SafeArea(
        child: switch (_mode) {
          _Mode.probing => Center(
            child: CircularProgressIndicator(
              color: context.tibaneColors.orange,
            ),
          ),
          _Mode.recovery =>
            _choosing
                ? SingleChildScrollView(
                    padding: const EdgeInsets.all(24),
                    child: _buildChooser(),
                  )
                : _buildFlow(),
          _Mode.ready => Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  l10n.inappUnlockPasswordOnlyReady,
                  style: TextStyle(
                    color: context.tibaneColors.textMuted,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 24),
                FilledButton(
                  onPressed: () => Navigator.of(context).pop(true),
                  child: Text(l10n.actionDone),
                ),
              ],
            ),
          ),
          _Mode.error => Padding(
            padding: const EdgeInsets.all(24),
            child: walletErrorCard(
              _errorDetail ?? _error!,
              onRetry: () {
                setState(() => _mode = _Mode.probing);
                _probe();
              },
            ),
          ),
        },
      ),
    );
  }

  /// Activation is the normal path; repair is secondary troubleshooting.
  Widget _buildChooser() {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l10n.inappUnlockChooserHeading,
          style: TextStyle(
            color: context.tibaneColors.text,
            fontSize: 16,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          l10n.inappUnlockChooserBody,
          style: TextStyle(color: context.tibaneColors.textMuted, height: 1.4),
        ),
        if (_notice != null) ...[
          const SizedBox(height: 12),
          Text(_notice!, style: TextStyle(color: context.tibaneColors.cyan)),
        ],
        const SizedBox(height: 20),
        _OptionCard(
          icon: Icons.phonelink_lock_outlined,
          recommended: true,
          title: l10n.inappUnlockSetupTitle,
          body: l10n.inappUnlockSetupBody,
          onTap: _busy || _warningOpen ? null : _beginActivation,
        ),
        const SizedBox(height: 16),
        ExpansionTile(
          key: const Key('recovery-troubleshooting'),
          tilePadding: EdgeInsets.zero,
          childrenPadding: const EdgeInsets.only(bottom: 12),
          shape: const Border(),
          collapsedShape: const Border(),
          leading: Icon(
            Icons.help_outline,
            color: context.tibaneColors.textMuted,
          ),
          title: Text(
            l10n.inappUnlockTroubleshootingTitle,
            style: TextStyle(
              fontSize: 14,
              color: context.tibaneColors.textMuted,
            ),
          ),
          children: [
            Text(
              l10n.inappUnlockRepairBody,
              style: TextStyle(
                color: context.tibaneColors.textMuted,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                icon: const Icon(Icons.healing_outlined, size: 20),
                label: Text(l10n.inappUnlockRepairAction),
                onPressed: _busy
                    ? null
                    : () => setState(() {
                        _choosing = false;
                        _repairMode = true;
                        _error = null;
                        _errorDetail = null;
                      }),
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// The 2FA flow for the chosen option (send code → enter code → submit).
  Widget _buildFlow() {
    final l10n = context.l10n;
    final codeSent = _recoverySession != null;
    final repair = _repairMode;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 24, 24, 12),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!codeSent)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: _busy
                          ? null
                          : () => setState(() {
                              _choosing = true;
                              _recoverySession = null;
                              _codeCtrl.clear();
                              _error = null;
                            }),
                      icon: const Icon(Icons.arrow_back, size: 16),
                      label: Text(l10n.actionBack),
                      style: TextButton.styleFrom(
                        foregroundColor: context.tibaneColors.textMuted,
                      ),
                    ),
                  ),
                Text(
                  repair
                      ? l10n.inappUnlockFlowRepairHeader
                      : l10n.inappUnlockSetupTitle,
                  style: TextStyle(
                    color: context.tibaneColors.text,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  repair
                      ? (codeSent
                            ? l10n.inappUnlockFlowRepairDescCode
                            : l10n.inappUnlockFlowRepairDescSend)
                      : (codeSent
                            ? l10n.inappUnlockFlowSetupDescCode
                            : l10n.inappUnlockFlowSetupDescSend),
                  style: TextStyle(
                    color: context.tibaneColors.textMuted,
                    height: 1.4,
                  ),
                ),
                // Single-device wallet: the committee has one device-key slot, so
                // "Set up this device" MOVES it here and retires any other phone set up
                // for this wallet. Warn only on the set-up path (repair doesn't touch
                // the device slot).
                if (!repair) ...[
                  const SizedBox(height: 12),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.info_outline,
                        color: context.tibaneColors.warning,
                        size: 16,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          l10n.inappUnlockSingleDeviceWarning,
                          style: TextStyle(
                            color: context.tibaneColors.warning,
                            fontSize: 12.5,
                            height: 1.35,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
                if (_notice != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _notice!,
                    style: TextStyle(color: context.tibaneColors.cyan),
                  ),
                ],
                const SizedBox(height: 24),
                // Password is only needed to set up the device key; repair pushes the
                // backup copy and needs no password.
                if (!repair && !codeSent)
                  TextField(
                    key: const Key('recovery-password-input'),
                    controller: _pwCtrl,
                    obscureText: true,
                    enabled: !_busy && !codeSent,
                    autofocus: !codeSent,
                    decoration: InputDecoration(
                      labelText: l10n.inappUnlockPasswordLabel,
                    ),
                  ),
                if (codeSent) ...[
                  TextField(
                    key: const Key('recovery-code-input'),
                    controller: _codeCtrl,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    enabled: !_busy,
                    autofocus: true,
                    onTapOutside: (_) => FocusScope.of(context).unfocus(),
                    onSubmitted: (_) =>
                        repair ? _verifyAndRepair() : _verifyAndRecover(),
                    decoration: InputDecoration(
                      labelText: l10n.labelVerificationCode,
                    ),
                  ),
                ],
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _error!,
                    style: TextStyle(color: context.tibaneColors.error),
                  ),
                  if (_errorDetail != null)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        onPressed: () => showWalletErrorDetails(
                          context,
                          WalletError.from(_errorDetail!),
                        ),
                        child: Text(l10n.walletErrorDetails),
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (codeSent)
                TextButton(
                  onPressed: _busy
                      ? null
                      : () => setState(() {
                          _recoverySession = null;
                          _codeCtrl.clear();
                          _error = null;
                        }),
                  child: Text(
                    l10n.inappUnlockResendCode,
                    style: TextStyle(color: context.tibaneColors.orange),
                  ),
                ),
              FilledButton(
                key: const Key('recovery-confirm'),
                onPressed: _busy
                    ? null
                    : (codeSent
                          ? (repair ? _verifyAndRepair : _verifyAndRecover)
                          : _sendRecoveryCode),
                style: FilledButton.styleFrom(
                  backgroundColor: context.tibaneColors.orange,
                  foregroundColor: TibaneColors.black,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
                child: Text(
                  _busy
                      ? (codeSent
                            ? (repair
                                  ? l10n.inappUnlockRepairing
                                  : l10n.commonVerifying)
                            : l10n.commonSending)
                      : (codeSent
                            ? (repair
                                  ? l10n.inappUnlockRepairAction
                                  : l10n.inappUnlockVerifySetup)
                            : l10n.inappUnlockSendCode),
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Recommended activation action with a plain-language description.
class _OptionCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String body;
  final VoidCallback? onTap;
  final bool recommended;

  const _OptionCard({
    required this.icon,
    required this.title,
    required this.body,
    required this.onTap,
    this.recommended = false,
  });

  @override
  Widget build(BuildContext context) {
    return TibaneCard(
      onTap: onTap,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: context.tibaneColors.orange, size: 24),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (recommended) ...[
                  Text(
                    context.l10n.inappUnlockRecommended,
                    style: TextStyle(
                      color: context.tibaneColors.orange,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                ],
                Text(
                  title,
                  style: TextStyle(
                    color: context.tibaneColors.text,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  body,
                  style: TextStyle(
                    color: context.tibaneColors.textMuted,
                    fontSize: 13,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: EdgeInsets.only(left: 8, top: 2),
            child: Icon(
              Icons.chevron_right,
              color: context.tibaneColors.textDim,
              size: 20,
            ),
          ),
        ],
      ),
    );
  }
}
