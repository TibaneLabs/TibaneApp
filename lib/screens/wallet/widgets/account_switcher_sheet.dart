import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:libwallet/libwallet.dart' show SigningKey;
import 'package:provider/provider.dart';

import '../../../l10n/l10n.dart';
import '../add_hardware_wallet_screen.dart';
import '../../../services/wallet/hardware_wallet.dart';
import '../../../services/wallet/logical_wallet.dart';
import '../../../services/wallet/unified_account.dart';
import '../../../services/wallet_service.dart';
import '../../../theme/tibane_theme.dart';
import '../../../widgets/wallet_error_display.dart';
import '../../../utils/context_extensions.dart';
import '../create_account_screen.dart';
import '../inapp_import_screen.dart';
import '../inapp_import_private_key_screen.dart';
import '../wallet_create_options_screen.dart';
import 'account_switcher_view_model.dart';
import 'orange_network_mark.dart';
import 'sign_sheet.dart';

enum _AddAccountChoice {
  createAccount,
  importAccount,
  createWallet,
  importWallet,
}

/// Open the account switcher (Atonline-parity §4.1/§4.2, Phase 4b-2): the unified
/// list of in-app accounts (across all wallets) + the connected MWA account,
/// with tap-to-switch, add-account (D10), and connect-external (D11).
Future<void> showAccountSwitcher(
  BuildContext context, {
  VoidCallback? onOpenWallet,
}) {
  unawaited(context.read<WalletService>().refreshAccounts());
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: Colors.black.withValues(alpha: 0.58),
    transitionDuration: const Duration(milliseconds: 220),
    pageBuilder: (ctx, _, _) {
      final screenWidth = MediaQuery.sizeOf(ctx).width;
      final width = math.min(screenWidth * 0.75, 333.0);
      return Align(
        alignment: Alignment.centerRight,
        child: Material(
          color: context.tibaneColors.card,
          child: SizedBox(
            width: width,
            height: double.infinity,
            child: AccountSwitcherSheet(onOpenWallet: onOpenWallet),
          ),
        ),
      );
    },
    transitionBuilder: (_, animation, _, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeInCubic,
      );
      return SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(1, 0),
          end: Offset.zero,
        ).animate(curved),
        child: child,
      );
    },
  );
}

class AccountSwitcherSheet extends StatefulWidget {
  const AccountSwitcherSheet({super.key, this.onOpenWallet});

  final VoidCallback? onOpenWallet;

  @override
  State<AccountSwitcherSheet> createState() => _AccountSwitcherSheetState();
}

class _AccountSwitcherSheetState extends State<AccountSwitcherSheet> {
  bool _switching = false;

  Future<void> _select(
    WalletService wallet,
    UnifiedAccount account, {
    bool accountOnly = false,
  }) async {
    if (_switching) return;
    setState(() => _switching = true);
    final route = ModalRoute.of(context);
    try {
      final ok = await wallet.selectWalletView(
        account,
        accountOnly: accountOnly,
      );
      if (!mounted || route?.isCurrent != true) return;
      if (ok) {
        Navigator.of(context).pop();
        if (accountOnly) widget.onOpenWallet?.call();
      } else {
        showWalletError(
          context,
          wallet.libwallet.error ?? context.l10n.accountSwitcherSwitchFailed,
        );
      }
    } catch (_) {
      if (mounted && route?.isCurrent == true) {
        showWalletError(context, context.l10n.accountSwitcherSwitchFailed);
      }
    } finally {
      if (mounted) setState(() => _switching = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Consumer<WalletService>(
      builder: (context, wallet, _) {
        final accounts = wallet.accounts;
        final current = wallet.currentAccount;
        final groups = walletAccountGroups(wallet, l10n.walletsMgmtUnnamed);
        final selected = activeWalletGroup(wallet, groups);
        final focused = focusedAdditionalWalletAccount(wallet, selected);
        final target = addAccountTarget(accounts, current);
        final external = accounts.where(
          (account) =>
              account.isExternal &&
              !wallet.accountsService.isHiddenInSidebar(account),
        );
        final showMwaConnect = Platform.isAndroid && !wallet.mwa.isConnected;
        void openHardware([HardwareKind? kind]) {
          final navigator = Navigator.of(context);
          navigator.pop();
          unawaited(
            navigator.push(
              MaterialPageRoute(
                builder: (_) => AddHardwareWalletScreen(initialKind: kind),
              ),
            ),
          );
        }

        return SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 12, 10, 10),
                child: Row(
                  children: [
                    Expanded(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          l10n.settingsWalletsAccountsTitle,
                          maxLines: 1,
                          style: context.textTheme.titleLarge,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: l10n.actionClose,
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close),
                      color: context.tibaneColors.textMuted,
                    ),
                  ],
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(14, 4, 14, 18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final group in groups)
                        ..._groupRows(
                          wallet,
                          group,
                          selected: group.id == selected?.id,
                          focused: focused,
                        ),
                      for (final account in external)
                        _WalletTile(
                          id: account.id,
                          name: account.label,
                          selected: account.id == current?.id,
                          onTap: _switching
                              ? null
                              : () => _select(wallet, account),
                        ),
                      const SizedBox(height: 8),
                      _PrimaryActionTile(
                        icon: Icons.add_circle_outline,
                        label: l10n.accountSwitcherAddAccount,
                        onTap: () => _showAddAccount(context, wallet, target),
                      ),
                      const SizedBox(height: 8),
                      OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: context.tibaneColors.orange,
                          side: BorderSide(color: context.tibaneColors.orange),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          minimumSize: const Size(0, 48),
                        ),
                        onPressed: () => openHardware(HardwareKind.catcard),
                        child: Text(
                          l10n.accountSwitcherConnectCatCard,
                          textAlign: TextAlign.center,
                        ),
                      ),
                      _ActionTile(
                        icon: Icons.usb,
                        label: l10n.hwAddTitle,
                        onTap: openHardware,
                      ),
                      if (showMwaConnect)
                        _ActionTile(
                          icon: Icons.usb,
                          label: l10n.accountSwitcherConnectExternal,
                          onTap: () async {
                            final messenger = context.messenger;
                            Navigator.pop(context);
                            if (!await wallet.connectMwa()) {
                              messenger.showSnackBar(
                                SnackBar(
                                  content: Text(
                                    wallet.mwa.error ??
                                        l10n.accountSwitcherNoWalletApp,
                                  ),
                                ),
                              );
                            }
                          },
                        ),
                      if (current?.isMwa ?? false)
                        _ActionTile(
                          icon: Icons.logout,
                          label: l10n.accountSwitcherDisconnect,
                          destructive: true,
                          onTap: () {
                            Navigator.pop(context);
                            wallet.disconnect();
                          },
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  List<Widget> _groupRows(
    WalletService wallet,
    AccountSwitcherGroup group, {
    required bool selected,
    required UnifiedAccount? focused,
  }) {
    final selectedAccount = selected ? focused : null;
    return [
      if (!group.isStandalonePrivateKey)
        _WalletTile(
          id: group.id,
          name: group.walletName,
          chains: group.mainAccounts.map((account) => account.chain).toSet(),
          selected: selected && selectedAccount == null,
          onTap: _switching
              ? null
              : () => _select(
                  wallet,
                  group.mainAccounts.firstOrNull ?? group.accounts.first,
                ),
        ),
      for (final account in group.focusableAccounts.where(
        (account) => !wallet.accountsService.isHiddenInSidebar(account),
      ))
        Padding(
          padding: group.isStandalonePrivateKey
              ? EdgeInsets.zero
              : const EdgeInsetsDirectional.only(start: 12),
          child: _WalletTile(
            id: account.id,
            rowKey: ValueKey('account-switcher-account-${account.id}'),
            name: additionalAccountDisplayName(wallet, account),
            address: abbreviateAccountAddress(account.address),
            leading: OrangeNetworkMark(chain: account.chain),
            selected: selectedAccount?.id == account.id,
            closeWhenSelected: false,
            onTap: _switching
                ? null
                : () => _select(wallet, account, accountOnly: true),
          ),
        ),
    ];
  }

  Future<void> _showAddAccount(
    BuildContext context,
    WalletService wallet,
    UnifiedAccount? target,
  ) async {
    final l10n = context.l10n;
    final allGroups = buildLogicalWallets(
      wallet.accountsService.walletsById.values,
      attachedWalletParents: wallet.accountsService.attachedWalletParents,
      walletGroups: wallet.accountsService.walletGroups,
    );
    final groups = allGroups
        .where((group) => creationChains(group).isNotEmpty)
        .toList();
    final targetWalletId = target?.walletId;
    final selectedWallet = wallet.accountsService.walletsById[targetWalletId];
    final canDerive =
        targetWalletId != null &&
        selectedWallet != null &&
        supportsDerivedAccounts(selectedWallet) &&
        groups.any((group) => group.containsWallet(targetWalletId));
    final choice = await Navigator.of(context).push<_AddAccountChoice>(
      MaterialPageRoute(
        builder: (_) => _AddAccountChoiceScreen(canDerive: canDerive),
      ),
    );
    if (choice == null || !context.mounted) return;
    final setupScreen = switch (choice) {
      _AddAccountChoice.createAccount => null,
      _AddAccountChoice.importAccount => InAppImportPrivateKeyScreen(
        groups: groups.isEmpty ? const [] : allGroups,
        target: target,
      ),
      _AddAccountChoice.createWallet => const WalletCreateOptionsScreen(),
      _AddAccountChoice.importWallet => const InAppImportScreen(
        allowPrivateKey: false,
      ),
    };
    if (setupScreen != null) {
      final done = await Navigator.of(
        context,
      ).push<bool>(MaterialPageRoute(builder: (_) => setupScreen));
      if (done == true && context.mounted) {
        await wallet.refreshAccounts();
        if (context.mounted) Navigator.of(context).pop();
      }
      return;
    }

    if (!canDerive || target == null) {
      context.showSnackBar(SnackBar(content: Text(l10n.accountsEmptyTitle)));
      return;
    }

    final result = await Navigator.of(context).push<AddAccountResult>(
      MaterialPageRoute(
        builder: (_) =>
            CreateAccountScreen(wallet: wallet, target: target, groups: groups),
      ),
    );
    if (result == null) return;
    if (!context.mounted) return;
    List<SigningKey>? keys;
    final targetWallet = wallet.accountsService.walletsById[result.walletId];
    if (targetWallet == null || !supportsDerivedAccounts(targetWallet)) {
      showWalletError(context, l10n.accountSwitcherAddFailed);
      return;
    }
    if (targetWallet.protocol == 'mnemonic') {
      keys = await showSignSheet(
        context,
        wallet: targetWallet,
        normalBiometrics: wallet.libwallet.normalWalletBiometrics,
        readStoreKey: (_, _) async => null,
        title: l10n.accountAddCreateTitle,
        subtitlePurpose: l10n.accountAddCreateTitle,
        actionLabel: l10n.actionConfirm,
      );
      if (keys == null || !context.mounted) return;
    }
    final ok = await wallet.addAccount(
      walletId: result.walletId,
      name: result.name,
      type: accountTypeForChain(result.chain),
      preferredChain: result.chain,
      keys: keys,
    );
    if (!context.mounted) return;
    if (ok) {
      Navigator.of(context).pop();
    } else {
      showWalletError(
        context,
        wallet.libwallet.error ?? l10n.accountSwitcherAddFailed,
      );
    }
  }
}

class _AddAccountChoiceScreen extends StatelessWidget {
  const _AddAccountChoiceScreen({required this.canDerive});

  final bool canDerive;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      backgroundColor: context.tibaneColors.card,
      appBar: AppBar(
        backgroundColor: context.tibaneColors.card,
        automaticallyImplyLeading: false,
        title: TextButton.icon(
          style: TextButton.styleFrom(
            foregroundColor: context.tibaneColors.orange,
          ),
          icon: const Icon(Icons.arrow_back),
          label: Text(l10n.settingsWalletsAccountsTitle),
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(18, 24, 18, 32),
        children: [
          Text(
            l10n.accountSwitcherAddAccount,
            style: Theme.of(
              context,
            ).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 28),
          if (canDerive) ...[
            _ChoiceTile(
              title: l10n.accountAddCreateTitle,
              subtitle: l10n.accountAddCreateSubtitle,
              onTap: () =>
                  Navigator.pop(context, _AddAccountChoice.createAccount),
            ),
            const SizedBox(height: 10),
          ],
          _ChoiceTile(
            title: l10n.accountAddImportTitle,
            subtitle: l10n.accountAddImportSubtitle,
            onTap: () =>
                Navigator.pop(context, _AddAccountChoice.importAccount),
          ),
          const SizedBox(height: 10),
          _ChoiceTile(
            title: l10n.inappCreateButton,
            subtitle: l10n.accountAddCreateWalletSubtitle,
            onTap: () => Navigator.pop(context, _AddAccountChoice.createWallet),
          ),
          const SizedBox(height: 10),
          _ChoiceTile(
            title: l10n.inappImportTitle,
            subtitle: l10n.accountAddImportWalletSubtitle,
            onTap: () => Navigator.pop(context, _AddAccountChoice.importWallet),
          ),
        ],
      ),
    );
  }
}

class _ChoiceTile extends StatelessWidget {
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  const _ChoiceTile({
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: context.tibaneColors.inset,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(
          color: context.tibaneColors.textDim.withValues(alpha: 0.25),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                  color: context.tibaneColors.orange,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                subtitle,
                style: TextStyle(color: context.tibaneColors.textMuted),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _WalletTile extends StatelessWidget {
  const _WalletTile({
    required this.id,
    required this.name,
    required this.selected,
    required this.onTap,
    this.leading,
    this.address,
    this.chains = const {},
    this.rowKey,
    this.closeWhenSelected = true,
  });

  final String id;
  final String name;
  final bool selected;
  final VoidCallback? onTap;
  final Widget? leading;
  final String? address;
  final Set<String> chains;
  final Key? rowKey;
  final bool closeWhenSelected;

  @override
  Widget build(BuildContext context) {
    final colors = context.tibaneColors;
    final radius = BorderRadius.circular(8);
    final check = selected
        ? Icon(Icons.check_circle, size: 20, color: colors.orange)
        : null;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        key: rowKey ?? ValueKey('account-switcher-wallet-$id'),
        color: selected
            ? Color.alphaBlend(
                colors.orange.withValues(alpha: 0.10),
                colors.inset,
              )
            : colors.inset,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(color: selected ? colors.orange : colors.border),
        ),
        child: Semantics(
          selected: selected,
          child: ListTile(
            leading: leading,
            minLeadingWidth: 0,
            horizontalTitleGap: 8,
            contentPadding: const EdgeInsetsDirectional.fromSTEB(10, 0, 6, 0),
            shape: RoundedRectangleBorder(borderRadius: radius),
            title: Text(name, maxLines: 2, overflow: TextOverflow.ellipsis),
            subtitle: address != null
                ? Text(
                    address!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.tibaneMono(
                      fontSize: 12,
                      color: colors.textMuted,
                    ),
                  )
                : chains.isEmpty
                ? null
                : Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Semantics(
                      label: chains.map(chainLabel).join(', '),
                      excludeSemantics: true,
                      child: FittedBox(
                        alignment: AlignmentDirectional.centerStart,
                        fit: BoxFit.scaleDown,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          spacing: 5,
                          children: [
                            for (final chain in chains)
                              OrangeNetworkMark(chain: chain, size: 17),
                          ],
                        ),
                      ),
                    ),
                  ),
            trailing: check,
            onTap: onTap == null
                ? null
                : selected && closeWhenSelected
                ? () => Navigator.of(context).pop()
                : onTap,
          ),
        ),
      ),
    );
  }
}

/// The prominent orange call-to-action (the "Add account" button).
class _PrimaryActionTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _PrimaryActionTile({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Material(
        color: context.tibaneColors.orange,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Ink(
            decoration: BoxDecoration(
              gradient: TibaneColors.primaryButtonGradient,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, color: TibaneColors.black, size: 19),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      label,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: TibaneColors.black,
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A secondary action row (connect external / disconnect).
class _ActionTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool destructive;

  const _ActionTile({
    required this.icon,
    required this.label,
    required this.onTap,
    this.destructive = false,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.tibaneColors;
    final color = destructive ? colors.error : colors.text;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 12),
          child: Row(
            children: [
              Icon(icon, color: color, size: 20),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(color: color, fontSize: 15),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
