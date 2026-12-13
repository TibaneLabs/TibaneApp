import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../l10n/l10n.dart';
import '../../services/app_lock_controller.dart';
import '../../services/wallet/backup_check.dart';
import '../../services/wallet/connected_dapps.dart';
import '../../services/wallet/normal_wallet_biometrics.dart';
import '../../services/wallet/signing.dart';
import '../../services/wallet/token_allowances.dart';
import '../../services/wallet/wallet_export_format.dart';
import '../../services/wallet_service.dart';
import '../../theme/tibane_theme.dart';
import '../../widgets/tibane_card.dart';
import '../settings_screen.dart' show SettingsTile;
import '../wallet/backup_check_screen.dart';
import '../wallet/token_allowances_screen.dart';
import '../wallet/web3_connections_screen.dart';
import 'app_lock_settings_tile.dart';
import 'normal_wallet_biometrics_tile.dart';
import 'security_privacy_screen.dart' show MpcWalletSettingsScreen;

class SecurityCenterScreen extends StatefulWidget {
  const SecurityCenterScreen({super.key});

  @override
  State<SecurityCenterScreen> createState() => _SecurityCenterScreenState();
}

class _SecurityCenterScreenState extends State<SecurityCenterScreen> {
  int _revision = 0;

  void _refresh() => setState(() => _revision++);

  Future<void> _open(Widget page) async {
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => page));
    if (mounted) _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final wallet = context.watch<WalletService>();
    final backend = wallet.kind == WalletKind.inapp ? wallet.libwallet : null;
    final id = backend?.walletId;
    final active = id == null ? null : wallet.accountsService.walletsById[id];
    final account = wallet.currentAccount;
    final lock = context.watch<AppLockController?>();
    return Scaffold(
      backgroundColor: context.tibaneColors.background,
      appBar: AppBar(
        title: Text(l10n.securityCenterTitle),
        actions: [
          IconButton(
            tooltip: l10n.actionRefresh,
            onPressed: _refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (lock != null) ...[
                _Heading(l10n.securityCenterDevice),
                SettingsTile(
                  key: const Key('center-lock-settings'),
                  icon: lock.enabled
                      ? Icons.lock_outline
                      : Icons.lock_open_outlined,
                  title: l10n.appLockSettingTitle,
                  subtitle: _lockStatus(lock, l10n),
                  onTap: () => _open(AppLockSettingsScreen(controller: lock)),
                ),
                if (lock.ready && lock.enabled) ...[
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    key: const Key('center-lock-now'),
                    onPressed: lock.blocksContent || lock.busy
                        ? null
                        : lock.lockNow,
                    icon: const Icon(Icons.lock_clock_outlined),
                    label: Text(l10n.appLockNow),
                  ),
                ],
                const SizedBox(height: 16),
              ],
              _Heading(l10n.securityCenterWallet),
              if (id == null || backend == null || account?.isHardware == true)
                TibaneCard(
                  child: Text(
                    wallet.isConnected
                        ? l10n.securityExternalWalletNotice
                        : l10n.walletDetailsNoWallet,
                  ),
                )
              else
                // Discard prior asynchronous results when a user changes
                // account, refreshes or returns from a management screen.
                _WalletControls(
                  key: ValueKey((
                    _revision,
                    id,
                    backend.accountId,
                    backend.currentNetwork?.id,
                    account?.id,
                    active?.gen,
                    wallet.isConnected,
                  )),
                  wallet: wallet,
                  walletId: id,
                  open: _open,
                ),
            ],
          ),
        ),
      ),
    );
  }

  String _lockStatus(AppLockController lock, AppLocalizations l10n) {
    if (!lock.ready) {
      return lock.failure == null ? l10n.commonWorking : l10n.appLockLoadFailed;
    }
    if (!lock.enabled) return l10n.appLockOff;
    return l10n.securityCenterLock(
      l10n.appLockMinutes(lock.idleMinutes),
      lock.mode == AppLockMode.passcode
          ? l10n.appLockPasscodeOnly
          : l10n.appLockBiometrics,
    );
  }
}

class _WalletControls extends StatefulWidget {
  const _WalletControls({
    super.key,
    required this.wallet,
    required this.walletId,
    required this.open,
  });

  final WalletService wallet;
  final String walletId;
  final ValueChanged<Widget> open;

  @override
  State<_WalletControls> createState() => _WalletControlsState();
}

class _WalletControlsState extends State<_WalletControls> {
  late final _backup = checkWalletBackup(widget.wallet);
  late final _connections = _countConnections();

  Future<int?> _countConnections() async {
    final wallet = widget.wallet;
    final accounts = connectedAccountsFor(wallet, widget.walletId);
    if (accounts.isEmpty) return null;
    final entries = await listConnectedDapps(
      await wallet.libwallet.ensureClient(),
      accounts,
    );
    return entries.length;
  }

  @override
  Widget build(BuildContext context) {
    final wallet = widget.wallet;
    final backend = wallet.libwallet;
    final active = wallet.accountsService.walletsById[widget.walletId];
    final account = wallet.currentAccount;
    final selected =
        account?.isInApp == true &&
        account?.walletId == widget.walletId &&
        account?.accountId == backend.accountId;
    final l10n = context.l10n;
    final colors = context.tibaneColors;
    final mpc =
        active != null && active.threshold > 0 && active.keys.length > 1;
    final type = switch (active) {
      _ when mpc => l10n.securityCenterMpc,
      final w? when isNormalMnemonicWallet(w) => l10n.securityCenterSeed,
      final w? when isSingleDeviceKeyWallet(w) => l10n.backupCheckImportedKey,
      _ => null,
    };
    final scope = wallet.isConnected && selected
        ? allowanceScope(
            backend.accountId,
            backend.publicKey,
            backend.currentNetwork,
          )
        : null;
    final network = backend.currentNetwork;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          selected ? account!.label : active?.name ?? l10n.commonThisWallet,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        if (type != null) Text(type, style: TextStyle(color: colors.textMuted)),
        const SizedBox(height: 12),
        if (active != null && supportsNormalWalletBiometrics(active)) ...[
          NormalWalletBiometricsTile(backend: backend, wallet: active),
          const SizedBox(height: 8),
        ],
        FutureBuilder(
          future: _backup,
          builder: (_, snapshot) => SettingsTile(
            key: const Key('center-recovery'),
            icon: Icons.restore,
            title: l10n.backupCheckTitle,
            subtitle:
                snapshot.data?.label(l10n) ??
                (snapshot.hasError
                    ? l10n.backupCheckUnavailable
                    : l10n.commonWorking),
            onTap: () => widget.open(const BackupCheckScreen()),
          ),
        ),
        if (mpc) ...[
          const SizedBox(height: 8),
          SettingsTile(
            key: const Key('center-mpc'),
            icon: Icons.shield_outlined,
            title: l10n.securityMpcWalletTitle,
            onTap: () => widget.open(const MpcWalletSettingsScreen()),
          ),
        ],
        if (selected) ...[
          const SizedBox(height: 20),
          _Heading(l10n.securityCenterAccess),
          FutureBuilder(
            future: _connections,
            builder: (_, snapshot) => SettingsTile(
              key: const Key('center-sites'),
              icon: Icons.link,
              title: l10n.web3Title,
              subtitle: switch (snapshot.data) {
                0 => l10n.web3Empty,
                final count? => l10n.securityCenterConnections(count),
                null when snapshot.connectionState == ConnectionState.done =>
                  l10n.securityCenterUnavailable,
                _ => l10n.commonWorking,
              },
              onTap: () => widget.open(const Web3ConnectionsScreen()),
            ),
          ),
          const SizedBox(height: 8),
          if (scope != null && network != null)
            SettingsTile(
              key: const Key('center-approvals'),
              icon: Icons.fact_check_outlined,
              title: l10n.allowanceTitle,
              subtitle: _approvalStatus(
                context,
                network.name.isEmpty ? scope.networkId : network.name,
                TokenAllowancesScreen.lastScanFor(
                  scope.accountId,
                  scope.networkId,
                ),
              ),
              onTap: () => widget.open(const TokenAllowancesScreen()),
            )
          else
            Text(
              l10n.allowanceSelect,
              style: TextStyle(color: colors.textMuted),
            ),
          const SizedBox(height: 12),
          Text(
            l10n.securityCenterAccessNote,
            style: TextStyle(color: colors.textMuted),
          ),
        ],
      ],
    );
  }

  String _approvalStatus(
    BuildContext context,
    String network,
    AllowanceSummary? scan,
  ) {
    final l10n = context.l10n;
    if (scan == null) return '$network · ${l10n.securityCenterNoScan}';
    final date = scan.scannedAt.toLocal();
    final local = MaterialLocalizations.of(context);
    final when =
        '${local.formatMediumDate(date)} ${local.formatTimeOfDay(TimeOfDay.fromDateTime(date))}';
    return [
      network,
      l10n.securityCenterApprovalCount(scan.active, scan.unlimited),
      if (scan.partial) l10n.securityCenterPartial,
      l10n.securityCenterScanDate(when),
    ].join('\n');
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.label);

  final String label;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(
      label.toUpperCase(),
      style: context.tibaneMono(
        fontSize: 12,
        color: context.tibaneColors.textMuted,
      ),
    ),
  );
}
