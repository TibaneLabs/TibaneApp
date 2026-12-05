import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:libwallet/libwallet.dart' show Asset, Network, NetworkType;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../constants/solana_constants.dart';
import '../../l10n/l10n.dart';
import '../../services/balances_store.dart';
import '../../services/jupiter_service.dart';
import '../../services/portfolio_performance.dart';
import '../../services/wallet/asset_network.dart';
import '../../services/wallet/bitcoin_native_balance.dart';
import '../../services/wallet/libwallet_backend.dart';
import '../../services/wallet/swap_asset.dart';
import '../../services/wallet/unified_account.dart';
import '../../services/wallet/wallet_portfolio.dart';
import '../../services/uk_compliance_service.dart';
import '../../services/wallet_service.dart';
import '../../theme/tibane_theme.dart';
import '../../widgets/network_logos.dart';
import '../../widgets/tibane_card.dart';
import '../../widgets/token_icon.dart';
import '../../widgets/token_picker_tile.dart';
import '../../widgets/wallet_error_display.dart';
import '../swap_screen.dart';
import '../token_detail_screen.dart';
import '../token_search_screen.dart';
import 'receive_screen.dart';
import 'send_screen.dart';
import 'widgets/account_switcher_view_model.dart';
import 'widgets/wallet_action_button.dart';
import '../../utils/context_extensions.dart';
import '../../utils/asset_display.dart';

class WalletDashboard extends StatefulWidget {
  const WalletDashboard({super.key, this.portfolioReader});

  @visibleForTesting
  final WalletPortfolioReader? portfolioReader;

  @override
  State<WalletDashboard> createState() => _WalletDashboardState();
}

class _WalletDashboardState extends State<WalletDashboard>
    with WidgetsBindingObserver {
  static const _balancePrivacyKey = 'wallet.dashboard.balance_hidden';
  static const _balanceMask = '******';
  static const _coinLineHeight = 1.36;
  static const _portfolioInterval = Duration(seconds: 15);
  static const _retrySeconds = [3, 6, 12, 15];
  static final _promotionalName = RegExp(
    r'https?://|www\.|\b(?:claim|visit|redeem)\b.*\b(?:reward|airdrop|bonus|now)\b',
    caseSensitive: false,
  );

  LibwalletBackend? _catalogBackend;
  String? _catalogScope;
  Future<Map<String, Set<String>>>? _verifiedTokens;
  SharedPreferences? _prefs;
  bool _balancesHidden = true;
  bool _preferencesReady = false;
  String? _visibilityScope;
  String? _editingScope;
  final _visibilityOverrides = <String, Set<String>>{};
  final _portfolioPositions = <String, List<PortfolioPosition>>{};
  final _portfolioSnapshots = <String, Map<String, List<PortfolioPosition>>>{};
  final _portfolioFailures = <String>{};
  final _portfolioScanned = <String>{};
  WalletPortfolioReader? _portfolioReader;
  WalletService? _portfolioWallet;
  List<UnifiedAccount> _portfolioAccounts = const [];
  Future<void>? _portfolioLoad;
  String? _portfolioScope;
  int _portfolioGeneration = 0;
  bool _changingActionAccount = false;
  Timer? _portfolioTimer;
  int _portfolioRetries = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_loadPreferences());
  }

  void _bindPortfolio(
    WalletService wallet,
    AccountSwitcherGroup? group,
    UnifiedAccount? focused,
  ) {
    final accounts = focused != null
        ? [focused]
        : group?.mainAccounts
                  .where((a) => portfolioChains.contains(a.chain))
                  .toList() ??
              [];
    final scope = group == null
        ? null
        : [
            group.id,
            if (focused != null) 'account:${focused.id}',
            for (final a in accounts) '${a.id}:${a.networkId}:${a.address}',
          ].join('|');
    if (identical(wallet, _portfolioWallet) && scope == _portfolioScope) return;
    if (!identical(wallet, _portfolioWallet)) {
      _portfolioWallet?.swapCommittedTick.removeListener(_onPortfolioCommit);
      _portfolioReader?.dispose();
      _portfolioReader = null;
      _portfolioWallet = wallet;
      wallet.swapCommittedTick.addListener(_onPortfolioCommit);
      _portfolioSnapshots.clear();
    } else if (_portfolioScope case final previousScope?) {
      if (_portfolioPositions.isNotEmpty) {
        _portfolioSnapshots.remove(previousScope);
        _portfolioSnapshots[previousScope] = Map.of(_portfolioPositions);
        if (_portfolioSnapshots.length > 8) {
          _portfolioSnapshots.remove(_portfolioSnapshots.keys.first);
        }
      }
    }
    _portfolioScope = scope;
    _portfolioAccounts = accounts;
    _portfolioGeneration++;
    _portfolioLoad = null;
    _portfolioPositions
      ..clear()
      ..addAll(_portfolioSnapshots.remove(scope) ?? const {});
    _portfolioFailures.clear();
    _portfolioScanned.clear();
    _portfolioTimer?.cancel();
    _portfolioRetries = 0;
    if (accounts.isEmpty) return;
    _portfolioReader ??=
        widget.portfolioReader ?? WalletPortfolioReader(wallet.libwallet);
    final generation = _portfolioGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && generation == _portfolioGeneration) {
        unawaited(_refreshPortfolio());
      }
    });
  }

  void _onPortfolioCommit() => unawaited(_refreshPortfolio());

  bool get _foreground {
    final state = WidgetsBinding.instance.lifecycleState;
    return state == null || state == AppLifecycleState.resumed;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _portfolioTimer?.cancel();
    if (state == AppLifecycleState.resumed) {
      _portfolioRetries = 0;
      unawaited(_refreshPortfolio());
    }
  }

  void _schedulePortfolioRefresh() {
    if (!mounted || !_foreground || _portfolioAccounts.isEmpty) return;
    _portfolioTimer?.cancel();
    final retry = _portfolioFailures.isNotEmpty;
    if (!retry) _portfolioRetries = 0;
    final delay = retry
        ? Duration(seconds: _retrySeconds[_portfolioRetries])
        : _portfolioInterval;
    if (retry && _portfolioRetries < _retrySeconds.length - 1) {
      _portfolioRetries++;
    }
    _portfolioTimer = Timer(delay, _onPortfolioCommit);
  }

  Future<void> _refreshPortfolio() {
    final reader = _portfolioReader;
    if (reader == null || _portfolioAccounts.isEmpty || !_foreground) {
      return Future.value();
    }
    _portfolioTimer?.cancel();
    final generation = _portfolioGeneration;
    return _portfolioLoad ??= reader
        .load(_portfolioAccounts, (account, read) {
          if (!mounted || generation != _portfolioGeneration) return;
          setState(() {
            final complete = read.state == PortfolioReadState.complete;
            if (read.state != PortfolioReadState.provisional) {
              _portfolioScanned.add(account.id);
            }
            if (complete) _portfolioFailures.remove(account.id);
            if (read.state == PortfolioReadState.partial) {
              _portfolioFailures.add(account.id);
            }
            final previous = {
              for (final position
                  in _portfolioPositions[account.id] ??
                      const <PortfolioPosition>[])
                position.holding.mint: position,
            };
            final next = complete
                ? <String, PortfolioPosition>{}
                : {...previous};
            for (final holding in read.holdings) {
              final old = previous[holding.mint]?.holding;
              final retainMetadata =
                  read.state == PortfolioReadState.provisional && old != null;
              final price = holding.priceUsd ?? old?.priceUsd;
              next[holding.mint] = PortfolioPosition(
                account,
                retainMetadata || (holding.priceUsd == null && price != null)
                    ? TokenHolding(
                        mint: holding.mint,
                        symbol: retainMetadata ? old.symbol : holding.symbol,
                        name: retainMetadata ? old.name : holding.name,
                        imageUrl: holding.imageUrl ?? old?.imageUrl,
                        balance: holding.balance,
                        decimals: holding.decimals,
                        uiBalance: holding.uiBalance,
                        priceUsd: price,
                        valueUsd: price == null
                            ? holding.valueUsd
                            : holding.uiBalance * price,
                        priceChange24h:
                            holding.priceChange24h ??
                            (holding.priceUsd == null
                                ? old?.priceChange24h
                                : null),
                      )
                    : holding,
              );
            }
            if (read.holdings.isNotEmpty || complete) {
              _portfolioPositions[account.id] = next.values.toList();
            }
          });
        })
        .whenComplete(() {
          if (generation == _portfolioGeneration) {
            _portfolioLoad = null;
            _schedulePortfolioRefresh();
          }
        });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _portfolioTimer?.cancel();
    _portfolioWallet?.swapCommittedTick.removeListener(_onPortfolioCommit);
    _portfolioReader?.dispose();
    super.dispose();
  }

  Future<void> _loadPreferences() async {
    SharedPreferences? prefs;
    var hidden = false;
    try {
      prefs = await SharedPreferences.getInstance();
      hidden = prefs.getBool(_balancePrivacyKey) ?? false;
    } catch (error) {
      debugPrint(
        'Could not load wallet display preferences: ${error.runtimeType}',
      );
    }
    if (!mounted) return;
    setState(() {
      _prefs = prefs;
      _balancesHidden = hidden;
      _preferencesReady = true;
    });
  }

  void _toggleBalancePrivacy() {
    setState(() {
      _balancesHidden = !_balancesHidden;
    });
    final prefs = _prefs;
    if (prefs != null) {
      unawaited(
        _savePreference(prefs.setBool(_balancePrivacyKey, _balancesHidden)),
      );
    }
  }

  Future<void> _savePreference(Future<bool> save) async {
    try {
      await save;
    } catch (error) {
      debugPrint(
        'Could not save wallet display preference: ${error.runtimeType}',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final wallet = context.watch<WalletService>();
    final store = context.watch<BalancesStore>();
    final backend = wallet.libwallet;
    final network = backend.currentNetwork;
    final groups = walletAccountGroups(wallet, context.l10n.walletsMgmtUnnamed);
    final group = network?.testNet == true
        ? null
        : activeWalletGroup(wallet, groups);
    final focused = focusedAdditionalWalletAccount(wallet, group);
    _bindPortfolio(wallet, group, focused);
    final chain = network == null
        ? null
        : '${network.type.name}.${network.chainId}';
    final catalogScope = group == null ? chain : 'portfolio';
    if (_catalogBackend != backend || _catalogScope != catalogScope) {
      _catalogBackend = backend;
      _catalogScope = catalogScope;
      _verifiedTokens = catalogScope == null
          ? null
          : () async {
              final keys = group != null
                  ? ['solana.mainnet', 'evm.1']
                  : [chain!];
              final values = await Future.wait(
                keys.map(
                  (key) => backend.verifiedCuratedTokenAddresses(network: key),
                ),
              );
              return Map.fromIterables(keys, values);
            }();
    }

    return FutureBuilder<Map<String, Set<String>>>(
      future: _verifiedTokens,
      builder: (context, snapshot) => _buildDashboard(
        context,
        wallet,
        store,
        group,
        focused,
        snapshot.connectionState == ConnectionState.done
            ? snapshot.data ?? const {}
            : const {},
      ),
    );
  }

  Widget _buildDashboard(
    BuildContext context,
    WalletService wallet,
    BalancesStore store,
    AccountSwitcherGroup? group,
    UnifiedAccount? focused,
    Map<String, Set<String>> verifiedTokens,
  ) {
    final l10n = context.l10n;
    final net = wallet.libwallet.currentNetwork;
    final nativeBalanceUnavailable =
        net != null &&
        BitcoinNativeBalance.supports(net) &&
        !wallet.assets.any(
          (asset) => asset.isNative && assetBelongsToNetwork(asset, net),
        );
    final scope = group != null
        ? 'wallet.dashboard.portfolio.coins.${group.storageId}'
              '${focused == null ? '' : '.account.${focused.id}'}'
        : 'wallet.dashboard.coins.${wallet.kind.name}.${wallet.publicKey ?? wallet.libwallet.accountId ?? ''}.${net?.type.name}.${net?.chainId}';
    if (_visibilityScope != scope) {
      _visibilityScope = scope;
      _editingScope = null;
    }
    final editing = _editingScope == scope;
    final overrides =
        _visibilityOverrides[scope] ??
        _prefs?.getStringList(scope)?.toSet() ??
        {};
    final portfolio = group == null
        ? const <PortfolioAsset>[]
        : mergePortfolioPositions([
            for (final account in _portfolioAccounts) ...[
              ...?_portfolioPositions[account.id],
              if (!(_portfolioPositions[account.id]?.any(
                    (p) => p.holding.mint.endsWith('.NATIVE'),
                  ) ??
                  false))
                PortfolioPosition(
                  account,
                  portfolioNativeHolding(account.chain),
                  available: false,
                ),
            ],
          ]);
    final portfolioByHolding = {for (final row in portfolio) row.holding: row};
    final displayTokens =
        group != null
              ? portfolio.map((row) => row.holding).toList()
              : [
                  ..._displayTokens(
                    wallet,
                    store.holdings,
                    nativeSolHolding: store.nativeSolHolding,
                  ),
                ]
          ..sort((a, b) => (b.valueUsd ?? 0).compareTo(a.valueUsd ?? 0));
    final solVerified = verifiedTokens['solana.mainnet'] ?? const <String>{};
    final ethVerified = (verifiedTokens['evm.1'] ?? const <String>{})
        .map((a) => a.toLowerCase())
        .toSet();
    final activeVerified =
        verifiedTokens['${net?.type.name}.${net?.chainId}'] ?? const <String>{};
    final activeNormalized = net?.type == NetworkType.evm
        ? activeVerified.map((key) => key.toLowerCase()).toSet()
        : activeVerified;
    String mintKey(TokenHolding holding) =>
        portfolioByHolding[holding]?.id ??
        (net?.type == NetworkType.evm
            ? holding.mint.toLowerCase()
            : holding.mint);
    bool isVerified(TokenHolding holding, {String? iconMint}) {
      final row = portfolioByHolding[holding];
      final mint = iconMint ?? holding.mint;
      final isBuiltInNative = portfolioChains.any(
        (chain) => holding.mint == portfolioNativeMint(chain),
      );
      if (isBuiltInNative && (row != null || net?.testNet != true)) return true;
      return switch (row?.chain) {
        'solana' => solVerified.contains(mint),
        'ethereum' => ethVerified.contains(mint.toLowerCase()),
        null => activeNormalized.contains(
          net?.type == NetworkType.evm ? mint.toLowerCase() : mint,
        ),
        _ => false,
      };
    }

    bool isHidden(TokenHolding holding) {
      final key = mintKey(holding);
      if (overrides.contains('+$key')) return true;
      if (overrides.contains('-$key')) return false;
      return _shouldAutoHide(holding, verified: isVerified(holding));
    }

    void setHidden(TokenHolding holding, bool hidden) {
      final key = mintKey(holding);
      final next = {...overrides}
        ..remove('+$key')
        ..remove('-$key')
        ..add('${hidden ? '+' : '-'}$key');
      setState(() => _visibilityOverrides[scope] = next);
      final prefs = _prefs;
      if (prefs != null) {
        unawaited(_savePreference(prefs.setStringList(scope, next.toList())));
      }
    }

    final rows = displayTokens.where(
      (holding) =>
          holding.mint.endsWith('.NATIVE') || holding.balance > BigInt.zero,
    );
    final visibleTokens = <TokenHolding>[];
    final hiddenTokens = <TokenHolding>[];
    for (final holding in rows) {
      (isHidden(holding) ? hiddenTokens : visibleTokens).add(holding);
    }

    return RefreshIndicator(
      // Pull-to-refresh: the store forces fresh balances + on-chain SPL
      // discovery + a tx-history backfill sweep, then reloads holdings + tx.
      onRefresh: () async {
        await Future.wait([store.refresh(), _refreshPortfolio()]);
      },
      color: context.tibaneColors.orange,
      child: ListView(
        padding: const EdgeInsets.all(16),
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          // Total portfolio balance from the current native position and
          // non-native token holdings.
          Center(
            child: Builder(
              builder: (context) {
                final nativeAssets = wallet.assets
                    .where(
                      (asset) =>
                          asset.isNative &&
                          wallet.libwallet.currentNetwork != null &&
                          assetBelongsToNetwork(
                            asset,
                            wallet.libwallet.currentNetwork!,
                          ),
                    )
                    .toList();
                final libwalletNativeFiat = nativeAssets.fold<double>(
                  0,
                  (sum, a) => sum + (a.fiatAmount?.toDouble() ?? 0),
                );
                final nativeSol = store.nativeSolHolding;
                final nativeHolding = displayTokens
                    .where((holding) => holding.mint.endsWith('.NATIVE'))
                    .firstOrNull;
                final nativeFiat =
                    nativeHolding?.valueUsd ??
                    (wallet.libwallet.currentNetwork?.type == NetworkType.solana
                        ? nativeSol?.valueUsd
                        : null) ??
                    libwalletNativeFiat;
                final partial =
                    group != null &&
                    (_portfolioFailures.isNotEmpty ||
                        _portfolioAccounts.any(
                          (a) => !_portfolioScanned.contains(a.id),
                        ) ||
                        portfolio.any(
                          (row) =>
                              row.holding.balance > BigInt.zero &&
                              row.holding.valueUsd == null,
                        ));
                final nativeFiatUnknown =
                    group == null &&
                    (nativeBalanceUnavailable ||
                        (nativeHolding != null &&
                            nativeHolding.uiBalance > 0 &&
                            nativeHolding.valueUsd == null));
                // Sum every non-native displayed token's USD value. On
                // Solana these are the Jupiter holdings; on EVM/BTC they
                // are the libwallet asset rows — keeping the headline in
                // step with the token list on every chain.
                final tokensFiat = displayTokens
                    .where((h) => !h.mint.endsWith('.NATIVE'))
                    .fold<double>(0, (sum, h) => sum + (h.valueUsd ?? 0));
                final totalUsd = group != null
                    ? portfolio.fold<double>(
                        0,
                        (sum, row) => sum + (row.holding.valueUsd ?? 0),
                      )
                    : nativeFiat + tokensFiat;
                final performance = group != null
                    ? calculatePortfolioPerformance24h([
                        for (final row in portfolio)
                          PortfolioPosition24h(
                            currentValueUsd: row.holding.valueUsd ?? 0,
                            percentChange24h: row.holding.priceChange24h,
                          ),
                      ], allowPartial: true)
                    : nativeFiatUnknown
                    ? null
                    : calculatePortfolioPerformance24h([
                        if (nativeHolding != null)
                          PortfolioPosition24h(
                            currentValueUsd: nativeFiat,
                            percentChange24h:
                                nativeHolding.priceChange24h ??
                                nativeAssets
                                    .firstOrNull
                                    ?.fiatQuote
                                    ?.percentChange24h,
                          ),
                        for (final token in displayTokens)
                          if (!token.mint.endsWith('.NATIVE'))
                            PortfolioPosition24h(
                              currentValueUsd: token.valueUsd ?? 0,
                              percentChange24h: token.priceChange24h,
                            ),
                      ]);
                // Express the dollar total in SOL when we have enough
                // signal to compute the SOL price (native fiat ÷ native
                // ui-balance). Falls back to silence on non-Solana
                // networks or when balances haven't loaded yet rather
                // than printing a misleading 0.
                final solUi =
                    nativeSol?.uiBalance ?? wallet.solBalance.toDouble() / 1e9;
                final solPriceUsd = (nativeFiat > 0 && solUi > 0)
                    ? nativeFiat / solUi
                    : null;
                final totalInSol = group == null && solPriceUsd != null
                    ? totalUsd / solPriceUsd
                    : null;
                final totalStyle = context.textTheme.displaySmall;
                return Column(
                  children: [
                    Tooltip(
                      message: _balancesHidden
                          ? l10n.dashboardShowBalances
                          : l10n.dashboardHideBalances,
                      child: InkWell(
                        key: const Key('wallet-total-balance'),
                        borderRadius: BorderRadius.circular(8),
                        splashFactory: NoSplash.splashFactory,
                        highlightColor: Colors.transparent,
                        onTap: _preferencesReady ? _toggleBalancePrivacy : null,
                        child: SizedBox(
                          width: double.infinity,
                          child: _BalancePrivacySlot(
                            hidden: _balancesHidden,
                            mask: _PrivateBalanceFaces(
                              color:
                                  totalStyle?.color ??
                                  context.tibaneColors.text,
                            ),
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                '\$${totalUsd.toStringAsFixed(2)}',
                                style: totalStyle?.copyWith(
                                  fontSize:
                                      (totalStyle.fontSize ?? 36) * 1.38 * 1.15,
                                  fontWeight: FontWeight.w700,
                                  height: 1,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (totalInSol != null) ...[
                      _BalancePrivacySlot(
                        hidden: _balancesHidden,
                        mask: Text(
                          _balanceMask,
                          style: context.tibaneMono(
                            fontSize: 13,
                            color: context.tibaneColors.textMuted,
                          ),
                        ),
                        child: Text(
                          '${totalInSol.toStringAsFixed(4)} SOL',
                          style: context.tibaneMono(
                            fontSize: 13,
                            color: context.tibaneColors.textMuted,
                          ),
                        ),
                      ),
                    ],
                    if (performance != null) ...[
                      const SizedBox(height: 8),
                      _BalancePrivacySlot(
                        hidden: _balancesHidden,
                        mask: const Text(_balanceMask),
                        child: _PortfolioPerformanceLine(
                          performance: performance,
                          partial: partial || performance.isPartial,
                        ),
                      ),
                    ],
                  ],
                );
              },
            ),
          ),
          const SizedBox(height: 24),

          // Action buttons — swap entry hidden in UK mode.
          Builder(
            builder: (context) {
              final isUk = context.watch<UkComplianceService>().isUk;
              return Row(
                children: [
                  WalletActionButton(
                    icon: WalletActionIcon.receive,
                    label: l10n.receiveTitle,
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => group == null || focused != null
                            ? ReceiveScreen(account: focused)
                            : const ReceiveAccountsScreen(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  WalletActionButton(
                    icon: WalletActionIcon.send,
                    label: l10n.dashboardSend,
                    onTap: () => _openAccountAction(
                      context,
                      group,
                      focused: focused,
                      swap: false,
                    ),
                  ),
                  if (!isUk) ...[
                    const SizedBox(width: 12),
                    WalletActionButton(
                      icon: WalletActionIcon.swap,
                      label: l10n.swapButton,
                      onTap: () => _openAccountAction(
                        context,
                        group,
                        focused: focused,
                        swap: true,
                      ),
                    ),
                  ],
                ],
              );
            },
          ),
          const SizedBox(height: 14),
          OutlinedButton.icon(
            key: const Key('wallet-token-search'),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => const TokenSearchScreen(autofocus: true),
              ),
            ),
            icon: const Icon(Icons.search, size: 18),
            label: Text(
              l10n.walletTokenSearchHint,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            style: OutlinedButton.styleFrom(
              alignment: AlignmentDirectional.centerStart,
              foregroundColor: context.tibaneColors.textMuted.withValues(
                alpha: 0.512,
              ),
              side: BorderSide(
                color: context.tibaneColors.orange.withValues(alpha: 0.324),
              ),
              minimumSize: const Size(0, 44),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
          ),
          const SizedBox(height: 10),

          if (visibleTokens.isEmpty && hiddenTokens.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Center(
                child: Text(
                  l10n.dashboardNoTokens,
                  style: TextStyle(color: context.tibaneColors.textMuted),
                ),
              ),
            ),
          ...[
            for (final h in visibleTokens) (holding: h, hidden: false),
            (holding: null, hidden: false),
            if (editing)
              for (final h in hiddenTokens) (holding: h, hidden: true),
          ].map((row) {
            final h = row.holding;
            if (h == null) {
              return Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  key: const Key('wallet-hide-coins'),
                  onPressed: _preferencesReady
                      ? () => setState(
                          () => _editingScope = editing ? null : scope,
                        )
                      : null,
                  style: TextButton.styleFrom(
                    foregroundColor: context.tibaneColors.textDim,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          l10n.dashboardHideCoins(hiddenTokens.length),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(
                        editing ? Icons.expand_less : Icons.expand_more,
                        size: 18,
                      ),
                    ],
                  ),
                ),
              );
            }
            final portfolioRow = portfolioByHolding[h];
            final isNativeRow = h.mint.endsWith('.NATIVE');
            final isSolanaNative =
                isNativeRow &&
                (portfolioRow != null
                    ? portfolioRow.chain == 'solana'
                    : net?.type == NetworkType.solana);
            // Defer to TokenIcon's wsolMint → sol.png branch for
            // Solana so it matches every other surface that shows
            // SOL. Other networks fall back to the bundled brand
            // logo since TokenIcon has no equivalent shortcut for
            // them.
            final assetPath = !isNativeRow || isSolanaNative
                ? null
                : portfolioRow != null
                ? networkLogoAssetForChain(portfolioRow.chain)
                : net != null
                ? networkLogoAsset(net)
                : null;
            final isEvmNative = isNativeRow && net?.type == NetworkType.evm;
            VoidCallback? openDetails;
            if (portfolioRow != null) {
              if (portfolioRow.available) {
                openDetails = () =>
                    _openPortfolioDetails(context, portfolioRow, assetPath);
              }
            } else if (isSolanaNative) {
              openDetails = () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) =>
                      TokenDetailScreen(mint: wsolMint, initialHolding: h),
                ),
              );
            } else if (isEvmNative) {
              openDetails = () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => TokenDetailScreen.native(
                    holding: h,
                    nativeAssetPath: assetPath,
                  ),
                ),
              );
            } else if (!isNativeRow) {
              openDetails = () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) =>
                      TokenDetailScreen(mint: h.mint, initialHolding: h),
                ),
              );
            }
            // The mint we hand to TokenIcon: for Solana-native, use
            // wsolMint so the bundled sol.png wins; otherwise pass
            // the row's mint untouched (synthetic `.NATIVE` sentinel
            // for non-Solana native, real on-chain mint for SPL).
            final iconMint = isSolanaNative ? wsolMint : h.mint;
            final verified = isVerified(h, iconMint: iconMint);
            final subtitle = portfolioRow != null
                ? chainLabel(portfolioRow.chain)
                : h.name;
            return Padding(
              key: ValueKey('wallet-coin-${portfolioRow?.id ?? h.mint}'),
              padding: const EdgeInsets.only(bottom: 6),
              child: TibaneCard(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                onTap: editing ? () => setHidden(h, !row.hidden) : openDetails,
                child: Row(
                  children: [
                    if (editing)
                      Checkbox(
                        value: row.hidden,
                        onChanged: (value) => setHidden(h, value ?? false),
                        activeColor: context.tibaneColors.orange,
                        semanticLabel: h.symbol.isNotEmpty ? h.symbol : h.name,
                      ),
                    TokenIcon(
                      imageUrl: h.imageUrl,
                      assetPath: assetPath,
                      mint: iconMint,
                      useOnlyProvidedImage:
                          portfolioRow?.chain == 'ethereum' && !isNativeRow,
                      symbol: h.symbol.isNotEmpty ? h.symbol : h.name,
                      size: 44.85,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  h.symbol.isNotEmpty ? h.symbol : h.name,
                                  style: TextStyle(
                                    fontWeight: FontWeight.w600,
                                    fontSize: 16.1,
                                    height: _coinLineHeight,
                                    color: context.tibaneColors.text,
                                  ),
                                ),
                              ),
                              if (verified) ...[
                                const SizedBox(width: 4),
                                const VerifiedTokenBadge(),
                              ],
                            ],
                          ),
                          if (subtitle.isNotEmpty && subtitle != h.symbol)
                            Text(
                              subtitle,
                              style: context
                                  .tibaneMono(
                                    fontSize: 13.2,
                                    color: context.tibaneColors.textMuted,
                                  )
                                  .copyWith(height: _coinLineHeight),
                            ),
                        ],
                      ),
                    ),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        _tokenBalanceText(
                          formatWalletAssetBalance(
                            h.balance,
                            h.decimals,
                            h.mint,
                          ),
                          context
                              .tibaneMono(fontSize: 18.4)
                              .copyWith(height: _coinLineHeight),
                        ),
                        _tokenBalanceText(
                          '\$${(h.valueUsd ?? 0).toStringAsFixed(2)}',
                          context
                              .tibaneMono(
                                fontSize: 13.2,
                                color: context.tibaneColors.textMuted,
                              )
                              .copyWith(height: _coinLineHeight),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          }),
        ],
      ),
    );
  }

  Future<UnifiedAccount?> _pickActionAccount(
    BuildContext context,
    List<UnifiedAccount> accounts,
    String title,
  ) {
    if (accounts.length <= 1) return Future.value(accounts.firstOrNull);
    return Navigator.of(context).push<UnifiedAccount>(
      MaterialPageRoute(
        builder: (_) => ReceiveAccountsScreen(
          selectionTitle: title,
          onlyAccounts: accounts.map((a) => a.id).toSet(),
        ),
      ),
    );
  }

  Future<bool> _activateForAction(
    BuildContext context,
    WalletService wallet,
    UnifiedAccount account,
  ) async {
    if (_changingActionAccount) return false;
    _changingActionAccount = true;
    try {
      bool matches(Network? net) => isPortfolioNetworkForAccount(account, net);

      final active = wallet.libwallet.currentNetwork;
      if (wallet.currentAccount?.id != account.id ||
          wallet.libwallet.accountId != account.accountId ||
          !matches(active)) {
        final target = matches(active)
            ? active
            : (await wallet.libwallet.listNetworks())
                  .where(matches)
                  .firstOrNull;
        if (!context.mounted) return false;
        if (target == null ||
            !await wallet.setCurrentAccount(account, networkId: target.id) ||
            !matches(wallet.libwallet.currentNetwork) ||
            wallet.libwallet.accountId != account.accountId) {
          throw StateError('Could not select the expected signing account');
        }
      }
      return context.mounted;
    } catch (_) {
      if (context.mounted) {
        showWalletError(context, context.l10n.accountSwitcherSwitchFailed);
      }
      return false;
    } finally {
      _changingActionAccount = false;
    }
  }

  Future<void> _openAccountAction(
    BuildContext context,
    AccountSwitcherGroup? group, {
    UnifiedAccount? focused,
    required bool swap,
  }) async {
    if (_changingActionAccount) return;
    if (group != null) {
      final wallet = context.read<WalletService>();
      final l10n = context.l10n;
      final accounts = (focused == null ? group.accounts : [focused])
          .where((a) => !swap || (a.chain == 'solana' || a.chain == 'ethereum'))
          .toList();
      final target = await _pickActionAccount(
        context,
        accounts,
        swap ? l10n.swapButton : l10n.dashboardSend,
      );
      if (target == null ||
          !context.mounted ||
          !await _activateForAction(context, wallet, target)) {
        return;
      }
    }
    if (!context.mounted) return;
    if (swap) {
      _openSwap(context);
    } else {
      Navigator.of(
        context,
      ).push(MaterialPageRoute(builder: (_) => const SendScreen()));
    }
  }

  Future<void> _openPortfolioDetails(
    BuildContext context,
    PortfolioAsset row,
    String? assetPath,
  ) async {
    if (_changingActionAccount) return;
    final wallet = context.read<WalletService>();
    final funded = row.positions
        .where((p) => p.available && p.holding.balance > BigInt.zero)
        .toList();
    final positions = funded.isNotEmpty
        ? funded
        : row.positions.where((p) => p.available).take(1).toList();
    final accounts = {
      for (final p in positions) p.account.id: p.account,
    }.values.toList();
    final target = await _pickActionAccount(
      context,
      accounts,
      row.holding.symbol,
    );
    if (target == null ||
        !context.mounted ||
        !await _activateForAction(context, wallet, target) ||
        !context.mounted) {
      return;
    }
    final selected = mergePortfolioPositions(
      positions.where((p) => p.account.id == target.id),
    ).single.holding;
    final native = selected.mint.endsWith('.NATIVE');
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => row.chain == 'solana' && selected.mint != wsolMint
            ? TokenDetailScreen(
                mint: native ? wsolMint : selected.mint,
                initialHolding: selected,
              )
            : TokenDetailScreen.snapshot(
                holding: selected,
                nativeAssetPath: assetPath,
              ),
      ),
    );
  }

  Widget _tokenBalanceText(String value, TextStyle style) =>
      _BalancePrivacySlot(
        hidden: _balancesHidden,
        alignment: AlignmentDirectional.centerEnd,
        reserveMaskWidth: true,
        mask: Text(_balanceMask, style: style),
        child: Text(value, style: style),
      );

  String _roundedTokenBalance(TokenHolding holding) =>
      formatTokenAmount(holding.balance, holding.decimals, displayDecimals: 4);

  bool _shouldAutoHide(TokenHolding holding, {required bool verified}) {
    if (holding.mint.endsWith('.NATIVE')) return false;
    if (holding.valueUsd?.toStringAsFixed(2) == '0.00' &&
        _roundedTokenBalance(holding) == '0.0000') {
      return true;
    }
    // A missing price alone is not evidence of spam.
    return !verified &&
        !commonTokens.any((token) => token.mint == holding.mint) &&
        (holding.valueUsd ?? 0) < 0.01 &&
        (_promotionalName.hasMatch(holding.name) ||
            _promotionalName.hasMatch(holding.symbol));
  }

  /// Tokens to render in the Tokens tab. Always prepends a synthetic
  /// row for the active network's native asset (SOL / ETH / BNB /
  /// MATIC / BTC / LTC / DOGE) — even when the balance is zero — so
  /// the user can see and reach the network's native currency without
  /// reading the headline balance bar.
  ///
  /// The row's symbol/name/balance/decimals come from the matching
  /// `Asset` in `_assets` when it has loaded; otherwise the row falls
  /// back to the network's `currencySymbol` and a zero balance so the
  /// list isn't empty during the brief window before assets arrive.
  /// [BalancesStore] keeps its native SOL quote separate, so the SPL path
  /// never duplicates SOL.
  List<TokenHolding> _displayTokens(
    WalletService wallet,
    List<TokenHolding> holdings, {
    TokenHolding? nativeSolHolding,
  }) {
    final native = _nativeRowForCurrentNetwork(
      wallet,
      nativeSolHolding: nativeSolHolding,
    );
    final net = wallet.libwallet.currentNetwork;
    final isSolana = (net?.type ?? NetworkType.solana) == NetworkType.solana;

    if (isSolana) {
      // Solana: native SOL row + Jupiter-discovered SPL holdings (the list is
      // built with `excludeMint: wsolMint`, so SOL is never duplicated).
      if (native == null) return holdings;
      return [native, ...holdings];
    }

    // Non-Solana (EVM / Bitcoin): libwallet's getAssets is the source of
    // truth for token balances — Jupiter is Solana-only and `_holdings`
    // is empty here. Build a row per non-native asset on the active
    // network; the native asset is already rendered by `native`.
    final tokens = <TokenHolding>[];
    for (final a in wallet.assets) {
      if (net != null && !assetBelongsToNetwork(a, net)) continue;
      if (a.isNative) continue;
      tokens.add(_assetToHolding(a));
    }
    if (native == null) return tokens;
    return [native, ...tokens];
  }

  /// Convert a libwallet [Asset] (non-native token on the active
  /// network) into a [TokenHolding] row. Decimals come from
  /// `amount.exp` (authoritative); the fiat unit price is derived from
  /// the fiat total ÷ ui-balance when both are present.
  TokenHolding _assetToHolding(Asset a) {
    final balance = a.amount.value;
    final decimals = a.amount.exp;
    final divisor = BigInt.from(10).pow(decimals);
    final uiBalance = decimals > 0
        ? balance.toDouble() / divisor.toDouble()
        : balance.toDouble();
    final valueUsd = a.fiatAmount?.toDouble();
    final priceUsd = (uiBalance > 0 && valueUsd != null && valueUsd > 0)
        ? valueUsd / uiBalance
        : null;
    return TokenHolding(
      mint: a.tokenAddress ?? a.key,
      symbol: a.symbol,
      name: a.name.isNotEmpty ? a.name : a.symbol,
      imageUrl: null,
      balance: balance,
      decimals: decimals,
      uiBalance: uiBalance,
      priceUsd: priceUsd,
      valueUsd: (valueUsd != null && valueUsd > 0) ? valueUsd : null,
      priceChange24h: a.fiatQuote?.percentChange24h,
    );
  }

  TokenHolding? _nativeRowForCurrentNetwork(
    WalletService wallet, {
    TokenHolding? nativeSolHolding,
  }) {
    final net = wallet.libwallet.currentNetwork;
    if (net == null) return null;
    final mintKey = '${net.type.name}.${net.chainId}.NATIVE';

    if (net.type == NetworkType.solana && nativeSolHolding != null) {
      return TokenHolding(
        mint: mintKey,
        symbol: 'SOL',
        name: 'Solana',
        imageUrl: null,
        balance: nativeSolHolding.balance,
        decimals: 9,
        uiBalance: nativeSolHolding.uiBalance,
        priceUsd: nativeSolHolding.priceUsd,
        valueUsd: nativeSolHolding.valueUsd,
        priceChange24h: nativeSolHolding.priceChange24h,
      );
    }

    // Asset rows are what libwallet's getAssets returns; the native one
    // is whichever entry has the .NATIVE suffix on its key and matches
    // the active network. There is at most one per (account, network).
    Asset? nativeAsset;
    for (final a in wallet.assets) {
      if (a.isNative && assetBelongsToNetwork(a, net)) {
        nativeAsset = a;
        break;
      }
    }

    final ethWei = net.type == NetworkType.evm && net.chainId == '1'
        ? wallet.ethBalanceWei
        : null;
    if (ethWei != null) {
      final uiBalance = ethWei.toDouble() / 1e18;
      final assetUi = nativeAsset?.amount.toDouble() ?? 0;
      final fiatAmount = nativeAsset?.fiatAmount?.toDouble();
      final libwalletPrice =
          nativeAsset?.fiatQuote?.price ??
          (assetUi > 0 && fiatAmount != null ? fiatAmount / assetUi : null);
      final priceUsd = libwalletPrice != null && libwalletPrice > 0
          ? libwalletPrice
          : wallet.ethPriceUsd;
      return TokenHolding(
        mint: mintKey,
        symbol: 'ETH',
        name: net.name,
        imageUrl: null,
        balance: ethWei,
        decimals: 18,
        uiBalance: uiBalance,
        priceUsd: priceUsd,
        valueUsd: priceUsd == null ? null : uiBalance * priceUsd,
        priceChange24h: nativeAsset?.fiatQuote?.percentChange24h,
      );
    }

    if (nativeAsset != null) {
      final balance = nativeAsset.amount.value;
      final decimals = nativeAsset.amount.exp;
      final divisor = BigInt.from(10).pow(decimals);
      final uiBalance = decimals > 0
          ? balance.toDouble() / divisor.toDouble()
          : balance.toDouble();
      final libwalletValueUsd = nativeAsset.fiatAmount?.toDouble();
      final libwalletPriceUsd = nativeAsset.fiatQuote?.price;
      final priceUsd = libwalletPriceUsd != null && libwalletPriceUsd > 0
          ? libwalletPriceUsd
          : uiBalance > 0 && libwalletValueUsd != null && libwalletValueUsd > 0
          ? libwalletValueUsd / uiBalance
          : net.type == NetworkType.bitcoin
          ? wallet.bitcoinFamilyPriceUsd
          : null;
      final valueUsd = uiBalance == 0
          ? 0.0
          : libwalletValueUsd != null && libwalletValueUsd > 0
          ? libwalletValueUsd
          : priceUsd == null
          ? null
          : uiBalance * priceUsd;
      return TokenHolding(
        mint: mintKey,
        symbol: nativeAsset.symbol.isNotEmpty
            ? nativeAsset.symbol
            : net.currencySymbol,
        name: nativeAsset.name.isNotEmpty ? nativeAsset.name : net.name,
        imageUrl: null,
        balance: balance,
        decimals: decimals,
        uiBalance: uiBalance,
        priceUsd: priceUsd,
        valueUsd: valueUsd,
        priceChange24h: nativeAsset.fiatQuote?.percentChange24h,
      );
    }

    // Solana fallback: WalletService caches the SOL balance separately
    // (refreshBalances populates it before getAssets returns), so we
    // can render a populated row even on a cold dashboard mount.
    if (net.type == NetworkType.solana) {
      final uiBalance = wallet.solBalance.toDouble() / 1e9;
      final valueUsd = wallet.solFiatUsd;
      final priceUsd = uiBalance > 0 && valueUsd > 0
          ? valueUsd / uiBalance
          : null;
      return TokenHolding(
        mint: mintKey,
        symbol: 'SOL',
        name: 'Solana',
        imageUrl: null,
        balance: wallet.solBalance,
        decimals: 9,
        uiBalance: uiBalance,
        priceUsd: priceUsd,
        valueUsd: valueUsd > 0 ? valueUsd : null,
      );
    }

    // No native Asset yet (assets haven't loaded) and not Solana — render
    // a zero-balance placeholder so the network's native ticker is at
    // least visible while we wait.
    return TokenHolding(
      mint: mintKey,
      symbol: net.currencySymbol.isNotEmpty ? net.currencySymbol : 'NATIVE',
      name: net.name.isNotEmpty ? net.name : 'Native',
      imageUrl: null,
      balance: BigInt.zero,
      decimals: 0,
      uiBalance: 0,
    );
  }

  /// Open the swap screen pre-filled with the requested input/output mints.
  /// Defaults: input = SOL (wSOL), output = ChiefPussy — the dashboard's
  /// headline "Swap" action wants this; the token rows override input to
  /// the tapped mint and output to SOL.
  void _openSwap(
    BuildContext context, {
    String? inputMint,
    String? outputMint,
  }) {
    final l10n = context.l10n;
    final ethereum =
        context.read<WalletService>().libwallet.currentNetwork?.type ==
        NetworkType.evm;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          backgroundColor: context.tibaneColors.background,
          appBar: AppBar(title: Text(l10n.swapButton)),
          body: SwapScreen(
            initialInputMint:
                inputMint ?? (ethereum ? evmNativeSwapMint : wsolMint),
            initialOutputMint: outputMint ?? (ethereum ? null : chiefPussyMint),
          ),
        ),
      ),
    );
  }
}

class _BalancePrivacySlot extends StatelessWidget {
  const _BalancePrivacySlot({
    required this.hidden,
    required this.mask,
    required this.child,
    this.alignment = AlignmentDirectional.center,
    this.reserveMaskWidth = false,
  });

  final bool hidden;
  final Widget mask;
  final Widget child;
  final AlignmentGeometry alignment;
  final bool reserveMaskWidth;

  @override
  Widget build(BuildContext context) {
    // Keep the revealed layout, but don't paint it or expose it to VoiceOver.
    return Stack(
      alignment: alignment,
      children: [
        Visibility.maintain(
          visible: !hidden,
          child: ExcludeSemantics(excluding: hidden, child: child),
        ),
        if (reserveMaskWidth)
          Visibility.maintain(
            visible: hidden,
            child: ExcludeSemantics(excluding: !hidden, child: mask),
          )
        else if (hidden)
          Positioned.fill(
            child: Align(
              alignment: alignment,
              child: FittedBox(fit: BoxFit.scaleDown, child: mask),
            ),
          ),
      ],
    );
  }
}

class _PrivateBalanceFaces extends StatelessWidget {
  const _PrivateBalanceFaces({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Row(
      key: const Key('wallet-hidden-balance-faces'),
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < 5; i++) ...[
          if (i > 0) const SizedBox(width: 6),
          SvgPicture.asset(
            'assets/icons/wallet-balance-hidden.svg',
            width: 30,
            height: 30,
            colorFilter: ColorFilter.mode(color, BlendMode.srcIn),
          ),
        ],
      ],
    ),
  );
}

class _PortfolioPerformanceLine extends StatelessWidget {
  final PortfolioPerformance24h performance;
  final bool partial;

  const _PortfolioPerformanceLine({
    required this.performance,
    required this.partial,
  });

  @override
  Widget build(BuildContext context) {
    final positive = performance.amountUsd >= 0;
    final color = positive
        ? context.tibaneColors.cyan
        : context.tibaneColors.error;
    final percent = _signedNumber(performance.percent, suffix: '%');
    final amount = NumberFormat.currency(
      locale: 'en_US',
      symbol: r'$',
      decimalDigits: 2,
    ).format(performance.amountUsd.abs());
    final signedAmount = '${positive ? '+' : '-'}$amount';
    final l10n = context.l10n;

    return Semantics(
      label: partial
          ? l10n.dashboardPnl24hPartialSemantics(percent, signedAmount)
          : l10n.dashboardPnl24hSemantics(percent, signedAmount),
      excludeSemantics: true,
      child: Transform.translate(
        offset: const Offset(-3, 0),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            key: const Key('wallet-pnl-content'),
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: color.withValues(alpha: 0.35)),
                ),
                child: Text(
                  amount,
                  style: GoogleFonts.dmSans(
                    textStyle: context.tibaneMono(fontSize: 12, color: color),
                    fontWeight: FontWeight.w700,
                  ).copyWith(fontFamilyFallback: cjkFallback),
                ),
              ),
              const SizedBox(width: 7),
              Text(
                percent,
                style: context
                    .tibaneMono(fontSize: 11, color: color)
                    .copyWith(fontWeight: FontWeight.w800),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String _signedNumber(double value, {String suffix = ''}) {
  final sign = value >= 0 ? '+' : '-';
  final absolute = value.abs();
  final decimals = absolute >= 10 ? 1 : 2;
  return '$sign${absolute.toStringAsFixed(decimals)}$suffix';
}
