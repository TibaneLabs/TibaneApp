import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:libwallet/libwallet.dart' show NetworkType;
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../l10n/l10n.dart';
import '../../services/wallet/hardware_wallet.dart';
import '../../services/wallet/unified_account.dart';
import '../../services/wallet_service.dart';
import '../../theme/tibane_theme.dart';
import 'btc_addresses_screen.dart';
import 'widgets/hardware_status.dart';
import '../../utils/context_extensions.dart';
import '../../widgets/tibane_card.dart';
import '../../widgets/wallet_error_display.dart';
import 'widgets/account_switcher_view_model.dart';
import 'widgets/orange_network_mark.dart';

/// Main rows open their QR; added accounts open their own Wallet view.
/// Copying an address never switches the account.
class ReceiveAccountsScreen extends StatefulWidget {
  const ReceiveAccountsScreen({
    super.key,
    this.selectionTitle,
    this.allowedChains,
    this.onlyAccounts,
  });

  final String? selectionTitle;
  final Set<String>? allowedChains;
  final Set<String>? onlyAccounts;

  @override
  State<ReceiveAccountsScreen> createState() => _ReceiveAccountsScreenState();
}

class _ReceiveAccountsScreenState extends State<ReceiveAccountsScreen> {
  bool _openingAccount = false;

  Future<void> _openAccount(
    WalletService wallet,
    UnifiedAccount account,
  ) async {
    if (_openingAccount) return;
    final route = ModalRoute.of(context);
    setState(() => _openingAccount = true);
    try {
      final ok = await wallet.selectWalletView(account, accountOnly: true);
      if (!mounted || route?.isCurrent != true) return;
      if (ok) {
        Navigator.of(context).pop();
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
      if (mounted) setState(() => _openingAccount = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final wallet = context.watch<WalletService>();
    final l10n = context.l10n;
    final colors = context.tibaneColors;
    final groups = walletAccountGroups(wallet, l10n.walletsMgmtUnnamed);
    final group = activeWalletGroup(wallet, groups);
    final current = wallet.currentAccount;
    final selecting = widget.selectionTitle != null;
    final focusableIds =
        group?.focusableAccounts.map((a) => a.id).toSet() ?? {};
    final accounts = (group?.accounts ?? [?current])
        .where(
          (account) =>
              (widget.allowedChains?.contains(account.chain) ?? true) &&
              (widget.onlyAccounts?.contains(account.id) ?? true),
        )
        .toList();
    return Scaffold(
      backgroundColor: colors.background,
      appBar: AppBar(title: Text(widget.selectionTitle ?? l10n.receiveTitle)),
      body: SafeArea(
        child: accounts.isEmpty && !selecting
            ? Center(
                child: TextButton(
                  onPressed: () => wallet.refreshAccounts(),
                  child: Text(l10n.actionRetry),
                ),
              )
            : ListView.separated(
                padding: const EdgeInsets.all(16),
                itemCount: accounts.length,
                separatorBuilder: (_, _) => const SizedBox(height: 8),
                itemBuilder: (context, index) {
                  final account = accounts[index];
                  final address = account.address;
                  final available = address.isNotEmpty && address != 'N/A';
                  final btc = isBitcoinFamilyChain(account.chain);
                  final canOpen =
                      available && (!btc || account.networkId != null);
                  final isMain =
                      group?.mainAccounts.contains(account) ??
                      (account.isMainWalletContext || account.isExternal);
                  final title = isMain
                      ? chainLabel(account.chain)
                      : additionalAccountDisplayName(wallet, account);
                  return TibaneCard(
                    key: ValueKey('receive-account-${account.id}'),
                    padding: const EdgeInsets.fromLTRB(12, 7, 5, 7),
                    onTap: _openingAccount
                        ? null
                        : selecting
                        ? () => Navigator.of(context).pop(account)
                        : canOpen
                        ? () {
                            if (focusableIds.contains(account.id)) {
                              _openAccount(wallet, account);
                            } else {
                              Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) =>
                                      ReceiveScreen(account: account),
                                ),
                              );
                            }
                          }
                        : null,
                    child: Row(
                      children: [
                        OrangeNetworkMark(chain: account.chain),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: context.textTheme.titleMedium,
                              ),
                              Text(
                                available
                                    ? abbreviateAccountAddress(address)
                                    : '--',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: context.tibaneMono(
                                  fontSize: 13,
                                  color: colors.textMuted,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (selecting)
                          Padding(
                            padding: const EdgeInsets.all(12),
                            child: Icon(
                              Icons.chevron_right,
                              color: colors.textDim,
                            ),
                          )
                        else
                          IconButton(
                            key: ValueKey('receive-copy-${account.id}'),
                            tooltip: l10n.accountSwitcherCopyAddress,
                            icon: Icon(
                              Icons.copy,
                              size: 19,
                              color: colors.textMuted,
                            ),
                            onPressed: !available
                                ? null
                                : () => _copyReceiveAddress(context, address),
                          ),
                      ],
                    ),
                  );
                },
              ),
      ),
    );
  }
}

Future<void> _copyReceiveAddress(BuildContext context, String address) async {
  await Clipboard.setData(ClipboardData(text: address));
  if (!context.mounted) return;
  context.showSnackBar(
    SnackBar(
      content: Text(context.l10n.addressCopied),
      duration: const Duration(seconds: 1),
    ),
  );
}

class ReceiveScreen extends StatefulWidget {
  const ReceiveScreen({super.key, this.account});

  final UnifiedAccount? account;

  @override
  State<ReceiveScreen> createState() => _ReceiveScreenState();
}

class _ReceiveScreenState extends State<ReceiveScreen> {
  NetworkType? _networkType;
  String? _accountId;
  String? _networkId;
  String? _networkName;
  bool _loadingType = true;

  @override
  void initState() {
    super.initState();
    if (widget.account == null) _resolveAccountType();
  }

  /// Look up the active network family so we can pick the right receive flow.
  /// Bitcoin is a network context, not a separate app account, so it gets the
  /// dedicated HD address screen when the current network is Bitcoin.
  Future<void> _resolveAccountType() async {
    final wallet = context.read<WalletService>();
    final current = wallet.currentAccount;
    final net =
        await wallet.libwallet.refreshCurrentNetwork() ??
        wallet.libwallet.currentNetwork;
    if (current != null) {
      if (!mounted) return;
      setState(() {
        _networkType = current.isMwa
            ? NetworkType.solana
            : net?.type ?? networkTypeForChain(current.chain);
        _accountId = current.accountId;
        _networkId = current.networkId ?? net?.id;
        _networkName =
            current.networkName ?? current.networkSymbol ?? net?.name;
        _loadingType = false;
      });
      return;
    }
    final acctId = wallet.libwallet.accountId;
    if (acctId == null) {
      if (!mounted) return;
      setState(() => _loadingType = false);
      return;
    }
    try {
      final client = await wallet.libwallet.ensureClient();
      final acct = await client.accounts.get(acctId);
      if (!mounted) return;
      setState(() {
        _networkType = net?.type ?? networkTypeForChain(acct.type);
        _accountId = acct.id;
        _networkId = net?.id;
        _networkName = net?.name ?? chainLabel(acct.type);
        _loadingType = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingType = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final target = widget.account;
    if (target != null &&
        isBitcoinFamilyChain(target.chain) &&
        target.accountId != null &&
        target.networkId != null) {
      return BtcAddressesScreen(
        accountId: target.accountId!,
        networkId: target.networkId,
        networkName: chainLabel(target.chain),
        baseAddress: target.address,
      );
    }
    if (target == null && _loadingType) {
      return Scaffold(
        backgroundColor: context.tibaneColors.background,
        appBar: AppBar(title: Text(l10n.receiveTitle)),
        body: Center(
          child: CircularProgressIndicator(color: context.tibaneColors.orange),
        ),
      );
    }
    if (_networkType == NetworkType.bitcoin && _accountId != null) {
      return BtcAddressesScreen(
        accountId: _accountId!,
        networkId: _networkId,
        networkName: _networkName ?? chainLabel('bitcoin'),
      );
    }

    final wallet = context.watch<WalletService>();
    final currentNetwork = wallet.libwallet.currentNetwork;
    final activeNetworkType = target != null
        ? networkTypeForChain(target.chain)
        : wallet.currentAccount?.isMwa == true
        ? NetworkType.solana
        : currentNetwork?.type ?? _networkType;
    final activeAccountId = wallet.currentAccount?.accountId ?? _accountId;
    final activeNetworkId =
        wallet.currentAccount?.networkId ?? currentNetwork?.id ?? _networkId;
    final activeNetworkName = target != null
        ? chainLabel(target.chain)
        : wallet.currentAccount?.isMwa == true
        ? chainLabel('solana')
        : wallet.currentAccount?.networkName ??
              currentNetwork?.name ??
              _networkName ??
              chainLabel(wallet.currentAccount?.chain ?? 'solana');
    final isCurrentEthereumMainnet =
        currentNetwork?.type == NetworkType.evm &&
        currentNetwork?.chainId == '1' &&
        currentNetwork?.testNet == false;
    // The multichain picker uses an unpinned Ethereum account for mainnet,
    // regardless of which network is currently selected for signing.
    final isEthereumMainnet = target == null
        ? activeNetworkType == NetworkType.evm && isCurrentEthereumMainnet
        : target.chain == 'ethereum' &&
              (target.networkId == null ||
                  (target.networkId == currentNetwork?.id &&
                      isCurrentEthereumMainnet));
    if (target == null &&
        activeNetworkType == NetworkType.bitcoin &&
        activeAccountId != null) {
      return BtcAddressesScreen(
        accountId: activeAccountId,
        networkId: activeNetworkId,
        networkName: activeNetworkName,
      );
    }
    final addr =
        target?.address ??
        wallet.publicKey ??
        wallet.currentAccount?.address ??
        '';
    final label = switch (activeNetworkType) {
      NetworkType.evm => l10n.receiveAddressLabelEvm,
      NetworkType.solana => l10n.receiveAddressLabelSolana,
      _ => l10n.receiveAddressLabel,
    };
    return Scaffold(
      backgroundColor: context.tibaneColors.background,
      appBar: AppBar(title: Text(l10n.receiveTitle)),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  isEthereumMainnet ? 'Ethereum Mainnet' : activeNetworkName,
                  key: const ValueKey('receive-network-title'),
                  style: TextStyle(
                    color: context.tibaneColors.orange,
                    fontSize: 20,
                    fontWeight: FontWeight.w600,
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: QrImageView(
                    data: addr,
                    version: QrVersions.auto,
                    size: 220,
                    backgroundColor: Colors.white,
                  ),
                ),
                const SizedBox(height: 24),
                Text(
                  label,
                  style: TextStyle(color: context.tibaneColors.textMuted),
                ),
                const SizedBox(height: 12),
                InkWell(
                  onTap: () => _copyReceiveAddress(context, addr),
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: context.tibaneColors.inset,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            addr,
                            style: context
                                .tibaneMono(
                                  fontSize: 13.8,
                                  color: context.tibaneColors.text,
                                )
                                .copyWith(fontWeight: FontWeight.w600),
                            textAlign: TextAlign.center,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Icon(
                          Icons.copy,
                          size: 16,
                          color: context.tibaneColors.textDim,
                        ),
                      ],
                    ),
                  ),
                ),
                if (isEthereumMainnet) ...[
                  const SizedBox(height: 12),
                  Text(
                    l10n.receiveEthereumMainnetNotice,
                    key: const ValueKey('receive-ethereum-mainnet-notice'),
                    textAlign: TextAlign.center,
                    style: context.textTheme.bodySmall?.copyWith(
                      color: context.tibaneColors.textMuted,
                      height: 1.35,
                    ),
                  ),
                ],
                if (_verifiable(wallet.currentAccount)) ...[
                  const SizedBox(height: 16),
                  _VerifyOnDeviceButton(
                    account: wallet.currentAccount!,
                    address: addr,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A CatCard or Ledger can show the account's address on its own screen.
bool _verifiable(UnifiedAccount? account) {
  final kind = account?.hardware;
  return kind != null &&
      hardwareCanShowAddress(kind) &&
      account!.accountId != null;
}

/// "Verify on device": the device displays the address it derives so the
/// person can check this screen shows the device's own address.
class _VerifyOnDeviceButton extends StatefulWidget {
  const _VerifyOnDeviceButton({required this.account, required this.address});

  final UnifiedAccount account;
  final String address;

  @override
  State<_VerifyOnDeviceButton> createState() => _VerifyOnDeviceButtonState();
}

class _VerifyOnDeviceButtonState extends State<_VerifyOnDeviceButton> {
  bool _busy = false;
  String? _result;
  bool _ok = false;

  Future<void> _verify() async {
    final l10n = context.l10n;
    final hw = context.read<WalletService>().hardware;
    setState(() {
      _busy = true;
      _result = l10n.hwVerifyCompare;
      _ok = false;
    });
    try {
      final shown = await hw.showAddressOnDevice(
        widget.account.hardware!,
        widget.account.accountId!,
        widget.account.chain,
      );
      if (!mounted) return;
      final same = shown.toLowerCase() == widget.address.toLowerCase();
      setState(() {
        _ok = same;
        _result = same ? l10n.hwVerifyOk : l10n.hwVerifyMismatch;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _ok = false;
        _result = hardwareErrorText(context, e);
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        OutlinedButton.icon(
          onPressed: _busy ? null : _verify,
          icon: _busy
              ? const SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.verified_user_outlined, size: 18),
          label: Text(context.l10n.hwVerifyOnDevice),
          style: OutlinedButton.styleFrom(
            foregroundColor: TibaneColors.orange,
            side: const BorderSide(color: TibaneColors.orange),
          ),
        ),
        if (_result != null) ...[
          const SizedBox(height: 8),
          Text(
            _result!,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: _busy || _ok
                  ? TibaneColors.textMuted
                  : TibaneColors.orange,
            ),
          ),
        ],
      ],
    );
  }
}
