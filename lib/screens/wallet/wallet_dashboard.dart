import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:libwallet/libwallet.dart' show Asset, NetworkType;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../constants/solana_constants.dart';
import '../../l10n/l10n.dart';
import '../../services/balances_store.dart';
import '../../services/jupiter_service.dart';
import '../../services/portfolio_performance.dart';
import '../../services/wallet/asset_network.dart';
import '../../services/wallet/libwallet_backend.dart';
import '../../services/uk_compliance_service.dart';
import '../../services/wallet_service.dart';
import '../../theme/tibane_theme.dart';
import '../../widgets/network_logos.dart';
import '../../widgets/tibane_card.dart';
import '../../widgets/token_icon.dart';
import '../../widgets/token_picker_tile.dart';
import '../swap_screen.dart';
import '../token_detail_screen.dart';
import '../token_search_screen.dart';
import 'receive_screen.dart';
import 'send_screen.dart';
import 'widgets/wallet_action_button.dart';
import '../../utils/context_extensions.dart';

class WalletDashboard extends StatefulWidget {
  const WalletDashboard({super.key});

  @override
  State<WalletDashboard> createState() => _WalletDashboardState();
}

class _WalletDashboardState extends State<WalletDashboard> {
  static const _balancePrivacyKey = 'wallet.dashboard.balance_hidden';
  static const _balanceMask = '******';
  static final _promotionalName = RegExp(
    r'https?://|www\.|\b(?:claim|visit|redeem)\b.*\b(?:reward|airdrop|bonus|now)\b',
    caseSensitive: false,
  );

  LibwalletBackend? _catalogBackend;
  String? _catalogChain;
  Future<Set<String>>? _verifiedTokens;
  SharedPreferences? _prefs;
  bool _balancesHidden = true;
  bool _preferencesReady = false;
  String? _visibilityScope;
  String? _editingScope;
  final _visibilityOverrides = <String, Set<String>>{};

  @override
  void initState() {
    super.initState();
    unawaited(_loadPreferences());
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
    final chain = network == null
        ? null
        : '${network.type.name}.${network.chainId}';
    if (_catalogBackend != backend || _catalogChain != chain) {
      _catalogBackend = backend;
      _catalogChain = chain;
      _verifiedTokens = chain == null
          ? null
          : backend.verifiedCuratedTokenAddresses(network: chain);
    }

    return FutureBuilder<Set<String>>(
      future: _verifiedTokens,
      builder: (context, snapshot) => _buildDashboard(
        context,
        wallet,
        store,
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
    Set<String> verifiedTokens,
  ) {
    final l10n = context.l10n;
    final net = wallet.libwallet.currentNetwork;
    final scope =
        'wallet.dashboard.coins.${wallet.kind.name}.${wallet.publicKey ?? wallet.libwallet.accountId ?? ''}.${net?.type.name}.${net?.chainId}';
    if (_visibilityScope != scope) {
      _visibilityScope = scope;
      _editingScope = null;
    }
    final editing = _editingScope == scope;
    final overrides =
        _visibilityOverrides[scope] ??
        _prefs?.getStringList(scope)?.toSet() ??
        {};
    final displayTokens = _displayTokens(
      wallet,
      store.holdings,
      nativeSolHolding: store.nativeSolHolding,
    );
    final verified = net?.type == NetworkType.evm
        ? verifiedTokens.map((address) => address.toLowerCase()).toSet()
        : verifiedTokens;
    String mintKey(TokenHolding holding) => net?.type == NetworkType.evm
        ? holding.mint.toLowerCase()
        : holding.mint;
    bool isHidden(TokenHolding holding) {
      final key = mintKey(holding);
      if (overrides.contains('+$key')) return true;
      if (overrides.contains('-$key')) return false;
      return _shouldAutoHide(holding, verified: verified.contains(key));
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
      onRefresh: store.refresh,
      color: TibaneColors.orange,
      child: ListView(
        padding: const EdgeInsets.all(16),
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
                final nativeHolding = displayTokens.firstOrNull;
                final nativeFiat =
                    nativeHolding?.valueUsd ??
                    (wallet.libwallet.currentNetwork?.type == NetworkType.solana
                        ? nativeSol?.valueUsd
                        : null) ??
                    libwalletNativeFiat;
                final nativeFiatUnknown =
                    nativeHolding != null &&
                    nativeHolding.uiBalance > 0 &&
                    nativeHolding.valueUsd == null;
                // Sum every non-native displayed token's USD value. On
                // Solana these are the Jupiter holdings; on EVM/BTC they
                // are the libwallet asset rows — keeping the headline in
                // step with the token list on every chain.
                final tokensFiat = displayTokens
                    .where((h) => !h.mint.endsWith('.NATIVE'))
                    .fold<double>(0, (sum, h) => sum + (h.valueUsd ?? 0));
                final totalUsd = nativeFiat + tokensFiat;
                final performance = nativeFiatUnknown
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
                final totalInSol = solPriceUsd != null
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
                              color: totalStyle?.color ?? TibaneColors.text,
                            ),
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                nativeFiatUnknown
                                    ? '--'
                                    : '\$${totalUsd.toStringAsFixed(2)}',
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
                          style: monoStyle(
                            fontSize: 13,
                            color: TibaneColors.textMuted,
                          ),
                        ),
                        child: Text(
                          '${totalInSol.toStringAsFixed(4)} SOL',
                          style: monoStyle(
                            fontSize: 13,
                            color: TibaneColors.textMuted,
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
                      MaterialPageRoute(builder: (_) => const ReceiveScreen()),
                    ),
                  ),
                  const SizedBox(width: 12),
                  WalletActionButton(
                    icon: WalletActionIcon.send,
                    label: l10n.dashboardSend,
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const SendScreen()),
                    ),
                  ),
                  if (!isUk) ...[
                    const SizedBox(width: 12),
                    WalletActionButton(
                      icon: WalletActionIcon.swap,
                      label: l10n.swapButton,
                      onTap: () => _openSwap(context),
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
              foregroundColor: TibaneColors.textMuted.withValues(alpha: 0.512),
              side: BorderSide(
                color: TibaneColors.orange.withValues(alpha: 0.324),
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
                  style: const TextStyle(color: TibaneColors.textMuted),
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
                    foregroundColor: TibaneColors.textDim,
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
            final isNativeRow = h.mint.endsWith('.NATIVE');
            final isSolanaNative =
                isNativeRow && net?.type == NetworkType.solana;
            // Defer to TokenIcon's wsolMint → sol.png branch for
            // Solana so it matches every other surface that shows
            // SOL. Other networks fall back to the bundled brand
            // logo since TokenIcon has no equivalent shortcut for
            // them.
            final assetPath = isNativeRow && !isSolanaNative && net != null
                ? networkLogoAsset(net)
                : null;
            final isEvmNative = isNativeRow && net?.type == NetworkType.evm;
            VoidCallback? openDetails;
            if (isSolanaNative) {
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
            final isVerified = verified.contains(
              net?.type == NetworkType.evm ? iconMint.toLowerCase() : iconMint,
            );
            final roundedBalance = _roundedTokenBalance(h);
            return Padding(
              key: ValueKey('wallet-coin-${h.mint}'),
              padding: const EdgeInsets.only(bottom: 6),
              child: TibaneCard(
                padding: const EdgeInsets.all(12),
                onTap: editing ? () => setHidden(h, !row.hidden) : openDetails,
                child: Row(
                  children: [
                    if (editing)
                      Checkbox(
                        value: row.hidden,
                        onChanged: (value) => setHidden(h, value ?? false),
                        activeColor: TibaneColors.orange,
                        semanticLabel: h.symbol.isNotEmpty ? h.symbol : h.name,
                      ),
                    TokenIcon(
                      imageUrl: h.imageUrl,
                      assetPath: assetPath,
                      mint: iconMint,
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
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                    fontSize: 16.1,
                                    color: TibaneColors.text,
                                  ),
                                ),
                              ),
                              if (isVerified) ...[
                                const SizedBox(width: 4),
                                const VerifiedTokenBadge(),
                              ],
                            ],
                          ),
                          if (h.name.isNotEmpty && h.name != h.symbol)
                            Text(
                              h.name,
                              style: monoStyle(
                                fontSize: 13.2,
                                color: TibaneColors.textMuted,
                              ),
                            ),
                        ],
                      ),
                    ),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        _tokenBalanceText(
                          h.balance > BigInt.zero && roundedBalance == '0.0000'
                              ? '<0.0001'
                              : roundedBalance,
                          monoStyle(fontSize: 18.4),
                        ),
                        if (h.valueUsd != null)
                          _tokenBalanceText(
                            '\$${h.valueUsd!.toStringAsFixed(2)}',
                            monoStyle(
                              fontSize: 13.2,
                              color: TibaneColors.textMuted,
                            ),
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
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          backgroundColor: TibaneColors.black,
          appBar: AppBar(title: Text(l10n.swapButton)),
          body: SwapScreen(
            initialInputMint: inputMint ?? wsolMint,
            initialOutputMint: outputMint ?? chiefPussyMint,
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

  const _PortfolioPerformanceLine({required this.performance});

  @override
  Widget build(BuildContext context) {
    final positive = performance.amountUsd >= 0;
    final color = positive ? TibaneColors.success : TibaneColors.error;
    final percent = _signedNumber(performance.percent, suffix: '%');
    final amount = NumberFormat.currency(
      locale: 'en_US',
      symbol: r'$',
      decimalDigits: 2,
    ).format(performance.amountUsd.abs());
    final signedAmount = '${positive ? '+' : '-'}$amount';

    return Semantics(
      label: context.l10n.dashboardPnl24hSemantics(percent, signedAmount),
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
                    textStyle: monoStyle(fontSize: 12, color: color),
                    fontWeight: FontWeight.w700,
                  ).copyWith(fontFamilyFallback: cjkFallback),
                ),
              ),
              const SizedBox(width: 7),
              Text(
                percent,
                style: monoStyle(
                  fontSize: 11,
                  color: color,
                ).copyWith(fontWeight: FontWeight.w800),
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
