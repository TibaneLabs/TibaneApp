import 'dart:async';

import 'package:flutter/material.dart';
import 'package:libwallet/libwallet.dart'
    show Network, NetworkType, Transaction;
import 'package:provider/provider.dart';

import '../../constants/solana_constants.dart';
import '../../l10n/l10n.dart';
import '../../models/transaction_activity.dart';
import '../../services/activity_history_cache.dart';
import '../../services/balances_store.dart';
import '../../services/jupiter_service.dart';
import '../../services/rpc_service.dart';
import '../../services/swap_receipt_journal.dart';
import '../../services/wallet_service.dart';
import '../../services/wallet/unified_account.dart';
import '../../services/wallet/wallet_activity_reader.dart';
import '../../theme/tibane_theme.dart';
import '../../utils/context_extensions.dart';
import '../../utils/asset_display.dart';
import '../../widgets/tibane_card.dart';
import '../../widgets/network_logos.dart';
import '../../widgets/token_icon.dart';
import '../../widgets/tx_success.dart';
import 'transaction_details_screen.dart';
import 'widgets/activity_token_amount.dart';
import 'widgets/swap_receipt_card.dart';
import 'widgets/account_switcher_view_model.dart';

String? activityExplorerUrl(
  String? address,
  Network? network, {
  bool externalSolana = false,
}) {
  if (address == null || address.isEmpty) return null;
  if (externalSolana) return solscanAccountUrl(address);
  if (network?.type == NetworkType.solana) {
    final base = Uri.parse(solscanAccountUrl(address));
    return network?.testNet == true
        ? base
              .replace(queryParameters: {'cluster': network!.chainId})
              .toString()
        : base.toString();
  }
  final url = network?.addressUrl(address);
  return url == null || url.isEmpty ? null : url;
}

class ActivityScreen extends StatefulWidget {
  const ActivityScreen({super.key, this.active = true, this.nativeChain});
  final bool active;
  final String? nativeChain;

  @override
  State<ActivityScreen> createState() => _ActivityScreenState();
}

class _ActivityScreenState extends State<ActivityScreen> {
  WalletActivityReader? _reader;
  String? _scope;
  List<(UnifiedAccount, Network)> _contexts = const [];
  final _entries = <String, WalletActivityEntry>{};
  bool _loading = false;
  bool _failed = false;
  int _generation = 0;
  String? _receiptsKey;
  Future<List<(String, Network, SwapReceipt)>>? _receiptsFuture;
  @override
  void initState() {
    super.initState();
    if (widget.active) _refreshAfterFrame();
  }

  @override
  void didUpdateWidget(ActivityScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) _refreshAfterFrame();
  }

  void _refreshAfterFrame() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.active && _scope == null) {
        final store = context.read<BalancesStore?>();
        if (store != null) unawaited(store.refreshHistory());
      }
    });
  }

  void _bind(
    WalletService wallet,
    AccountSwitcherGroup? group,
    List<UnifiedAccount> accounts,
  ) {
    final scope = group == null
        ? null
        : '${group.id}:${widget.nativeChain}:${accounts.map((a) => '${a.id}:${a.address}').join('|')}';
    if (scope == _scope) return;
    _scope = scope;
    _generation++;
    _reader?.dispose();
    _reader = null;
    _entries.clear();
    _contexts = const [];
    _failed = false;
    _loading = group != null;
    if (group == null) return;
    _reader = WalletActivityReader(wallet.libwallet);
    final generation = _generation;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && generation == _generation) {
        unawaited(_refreshPortfolio(accounts));
      }
    });
  }

  Future<void> _refreshPortfolio(List<UnifiedAccount> accounts) async {
    final reader = _reader;
    if (reader == null || accounts.isEmpty) {
      if (_loading) setState(() => _loading = false);
      return;
    }
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final contexts = await reader.contexts(accounts);
      if (!mounted || generation != _generation) return;
      setState(() => _contexts = contexts);
      final complete = await reader.load(contexts, (entry) {
        if (!mounted || generation != _generation) return;
        setState(() {
          final old = _entries[entry.key];
          if (old == null ||
              entry.activity != null ||
              (old.activity == null && old.transaction.amount == null) ||
              (old.transaction.amount?.value == BigInt.zero &&
                  entry.transaction.type == 'erc20_transfer')) {
            _entries[entry.key] = entry;
          }
        });
      });
      if (mounted && generation == _generation) {
        setState(() => _failed = !complete);
      }
    } catch (_) {
      if (mounted && generation == _generation) setState(() => _failed = true);
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
      }
    }
  }

  @override
  void dispose() {
    _reader?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final wallet = context.watch<WalletService?>();
    final store = context.watch<BalancesStore?>();
    if (wallet == null || store == null) return const SizedBox.shrink();
    final chain = widget.nativeChain;
    final groups = walletAccountGroups(wallet, l10n.walletsMgmtUnnamed);
    final group = wallet.libwallet.currentNetwork?.testNet == true
        ? null
        : activeWalletGroup(wallet, groups);
    final accounts = [
      for (final account in group?.accounts ?? const <UnifiedAccount>[])
        if (chain == null || account.chain == chain) account,
    ];
    _bind(wallet, group, accounts);
    if (group != null) return _buildPortfolio(context, accounts, wallet, store);
    final net = wallet.libwallet.currentNetwork;
    if (chain != null &&
        (chain != 'solana' ||
            (wallet.kind == WalletKind.inapp &&
                (net?.type != NetworkType.solana || net?.testNet == true)))) {
      return const SizedBox.shrink();
    }
    final transactions = [
      for (final tx in store.transactions)
        if (chain == null ||
            usesNativeActivityAsset(chain, tx, store.activityFor(tx)))
          tx,
    ];
    final address = wallet.publicKey;
    final receiptScope = wallet.swapReceiptScope;
    final url = activityExplorerUrl(
      address,
      wallet.libwallet.currentNetwork,
      externalSolana: wallet.kind != WalletKind.inapp,
    );
    return _historyLayout(
      context,
      refresh: store.refreshHistory,
      failed: store.historyFailed,
      children: [
        if (receiptScope != null)
          ValueListenableBuilder<int>(
            valueListenable: SwapReceiptJournal.instance.changes,
            builder: (context, _, child) => FutureBuilder<List<SwapReceipt>>(
              key: ValueKey(receiptScope),
              future: SwapReceiptJournal.instance.read(receiptScope),
              builder: (context, snapshot) {
                final indexedHashes = transactions
                    .map((tx) => tx.hash)
                    .whereType<String>()
                    .toSet();
                return Column(
                  children: [
                    for (final receipt
                        in snapshot.data ?? const <SwapReceipt>[])
                      if ((chain == null ||
                              receipt.usesNativeAsset == true ||
                              indexedHashes.contains(receipt.hash)) &&
                          (receipt.status != SolanaSignatureStatus.confirmed ||
                              !indexedHashes.contains(receipt.hash)))
                        Padding(
                          key: ValueKey(receipt.id),
                          padding: const EdgeInsets.only(bottom: 10),
                          child: SwapReceiptCard(
                            scope: receiptScope,
                            network: wallet.swapReceiptNetwork,
                            receipt: receipt,
                            active: widget.active,
                          ),
                        ),
                  ],
                );
              },
            ),
          ),
        if (store.loadingTxs && transactions.isEmpty)
          Padding(
            padding: EdgeInsets.all(32),
            child: Center(
              child: CircularProgressIndicator(
                color: context.tibaneColors.orange,
              ),
            ),
          )
        else if (transactions.isEmpty && !store.historyFailed)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 32),
            child: Center(child: Text(l10n.dashboardNoTransactions)),
          )
        else
          for (final tx in transactions.take(activityHistoryLimit))
            _TransactionRow(
              tx: tx,
              myAddr: address ?? '',
              tokenInfo: _resolveTokenInfo(tx, wallet, store.holdings),
            ),
        if (url != null && chain == null) ...[
          const SizedBox(height: 12),
          Center(
            child: TextButton.icon(
              key: const Key('activity-view-all'),
              onPressed: () => openExplorerUrl(context, url),
              icon: const Icon(Icons.open_in_new, size: 18),
              label: Text(l10n.activityViewAll),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildPortfolio(
    BuildContext context,
    List<UnifiedAccount> accounts,
    WalletService wallet,
    BalancesStore store,
  ) {
    final l10n = context.l10n;
    final receiptScopes = {
      for (final (account, net) in _contexts)
        if (account.address.isNotEmpty &&
            (net.type == NetworkType.evm || net.type == NetworkType.solana))
          'inapp:${net.id}:${account.address}': net,
    };
    final chain = widget.nativeChain;
    return ValueListenableBuilder<int>(
      valueListenable: SwapReceiptJournal.instance.changes,
      builder: (context, version, _) =>
          FutureBuilder<List<(String, Network, SwapReceipt)>>(
            key: ValueKey('$_scope:$version:${receiptScopes.keys.join('|')}'),
            future: _receiptsFor(version, receiptScopes),
            builder: (context, snapshot) {
              final receipts = snapshot.data ?? [];
              final swaps = {
                for (final (_, net, receipt) in receipts)
                  if (receipt.hash.isNotEmpty)
                    '${net.id}:${receipt.hash}': receipt,
              };
              final visible = {
                for (final entry in _entries.values)
                  if (chain == null ||
                      usesNativeActivityAsset(
                        chain,
                        entry.transaction,
                        entry.activity,
                      ))
                    entry.key: entry,
              };
              final rows =
                  <({DateTime? date, Widget widget})>[
                    for (final entry in visible.values)
                      if (swaps[entry.key] == null ||
                          swaps[entry.key]?.status ==
                              SolanaSignatureStatus.confirmed)
                        (
                          date: entry.transaction.created,
                          widget: _TransactionRow(
                            key: ValueKey(entry.key),
                            tx: entry.transaction,
                            myAddr: entry.owner,
                            network: entry.network,
                            activity: entry.activity,
                            isSwap: swaps.containsKey(entry.key),
                            tokenInfo: _resolveTokenInfo(
                              entry.transaction,
                              wallet,
                              store.holdings,
                              network: entry.network,
                            ),
                          ),
                        ),
                    for (final (scope, net, receipt) in receipts)
                      if ((chain == null ||
                              receipt.usesNativeAsset == true ||
                              visible.containsKey(
                                '${net.id}:${receipt.hash}',
                              )) &&
                          (receipt.status != SolanaSignatureStatus.confirmed ||
                              !visible.containsKey(
                                '${net.id}:${receipt.hash}',
                              )))
                        (
                          date: receipt.created,
                          widget: Padding(
                            key: ValueKey('$scope:${receipt.id}'),
                            padding: const EdgeInsets.only(bottom: 10),
                            child: SwapReceiptCard(
                              scope: scope,
                              network: net,
                              receipt: receipt,
                              active: widget.active,
                            ),
                          ),
                        ),
                  ]..sort(
                    (a, b) => (b.date?.millisecondsSinceEpoch ?? 0).compareTo(
                      a.date?.millisecondsSinceEpoch ?? 0,
                    ),
                  );
              return _historyLayout(
                context,
                refresh: () => _refreshPortfolio(accounts),
                failed: _failed,
                children: [
                  if (_loading && rows.isEmpty)
                    const Center(child: CircularProgressIndicator())
                  else if (rows.isEmpty && !_failed)
                    Center(child: Text(l10n.dashboardNoTransactions)),
                  for (final row
                      in chain == null ? rows : rows.take(activityHistoryLimit))
                    row.widget,
                ],
              );
            },
          ),
    );
  }

  Widget _historyLayout(
    BuildContext context, {
    required Future<void> Function() refresh,
    required bool failed,
    required List<Widget> children,
  }) {
    final embedded = widget.nativeChain != null;
    final content = [
      Row(
        children: [
          Expanded(
            child: Text(
              context.l10n.dashboardTabActivity,
              style: context.textTheme.headlineSmall,
            ),
          ),
          if (embedded || failed)
            IconButton(
              onPressed: refresh,
              tooltip: context.l10n.actionRefresh,
              icon: const Icon(Icons.refresh),
            ),
        ],
      ),
      const SizedBox(height: 12),
      ...children,
    ];
    if (embedded) {
      return Column(
        key: const Key('native-token-activity'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: content,
      );
    }
    return RefreshIndicator(
      onRefresh: refresh,
      color: context.tibaneColors.orange,
      child: ListView(
        key: const Key('activity-history-list'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: content,
      ),
    );
  }

  Future<List<(String, Network, SwapReceipt)>> _readReceipts(
    Map<String, Network> scopes,
  ) async => [
    for (final rows in await Future.wait(
      scopes.entries.map(
        (entry) async => [
          for (final receipt in await SwapReceiptJournal.instance.read(
            entry.key,
          ))
            (entry.key, entry.value, receipt),
        ],
      ),
    ))
      ...rows,
  ];

  Future<List<(String, Network, SwapReceipt)>> _receiptsFor(
    int version,
    Map<String, Network> scopes,
  ) {
    final key = '$_scope:$version:${scopes.keys.join('|')}';
    if (_receiptsKey != key) {
      _receiptsKey = key;
      _receiptsFuture = _readReceipts(scopes);
    }
    return _receiptsFuture!;
  }

  /// Resolve display info (symbol + icon) for a transaction's asset by
  /// joining `tx.asset` against the data we've already loaded: the
  /// libwallet `Asset` list for native + tracked tokens, and Jupiter
  /// `_holdings` for everything else. Falls back to the active
  /// network's native ticker when nothing matches (libwallet's tx
  /// table is shared across networks and the asset key may reference
  /// a chain we haven't fetched assets for yet).
  _TxTokenInfo _resolveTokenInfo(
    Transaction tx,
    WalletService wallet,
    List<TokenHolding> holdings, {
    Network? network,
  }) {
    final assetKey = tx.asset;
    final lastDot = assetKey.lastIndexOf('.');
    final tail = lastDot >= 0 ? assetKey.substring(lastDot + 1) : assetKey;
    final isNative = tail == 'NATIVE';
    // Native Solana → swap in wSOL's mint so TokenIcon's
    // `mint == wsolMint` branch picks up the bundled sol.png.
    // Without this the row would land on the letter-S placeholder
    // since libwallet doesn't carry a logo URL for native assets.
    final isNativeSol = isNative && assetKey.startsWith('solana.');

    for (final a in wallet.assets) {
      if (a.key == assetKey) {
        return _TxTokenInfo(
          symbol: a.symbol,
          mint: isNativeSol ? wsolMint : (isNative ? null : a.tokenAddress),
          imageUrl: null,
          isNative: isNative,
        );
      }
    }
    if (!isNative) {
      for (final h in holdings) {
        if (h.mint == tail) {
          return _TxTokenInfo(
            symbol: h.symbol.isNotEmpty ? h.symbol : h.name,
            mint: h.mint,
            imageUrl: h.imageUrl,
            isNative: false,
          );
        }
      }
    }
    final net = network ?? wallet.libwallet.currentNetwork;
    return _TxTokenInfo(
      symbol: isNative
          ? (net?.currencySymbol.isNotEmpty == true ? net!.currencySymbol : '')
          : '',
      mint: isNativeSol ? wsolMint : (isNative ? null : tail),
      imageUrl: null,
      isNative: isNative,
    );
  }
}

class _TxTokenInfo {
  final String symbol;
  final String? mint;
  final String? imageUrl;
  final bool isNative;

  const _TxTokenInfo({
    required this.symbol,
    required this.mint,
    required this.imageUrl,
    required this.isNative,
  });
}

class _TransactionRow extends StatelessWidget {
  final Transaction tx;
  final String myAddr;
  final _TxTokenInfo tokenInfo;
  final Network? network;
  final TransactionActivity? activity;
  final bool isSwap;

  const _TransactionRow({
    super.key,
    required this.tx,
    required this.myAddr,
    required this.tokenInfo,
    this.network,
    this.activity,
    this.isSwap = false,
  });

  bool get _isSend => tx.asset.startsWith('evm.')
      ? tx.from.toLowerCase() == myAddr.toLowerCase()
      : tx.from == myAddr;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final activity =
        this.activity ??
        (network == null
            ? context.watch<BalancesStore>().activityFor(tx)
            : null);
    final isSolana = tx.asset.startsWith('solana.');
    final kind =
        (isSwap ? ActivityKind.swap : activity?.kind) ??
        (isSolana
            ? ActivityKind.transaction
            : _isSend
            ? ActivityKind.sent
            : ActivityKind.received);
    final label = activity?.failed == true
        ? l10n.activityFailed
        : switch (kind) {
            ActivityKind.swap => l10n.swapButton,
            ActivityKind.burn => l10n.incineratorBurnButton,
            ActivityKind.reclaimSol => l10n.reclaimSolTitle,
            ActivityKind.sent => l10n.dashboardTxSent,
            ActivityKind.received => l10n.dashboardTxReceived,
            ActivityKind.transaction => l10n.labelTransaction,
          };
    final counterparty =
        kind != ActivityKind.sent && kind != ActivityKind.received
        ? tx.hash ?? tx.id
        : kind == ActivityKind.sent
        ? activity?.recipient ?? tx.to
        : activity?.sender ?? tx.from;
    final amt = tx.amount;
    final amountStr = amt != null && !amt.isMax
        ? formatSpecialAssetAmount(amt.value.abs(), amt.exp, tx.asset) ??
              formatActivityAmount(amt.value.abs(), amt.exp, maxDecimals: 4)
        : '';
    final fiatStr = !isSolana && tx.fiatAmount != null
        ? '\$${tx.fiatAmount!.toDouble().toStringAsFixed(2)}'
        : null;
    final created = (activity?.created ?? tx.created)?.toLocal();
    final timeStr = created != null
        ? '${created.month}/${created.day} ${created.hour}:${created.minute.toString().padLeft(2, '0')}'
        : '';
    final amountColor = kind == ActivityKind.sent
        ? context.tibaneColors.error
        : context.tibaneColors.cyan;
    final amountLine = StringBuffer(kind == ActivityKind.sent ? '-' : '+')
      ..write(amountStr);
    if (tokenInfo.symbol.isNotEmpty) {
      amountLine
        ..write(' ')
        ..write(tokenInfo.symbol);
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: TibaneCard(
        key: Key('activity-transaction-${tx.id}'),
        padding: const EdgeInsets.all(12),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => TransactionDetailsScreen(
              transaction: tx,
              owner: myAddr,
              network:
                  network ??
                  context.read<WalletService>().libwallet.currentNetwork,
            ),
          ),
        ),
        child: Row(
          children: [
            Container(
              key: Key('activity-${kind.name}-icon-${tx.id}'),
              width: 40,
              height: 40,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: context.tibaneColors.orange.withValues(alpha: 0.1),
              ),
              child: switch (kind) {
                ActivityKind.swap => Icon(
                  Icons.swap_horiz,
                  size: 32,
                  color: context.tibaneColors.orange,
                ),
                ActivityKind.burn => Icon(
                  Icons.local_fire_department,
                  size: 32,
                  color: context.tibaneColors.orange,
                ),
                ActivityKind.reclaimSol => Icon(
                  Icons.attach_money,
                  size: 32,
                  color: context.tibaneColors.orange,
                ),
                ActivityKind.transaction => Icon(
                  Icons.receipt_long_outlined,
                  size: 32,
                  color: context.tibaneColors.orange,
                ),
                ActivityKind.sent || ActivityKind.received => Stack(
                  clipBehavior: Clip.none,
                  children: [
                    TokenIcon(
                      assetPath: tokenInfo.isNative && network != null
                          ? networkLogoAsset(network!)
                          : null,
                      imageUrl: tokenInfo.imageUrl,
                      mint: tokenInfo.mint ?? '',
                      symbol: tokenInfo.symbol,
                      size: 32,
                    ),
                    Positioned(
                      right: -2,
                      bottom: -2,
                      child: Container(
                        padding: const EdgeInsets.all(2),
                        decoration: BoxDecoration(
                          color: context.tibaneColors.card,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          kind == ActivityKind.sent
                              ? Icons.arrow_upward
                              : Icons.arrow_downward,
                          size: 12,
                          color: amountColor,
                        ),
                      ),
                    ),
                  ],
                ),
              },
            ),
            const SizedBox(width: 12),
            Expanded(
              flex: 2,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 13 * 1.15 * 1.15,
                    ),
                  ),
                  Text(
                    shortenAddress(counterparty),
                    style: context.tibaneMono(
                      fontSize: 12.1,
                      color: context.tibaneColors.textMuted,
                    ),
                  ),
                  if (network != null)
                    Text(network!.name, style: context.textTheme.bodySmall),
                ],
              ),
            ),
            Expanded(
              flex: 3,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  if (activity != null)
                    for (final change in [
                      ...activity.changes.where((c) => c.amount.isNegative),
                      ...activity.changes.where((c) => !c.amount.isNegative),
                    ])
                      ActivityTokenAmount(change: change, compact: true)
                  else if (!isSolana)
                    Text(
                      amountLine.toString(),
                      style: TextStyle(
                        color: amountColor,
                        fontWeight: FontWeight.w600,
                        fontSize: 13,
                      ),
                    ),
                  if (fiatStr != null)
                    Text(
                      fiatStr,
                      style: context.tibaneMono(
                        fontSize: 11,
                        color: context.tibaneColors.textMuted,
                      ),
                    ),
                  if (timeStr.isNotEmpty)
                    Text(
                      timeStr,
                      style: context.tibaneMono(
                        fontSize: 10,
                        color: context.tibaneColors.textDim,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
