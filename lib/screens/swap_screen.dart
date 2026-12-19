import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:libwallet/libwallet.dart' as lw;
import 'package:libwallet/libwallet.dart' show SwapTokenRef;
import 'package:provider/provider.dart';

import '../constants/solana_constants.dart';
import '../services/balances_store.dart';
import '../services/jupiter_service.dart';
import '../services/rpc_service.dart';
import '../services/swap_receipt_journal.dart';
import '../services/tx_confirmation.dart';
import '../services/uk_compliance_service.dart';
import '../services/wallet/asset_network.dart';
import '../services/wallet/libwallet_backend.dart' show TokenSearchResult;
import '../services/wallet/send_asset.dart' show mintFromAssetKey;
import '../services/wallet/swap_asset.dart';
import '../services/wallet_service.dart';
import '../theme/tibane_theme.dart';
import '../widgets/gradient_button.dart';
import '../widgets/network_logos.dart';
import '../widgets/tibane_card.dart';
import '../widgets/token_icon.dart';
import '../widgets/token_picker_tile.dart';
import '../widgets/token_search.dart';
import '../widgets/tx_success.dart';
import 'wallet/widgets/authorize_and_sign.dart';
import 'wallet/widgets/swap_receipt_card.dart';
import '../utils/amount.dart';
import '../utils/asset_display.dart';
import '../utils/log.dart';
import '../utils/wallet_error.dart';
import '../widgets/wallet_error_display.dart';
import '../l10n/l10n.dart';
import '../utils/context_extensions.dart';

class SwapScreen extends StatefulWidget {
  /// Optional input mint to pre-select once holdings finish loading. Pass
  /// the wSOL mint (`So11…1112`) to default to SOL. When null, the user
  /// must pick from holdings.
  final String? initialInputMint;

  /// Optional output mint. Defaults to ChiefPussy when null (Tibane's
  /// default destination on the home screen Swap action).
  final String? initialOutputMint;

  /// Optional output-token metadata supplied by the caller so the picker
  /// can show the right symbol / name / image without making the user
  /// re-pick. Used by the staking detail screen which knows the pool's
  /// token already.
  final String? initialOutputSymbol;
  final String? initialOutputName;
  final String? initialOutputImageUrl;
  final int? initialOutputDecimals;

  /// Optional data source for previews and isolated widget tests.
  final JupiterService? jupiter;

  const SwapScreen({
    super.key,
    this.initialInputMint,
    this.initialOutputMint,
    this.initialOutputSymbol,
    this.initialOutputName,
    this.initialOutputImageUrl,
    this.initialOutputDecimals,
    this.jupiter,
  });

  @override
  State<SwapScreen> createState() => _SwapScreenState();
}

class _SwapScreenState extends State<SwapScreen> with TxConfirmationRefresh {
  static const _tokenPanelPadding = EdgeInsets.symmetric(
    horizontal: 16,
    vertical: 8,
  );
  static const _selectedTokenIconSize = 34.56;
  static const _selectedTokenStyle = TextStyle(
    fontSize: 18.48,
    fontWeight: FontWeight.w600,
  );
  static const _balanceFontSize = 12.65;
  static const _amountFontSize = 18.7;
  static const _amountUsdFontSize = 14.4;
  static const _amountVerticalPadding = 6.0;

  late final _jupiter = widget.jupiter ?? JupiterService();
  final _amountController = TextEditingController();
  final _amountFocus = FocusNode();
  WalletService? _wallet;

  // Holdings (input tokens)
  List<TokenHolding> _holdings = [];
  bool _loadingHoldings = false;

  bool _sameMint(String a, String? b) =>
      _isSolana ? a == b : a.toLowerCase() == b?.toLowerCase();

  TokenHolding? _holdingFor(String? mint) =>
      _holdings.where((h) => _sameMint(h.mint, mint)).firstOrNull;

  TokenHolding _withoutBalance(TokenHolding holding) => TokenHolding(
    mint: holding.mint,
    symbol: holding.symbol,
    name: holding.name,
    imageUrl: holding.imageUrl,
    balance: BigInt.zero,
    decimals: holding.decimals,
    uiBalance: 0,
    priceUsd: holding.priceUsd,
  );

  // Selected input/output
  TokenHolding? _selectedInput;
  _SwapToken? _selectedOutput;

  // Wallet holding for the selected output token (balance + price), when the
  // user holds it. Populated by [_loadHoldings] from the full holdings list so
  // the To section can mirror the From section's balance + USD readout. Null
  // when no output is selected or the user holds none of it.
  TokenHolding? _outputHolding;

  // Quote — one of these is non-null when a quote is ready
  SwapQuote? _jupiterQuote; // MWA path
  lw.SwapQuote? _lwQuote; // in-app path
  bool _lwQuoteUsesTokenMax = false;
  bool _hasQuote = false;
  double? _quoteOutUi;
  bool _loadingQuote = false;
  String? _quoteError;
  Timer? _quoteDebounce;

  // Swap execution
  bool _swapping = false;
  bool _reviewingSwap = false;
  String? _error;
  // Public support report for a libwallet security refusal (has the address).
  String? _errorReport;

  // Output token metadata cache (for decimals)
  int _outputDecimals = 9;
  String? _outputImageUrl;

  bool _walletWasConnected = false;

  // Slippage tolerance (basis points) passed to swap.quotes(). Default 1%.
  // A too-tight tolerance reverts thin-route Solana swaps on-chain with
  // `custom program error: 0xb` (min-output check) — see libwallet 0.4.72.
  // The user can raise it for illiquid pairs via the slippage selector.
  int _slippageBps = 100;
  static const _slippagePresets = <int>[50, 100, 300];
  static const _quoteTimeout = Duration(seconds: 15);
  static const _tokenMaxQuoteTimeout = Duration(seconds: 6);

  // The displayed holding is the full balance. Cache the backend's spendable
  // maximum separately: it accounts for fees and output-account rent.
  BigInt? _maxSpendableRaw;
  String? _maxSpendableForPair;
  bool _loadingMax = false;
  ({int percent, String text, String? maxPair})? _amountPreset;
  int _amountRequest = 0;
  int _quoteRequest = 0;
  int _holdingsRequest = 0;
  String? _lastAccountContext;
  String get _accountContext =>
      '${_wallet?.kind}:${_wallet?.currentAccount?.id}:'
      '${_wallet?.publicKey}:${_wallet?.libwallet.currentNetwork?.id}';

  String get _swapPairKey =>
      '${_wallet?.publicKey}:${_wallet?.libwallet.currentNetwork?.id}:'
      '${_selectedInput?.mint}:${_selectedOutput?.mint}:$_slippageBps';

  // Swap availability on the active network (per libwallet's policy).
  lw.SwapAvailability? _swapAvailability;
  bool _checkingAvailability = false;
  int _availabilityRequest = 0;
  String? _availabilityForNetwork;
  bool _switchingNetwork = false;
  String? _lastCheckedNetworkId;

  bool _quoteDetailsExpanded = false;
  Set<String> _verifiedMints = const {};

  Future<void> _loadVerifiedMints() async {
    final backend = _wallet?.libwallet;
    if (backend == null) return;
    final scope = _accountContext;
    final mints = await backend.verifiedCuratedTokenAddresses();
    if (mounted && scope == _accountContext) {
      setState(() => _verifiedMints = mints);
    }
  }

  bool _isVerifiedMint(String mint) => _isSolana
      ? _verifiedMints.contains(mint)
      : _verifiedMints.any(
          (address) => address.toLowerCase() == mint.toLowerCase(),
        );

  Widget _selectedTokenLabel(String symbol, String mint) => Row(
    children: [
      Flexible(
        child: Text(
          symbol,
          style: _selectedTokenStyle,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      if (_isVerifiedMint(mint)) ...[
        const SizedBox(width: 4),
        const VerifiedTokenBadge(),
      ],
    ],
  );

  @override
  void initState() {
    super.initState();
    _amountController.addListener(_onAmountChanged);

    final wallet = context.read<WalletService>();
    final isSolanaNet =
        (wallet.libwallet.currentNetwork?.type ?? lw.NetworkType.solana) ==
        lw.NetworkType.solana;

    // Default output: ChiefPussy on Solana (Tibane's featured token, and only
    // valid there — it's an SPL token). On other chains leave the output unset
    // so the user picks from that chain's discovered tokens; a Solana mint
    // default would be invalid off-Solana. A caller-provided initialOutputMint
    // always wins (it carries the right chain's token + metadata).
    //
    // When a caller passes a mint without its symbol / name (e.g. the dashboard
    // tap-to-swap shortcut), fall back to the curated commonTokens entry so the
    // TO field doesn't render icon-only / blank (which the flip button would
    // then leak into the FROM row).
    final initOutMint =
        widget.initialOutputMint ?? (isSolanaNet ? chiefPussyMint : null);
    if (initOutMint != null) {
      final fallback = commonTokens.firstWhere(
        (t) => t.mint == initOutMint,
        orElse: () => const CommonToken(mint: '', symbol: '', name: ''),
      );
      _selectedOutput = _SwapToken(
        mint: initOutMint,
        symbol: widget.initialOutputSymbol ?? fallback.symbol,
        name: widget.initialOutputName ?? fallback.name,
        imageUrl: widget.initialOutputImageUrl ?? fallback.imageUrl,
      );
      _outputDecimals =
          widget.initialOutputDecimals ?? (initOutMint == wsolMint ? 9 : 6);
      _outputImageUrl = widget.initialOutputImageUrl ?? fallback.imageUrl;
    }

    _wallet = wallet;
    wallet.addListener(_onWalletChanged);
    // Reload holdings whenever the chain state changes — covers swaps
    // from other surfaces, sends, and libwallet's 60s background poller.
    // Without this the From-section balance and token picker values keep
    // showing the pre-swap numbers until the user navigates away and back.
    wallet.libwallet.balanceTick.addListener(_onBalanceTick);
    wallet.swapCommittedTick.addListener(_onBalanceTick);
    _lastAccountContext = _accountContext;
    unawaited(_loadVerifiedMints());
    if (wallet.isConnected) {
      _walletWasConnected = true;
      _loadHoldings();
    }
    _checkAvailability();
  }

  void _onBalanceTick() {
    if (!mounted) return;
    final wallet = _wallet;
    if (wallet == null || !wallet.isConnected) return;
    _loadHoldings();
  }

  /// Network family of the current account; Solana-first when unresolved.
  lw.NetworkType get _netType =>
      _wallet?.libwallet.currentNetwork?.type ?? lw.NetworkType.solana;

  bool get _isSolana => _netType == lw.NetworkType.solana;

  /// The mint the swap UI uses for this chain's native asset (Solana wSOL,
  /// else the 'NATIVE' sentinel).
  String get _nativeMint => nativeSwapMint(_netType);

  void _onWalletChanged() {
    final wallet = context.read<WalletService>();
    final changed = _lastAccountContext != _accountContext;
    if (changed) {
      _lastAccountContext = _accountContext;
      _quoteDebounce?.cancel();
      _quoteRequest++;
      _amountRequest++;
      _holdingsRequest++;
      setState(() {
        _holdings = [];
        _verifiedMints = const {};
        _selectedInput = null;
        _outputHolding = null;
        _jupiterQuote = null;
        _lwQuote = null;
        _hasQuote = false;
        _quoteOutUi = null;
        _quoteError = null;
        _error = null;
        _errorReport = null;
        _loadingQuote = false;
        _loadingMax = false;
        _maxSpendableRaw = null;
        _maxSpendableForPair = null;
        _amountController.clear();
      });
      if (wallet.isConnected) _loadHoldings();
      unawaited(_loadVerifiedMints());
    }
    // Re-check swap availability whenever the active network changes.
    final netId = wallet.libwallet.currentNetwork?.id;
    if (netId != _lastCheckedNetworkId) {
      _checkAvailability();
    }
    if (wallet.isConnected && !_walletWasConnected) {
      _walletWasConnected = true;
      _loadHoldings();
    } else if (!wallet.isConnected && _walletWasConnected) {
      _walletWasConnected = false;
      setState(() {
        _holdings = [];
        _selectedInput = null;
        _outputHolding = null;
        _jupiterQuote = null;
        _lwQuote = null;
        _hasQuote = false;
        _quoteOutUi = null;
        _quoteError = null;
        _error = null;
        _errorReport = null;
        _amountController.clear();
      });
    }
  }

  @override
  void dispose() {
    _wallet?.removeListener(_onWalletChanged);
    _wallet?.libwallet.balanceTick.removeListener(_onBalanceTick);
    _wallet?.swapCommittedTick.removeListener(_onBalanceTick);
    _amountFocus.dispose();
    _amountController.dispose();
    _quoteDebounce?.cancel();
    if (widget.jupiter == null) _jupiter.dispose();
    super.dispose();
  }

  void _onAmountChanged() {
    _amountRequest++;
    _quoteRequest++;
    _quoteDebounce?.cancel();
    setState(() {
      if (_amountPreset?.text != _amountController.text) _amountPreset = null;
      _loadingMax = false;
      _loadingQuote = false;
      _jupiterQuote = null;
      _lwQuote = null;
      _hasQuote = false;
      _quoteOutUi = null;
      _quoteError = null;
    });
    if (_amountController.text.isNotEmpty &&
        _selectedInput != null &&
        _selectedOutput != null) {
      _quoteDebounce = Timer(const Duration(milliseconds: 500), _fetchQuote);
    }
  }

  /// Ask libwallet whether swap is currently routable on the active
  /// network. The result drives a banner that replaces the swap form
  /// when the answer is no.
  Future<void> _checkAvailability() async {
    final wallet = context.read<WalletService>();
    final network = wallet.libwallet.currentNetwork?.id;
    if (_checkingAvailability && _availabilityForNetwork == network) return;
    final request = ++_availabilityRequest;
    _availabilityForNetwork = network;
    setState(() => _checkingAvailability = true);
    try {
      final client = await wallet.libwallet.ensureClient();
      await wallet.libwallet.refreshCurrentNetwork();
      if (!mounted || request != _availabilityRequest) return;
      final resolvedNetwork = wallet.libwallet.currentNetwork?.id;
      _availabilityForNetwork = resolvedNetwork;
      final avail = await client.swap.availability();
      if (!mounted || request != _availabilityRequest) return;
      if (resolvedNetwork != wallet.libwallet.currentNetwork?.id) {
        setState(() => _checkingAvailability = false);
        _checkAvailability();
        return;
      }
      setState(() {
        _swapAvailability = avail;
        _lastCheckedNetworkId = wallet.libwallet.currentNetwork?.id;
        _checkingAvailability = false;
      });
    } catch (e) {
      if (!mounted || request != _availabilityRequest) return;
      setState(() => _checkingAvailability = false);
      debugPrint('swap.availability failed: $e');
    }
  }

  /// One-tap recovery for the "swap unavailable" banner: ask libwallet
  /// to flip the current network back to Solana mainnet. Resets the
  /// swap form so we re-fetch holdings on the new chain.
  Future<void> _switchToSolana() async {
    if (_switchingNetwork) return;
    setState(() => _switchingNetwork = true);
    final wallet = context.read<WalletService>();
    try {
      final client = await wallet.libwallet.ensureClient();
      final nets = await client.networks.list();
      lw.Network? pick;
      for (final n in nets) {
        if (n.type == lw.NetworkType.solana && !n.testNet) {
          pick = n;
          break;
        }
      }
      if (pick == null) {
        if (!mounted) return;
        setState(() => _switchingNetwork = false);
        context.showSnackBar(
          SnackBar(content: Text(context.l10n.swapNoSolanaMainnet)),
        );
        return;
      }
      final ok = await wallet.libwallet.setCurrentNetwork(pick.id);
      if (!mounted) return;
      setState(() {
        _switchingNetwork = false;
        _holdings = const [];
        _selectedInput = null;
        _amountController.clear();
        _hasQuote = false;
        _lwQuote = null;
        _jupiterQuote = null;
        _quoteOutUi = null;
        _quoteError = null;
      });
      if (ok) {
        await _checkAvailability();
        if (mounted && wallet.isConnected) await _loadHoldings();
      }
    } catch (e) {
      logError('[swap._switchToSolana] error: $e');
      if (!mounted) return;
      setState(() => _switchingNetwork = false);
      showWalletError(context, e);
    }
  }

  Widget _buildUnavailableBanner() {
    final l10n = context.l10n;
    final a = _swapAvailability!;
    final wallet = context.read<WalletService>();
    final netName = wallet.libwallet.currentNetwork?.name ?? 'this network';
    return TibaneCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.warning_amber_rounded,
                color: context.tibaneColors.warning,
                size: 22,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  l10n.swapUnavailableOnNetwork(netName),
                  style: TextStyle(
                    color: context.tibaneColors.text,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            _availabilityMessage(a, l10n),
            style: TextStyle(
              color: context.tibaneColors.textMuted,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: _switchingNetwork ? null : _switchToSolana,
            style: FilledButton.styleFrom(
              backgroundColor: context.tibaneColors.orange,
              foregroundColor: TibaneColors.black,
              padding: const EdgeInsets.symmetric(vertical: 12),
            ),
            icon: const Icon(Icons.flash_on, size: 18),
            label: Text(
              _switchingNetwork ? l10n.swapSwitching : l10n.swapSwitchToSolana,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  String _availabilityMessage(lw.SwapAvailability a, AppLocalizations l10n) {
    switch (a.reason) {
      case 'unsupported_chain':
        return l10n.swapUnavailableUnsupportedChain;
      case 'missing_api_key':
        return l10n.walletErrorSwapsTemporarilyUnavailable;
      default:
        return l10n.swapUnavailableDefault;
    }
  }

  Future<void> _loadHoldings() async {
    final wallet = context.read<WalletService>();
    if (!wallet.isConnected) return;
    final accountContext = _accountContext;
    final request = ++_holdingsRequest;
    bool isCurrent() =>
        mounted &&
        request == _holdingsRequest &&
        accountContext == _accountContext;

    // The default output (ChiefPussy) is a Solana token — invalid on other
    // chains. Clear it on non-Solana (unless the caller specified an output)
    // so the user picks a token valid for this chain.
    if (!_isSolana &&
        widget.initialOutputMint == null &&
        _selectedOutput?.mint == chiefPussyMint) {
      _selectedOutput = null;
      _outputImageUrl = null;
    }

    setState(() {
      _loadingHoldings = true;
      _error = null;
      _errorReport = null;
    });

    try {
      // Keep both sides in the snapshot. The input picker filters the output
      // locally; an unowned token can still stay selected after inversion.
      final all = _isSolana
          ? await _jupiter.fetchHoldings(
              wallet.publicKey!,
              reserveSolForFees: false,
            )
          : await _holdingsFromLibwallet(wallet);
      if (!isCurrent()) return;
      setState(() {
        _holdings = all;
        _outputHolding = _holdingFor(_selectedOutput?.mint);
        _loadingHoldings = false;
        final input = _selectedInput;
        if (input != null && !_sameMint(input.mint, _selectedOutput?.mint)) {
          _selectedInput = _holdingFor(input.mint) ?? _withoutBalance(input);
        } else {
          final initial = _holdingFor(widget.initialInputMint);
          final native = _holdingFor(_nativeMint);
          _selectedInput = [initial, native]
              .whereType<TokenHolding>()
              .where((h) => !_sameMint(h.mint, _selectedOutput?.mint))
              .firstOrNull;
        }
      });
    } catch (e) {
      logError('[swap._loadHoldings] error: $e');
      if (!isCurrent()) return;
      setState(() {
        _error = walletErrorMessageForContext(context, e);
        _loadingHoldings = false;
      });
    }
  }

  /// Non-Solana holdings from libwallet, with the mainnet ETH amount corrected
  /// by the same RPC snapshot used on the wallet dashboard.
  Future<List<TokenHolding>> _holdingsFromLibwallet(
    WalletService wallet,
  ) async {
    final net = wallet.libwallet.currentNetwork;
    final isEthereumMainnet =
        wallet.kind == WalletKind.inapp &&
        net?.type == lw.NetworkType.evm &&
        net?.chainId == '1';
    if (isEthereumMainnet) await wallet.refreshBalances();
    final assets = isEthereumMainnet
        ? wallet.assets
        : await wallet.libwallet.getAssets();
    final ethWei = isEthereumMainnet ? wallet.ethBalanceWei : null;
    final out = <TokenHolding>[];
    var hasNative = false;
    for (final a in assets) {
      if (net != null && !assetBelongsToNetwork(a, net)) continue;
      final mint = a.isNative ? evmNativeSwapMint : mintFromAssetKey(a.key);
      if (mint.isEmpty) continue;
      if (a.isNative) hasNative = true;
      final balance = a.isNative && ethWei != null ? ethWei : a.amount.value;
      final uiBalance = a.isNative && ethWei != null
          ? ethWei.toDouble() / 1e18
          : a.amount.toDouble();
      final assetUiBalance = a.amount.toDouble();
      final assetFiat = a.fiatAmount?.toDouble();
      final libwalletPriceUsd =
          a.fiatQuote?.price ??
          (assetUiBalance > 0 && assetFiat != null
              ? assetFiat / assetUiBalance
              : null);
      final nativePriceUsd = libwalletPriceUsd != null && libwalletPriceUsd > 0
          ? libwalletPriceUsd
          : (a.isNative && isEthereumMainnet ? wallet.ethPriceUsd : null);
      out.add(
        TokenHolding(
          mint: mint,
          symbol: a.symbol.isNotEmpty ? a.symbol : a.name,
          name: a.name,
          balance: balance,
          decimals: a.isNative && ethWei != null ? 18 : a.amount.exp,
          uiBalance: uiBalance,
          valueUsd: a.isNative && ethWei != null
              ? (nativePriceUsd == null ? null : uiBalance * nativePriceUsd)
              : a.fiatAmount?.toDouble(),
        ),
      );
    }
    if (!hasNative && ethWei != null) {
      out.insert(
        0,
        TokenHolding(
          mint: evmNativeSwapMint,
          symbol: 'ETH',
          name: net?.name ?? 'Ethereum',
          balance: ethWei,
          decimals: 18,
          uiBalance: ethWei.toDouble() / 1e18,
          valueUsd: wallet.ethPriceUsd == null
              ? null
              : ethWei.toDouble() / 1e18 * wallet.ethPriceUsd!,
        ),
      );
    }
    return out;
  }

  Future<void> _fetchQuote() async {
    if (_selectedInput == null || _selectedOutput == null) return;
    // Accept both period and comma as the decimal separator — the iOS
    // numeric keyboard adapts to the device locale, so European users
    // get a comma key and Dart's parser would otherwise reject it.
    final amountStr = normalizeDecimal(_amountController.text);
    if (amountStr.isEmpty) return;

    final rawAmount = parseTokenAmount(amountStr, _selectedInput!.decimals);
    if (rawAmount == null || rawAmount <= BigInt.zero) return;
    // Prefer the backend's fee/rent-adjusted limit when available; otherwise
    // check the full balance here and let quoting enforce spendability.
    final hasSpendableMax =
        _maxSpendableRaw != null && _maxSpendableForPair == _swapPairKey;
    var ceiling = hasSpendableMax ? _maxSpendableRaw! : _selectedInput!.balance;
    if (ceiling > _selectedInput!.balance) ceiling = _selectedInput!.balance;
    if (rawAmount > ceiling) {
      debugPrint(
        '[swap.validate] EXCEEDS raw=$rawAmount ceiling=$ceiling '
        'uiBalance=${_selectedInput!.uiBalance} '
        'maxSpendableRaw=$_maxSpendableRaw '
        'symbol=${_selectedInput!.symbol} dec=${_selectedInput!.decimals}',
      );
      final l10n = context.l10n;
      setState(
        () => _quoteError = hasSpendableMax
            ? l10n.swapExceedsSpendableMax
            : l10n.swapExceedsBalance,
      );
      return;
    }

    final wallet = context.read<WalletService>();
    if (!wallet.isConnected) return;
    final request = ++_quoteRequest;

    setState(() {
      _loadingQuote = true;
      _quoteError = null;
      _hasQuote = false;
      _lwQuote = null;
      _jupiterQuote = null;
      _quoteOutUi = null;
    });

    try {
      if (wallet.kind == WalletKind.inapp) {
        await _fetchQuoteLibwallet(wallet, rawAmount, request);
      } else {
        await _fetchQuoteJupiter(wallet, rawAmount, request);
      }
    } catch (e) {
      logError('[swap._fetchQuote] error: $e');
      if (!mounted || request != _quoteRequest) return;
      setState(() {
        _quoteError = e is TimeoutException
            ? context.l10n.walletErrorSwapQuoteUnavailable
            : walletErrorMessageForContext(context, e);
        _loadingQuote = false;
      });
    }
  }

  Future<void> _fetchQuoteJupiter(
    WalletService wallet,
    BigInt rawAmount,
    int request,
  ) async {
    final quote = await _jupiter
        .fetchQuote(
          inputMint: _selectedInput!.mint,
          outputMint: _selectedOutput!.mint,
          amount: rawAmount,
          taker: wallet.publicKey!,
          outputDecimals: _outputDecimals,
        )
        .timeout(_quoteTimeout);
    if (!mounted || request != _quoteRequest) return;
    setState(() {
      _jupiterQuote = quote;
      _lwQuote = null;
      _hasQuote = true;
      _quoteOutUi = quote.outAmountUi;
      _loadingQuote = false;
    });
  }

  Future<void> _fetchQuoteLibwallet(
    WalletService wallet,
    BigInt rawAmount,
    int request,
  ) async {
    final input = _selectedInput!;
    final inputMint = input.mint;
    final outputMint = _selectedOutput!.mint;
    final tokenMax = _isSolanaTokenMax(rawAmount);
    final tokenIn = SwapTokenRef(
      address: swapTokenAddress(inputMint, nativeMint: _nativeMint),
      decimals: input.decimals,
    );
    final tokenOut = SwapTokenRef(
      address: swapTokenAddress(outputMint, nativeMint: _nativeMint),
      decimals: _outputDecimals,
    );
    final from = wallet.libwallet.accountId ?? wallet.publicKey;
    final network = wallet.libwallet.currentNetwork?.id;
    final slippage = _slippageBps;
    final client = await wallet.libwallet.ensureClient().timeout(_quoteTimeout);
    bool isCurrent() => mounted && request == _quoteRequest;
    if (!isCurrent()) return;

    Future<lw.SwapQuote> bestQuote(String amount, Duration timeout) async {
      final attempts = await client.swap
          .quotes(
            tokenIn: tokenIn,
            tokenOut: tokenOut,
            amountIn: amount,
            from: from,
            network: network,
            slippageBps: slippage,
          )
          .timeout(timeout);
      lw.SwapQuote? best;
      lw.SwapError? failure;
      for (final attempt in attempts) {
        final quote = attempt.quote;
        if (quote == null) {
          failure ??= attempt.error;
          continue;
        }
        if (!quote.isExecutable) {
          failure ??= lw.SwapError(
            code: quote.status,
            message: quote.statusMessage,
          );
          continue;
        }
        if (tokenMax &&
            parseTokenAmount(quote.amountIn.toString(), input.decimals) !=
                rawAmount) {
          failure ??= const lw.SwapError(
            code: 'balance_changed',
            message: 'The quote did not match the selected amount',
          );
          continue;
        }
        if (best == null ||
            quote.amountOut.toDouble() > best.amountOut.toDouble()) {
          best = quote;
        }
      }
      return best ??
          (throw failure ??
              const lw.SwapError(
                code: 'no_route',
                message: 'No quote available',
              ));
    }

    var usedTokenMax = false;
    late final lw.SwapQuote quote;
    try {
      quote = await bestQuote(rawAmount.toString(), _quoteTimeout);
    } catch (_) {
      if (!tokenMax) rethrow;
      if (!isCurrent()) return;
      // Only ask the SDK to resolve MAX when the exact balance cannot be quoted.
      // The SDK only guarantees account closing for symbolic MAX quotes.
      quote = await bestQuote('MAX', _tokenMaxQuoteTimeout);
      usedTokenMax = true;
    }
    if (!isCurrent()) return;
    setState(() {
      _lwQuote = quote;
      _lwQuoteUsesTokenMax = usedTokenMax;
      _jupiterQuote = null;
      _hasQuote = true;
      _quoteOutUi = quote.amountOut.toDouble();
      _loadingQuote = false;
    });
  }

  bool _isSolanaTokenMax(BigInt rawAmount) =>
      _isSolana &&
      _selectedInput?.mint != _nativeMint &&
      _selectedInput?.mint != wsolMint &&
      _selectedInput?.balance == rawAmount &&
      _amountPreset?.percent == 100 &&
      _amountPreset?.text == _amountController.text &&
      _amountPreset?.maxPair == _swapPairKey;

  Future<void> _setPercent(int percent) async {
    final input = _selectedInput;
    if (input == null) return;
    _amountFocus.unfocus();
    final request = ++_amountRequest;
    final pair = _swapPairKey;
    final output = _selectedOutput;
    final wallet = context.read<WalletService>();
    bool isCurrent() =>
        mounted && request == _amountRequest && pair == _swapPairKey;
    var raw = input.balance * BigInt.from(percent) ~/ BigInt.from(100);
    lw.SwapQuote? maxQuote;
    // Token fees are paid in the native currency, not subtracted from tokens.
    // Filling MAX must not depend on a second balance scan or a swap route.
    if (percent == 100 && input.mint == _nativeMint && output != null) {
      _quoteDebounce?.cancel();
      _quoteRequest++;
      setState(() {
        _loadingMax = true;
        _loadingQuote = false;
        _quoteError = null;
        _error = null;
        _errorReport = null;
        _hasQuote = false;
        _lwQuote = null;
        _jupiterQuote = null;
        _quoteOutUi = null;
      });
      try {
        final client = await wallet.libwallet.ensureClient().timeout(
          _quoteTimeout,
        );
        if (!isCurrent()) return;
        final quote = await client.swap
            .maxSpendable(
              tokenIn: SwapTokenRef(
                address: swapTokenAddress(input.mint, nativeMint: _nativeMint),
                decimals: input.decimals,
                symbol: input.symbol,
              ),
              tokenOut: SwapTokenRef(
                address: swapTokenAddress(output.mint, nativeMint: _nativeMint),
                decimals: _outputDecimals,
                symbol: output.symbol,
              ),
              from: wallet.kind == WalletKind.inapp
                  ? wallet.libwallet.accountId ?? wallet.publicKey
                  : wallet.publicKey,
              network: wallet.libwallet.currentNetwork?.id,
              slippageBps: _slippageBps,
            )
            .timeout(_quoteTimeout);
        if (!isCurrent()) return;
        if (!quote.isExecutable && quote.status != 'no_route') {
          setState(
            () => _quoteError = walletErrorMessageForContext(
              context,
              lw.SwapError(code: quote.status, message: quote.statusMessage),
            ),
          );
          return;
        }
        final quoteRaw = quote.amountIn.isMax
            ? null
            : parseTokenAmount(quote.amountIn.toString(), input.decimals);
        if (quoteRaw == null || quoteRaw <= BigInt.zero) {
          setState(
            () => _quoteError = walletErrorMessageForContext(
              context,
              lw.SwapError(code: quote.status, message: quote.statusMessage),
            ),
          );
          return;
        }
        raw = quoteRaw < input.balance ? quoteRaw : input.balance;
        if (raw <= BigInt.zero) {
          setState(() => _quoteError = context.l10n.swapMaxAmountUnavailable);
          return;
        }
        _maxSpendableRaw = raw;
        _maxSpendableForPair = pair;
        if (quote.isExecutable &&
            raw == quoteRaw &&
            wallet.kind == WalletKind.inapp) {
          maxQuote = quote;
        }
      } catch (e) {
        if (!isCurrent()) return;
        setState(() => _quoteError = context.l10n.swapMaxAmountUnavailable);
        debugPrint('swap.maxSpendable failed: $e');
        return;
      } finally {
        if (mounted && request == _amountRequest) {
          setState(() => _loadingMax = false);
        }
      }
    } else if (percent == 100 && input.mint == _nativeMint) {
      setState(() => _quoteError = context.l10n.swapMaxAmountUnavailable);
      return;
    }
    if (!isCurrent()) return;
    // Format the official base-unit amount exactly; rounding can exceed MAX.
    final text = formatExactTokenAmount(raw, input.decimals);
    _amountController.text = text;
    setState(() {
      _amountPreset = (
        percent: percent,
        text: text,
        maxPair: percent == 100 ? pair : null,
      );
      if (maxQuote != null) {
        _quoteDebounce?.cancel();
        _lwQuote = maxQuote;
        _lwQuoteUsesTokenMax = false;
        _jupiterQuote = null;
        _hasQuote = true;
        _quoteOutUi = maxQuote.amountOut.toDouble();
        _loadingQuote = false;
      }
    });
    if (percent == 100 &&
        maxQuote == null &&
        _selectedOutput != null &&
        raw > BigInt.zero) {
      _quoteDebounce?.cancel();
      await _fetchQuote();
    }
  }

  Future<void> _executeSwap() async {
    if (_reviewingSwap) return;
    _amountFocus.unfocus();
    setState(() => _reviewingSwap = true);
    try {
      await _reviewAndExecuteSwap();
    } finally {
      if (mounted) setState(() => _reviewingSwap = false);
    }
  }

  Future<void> _reviewAndExecuteSwap() async {
    if (!_hasQuote || _swapping) return;
    final wallet = context.read<WalletService>();
    if (!wallet.isConnected) return;
    final accountContext = _accountContext;
    final pair = _swapPairKey;
    bool isCurrent() =>
        mounted && accountContext == _accountContext && pair == _swapPairKey;

    // Snapshot the trade before clearing state on success so the review +
    // success screens have names, amounts, and logos to display.
    final inputSymbol = _selectedInput?.symbol ?? '';
    final outputSymbol = _selectedOutput?.symbol ?? '';
    final inputAmount = parseAmount(_amountController.text) ?? 0;
    final outputAmount = _quoteOutUi ?? 0;
    final inputMint = _selectedInput?.mint ?? '';
    final outputMint = _selectedOutput?.mint;
    final outputName = _selectedOutput?.name;
    final outputDecimals = _outputDecimals;
    final inputImageUrl = _selectedInput?.imageUrl;
    final outputImageUrl = _outputImageUrl ?? _selectedOutput?.imageUrl;
    final quoteRequest = _quoteRequest;
    final network = wallet.libwallet.currentNetwork;
    final feeText = _networkFeeText(context.l10n, network);
    final reviewedRaw = parseTokenAmount(
      _amountController.text,
      _selectedInput?.decimals ?? 0,
    );
    final closeTokenAccount =
        _lwQuote != null &&
        _lwQuoteUsesTokenMax &&
        reviewedRaw != null &&
        _isSolanaTokenMax(reviewedRaw);

    // Review the trade before asking the user to authorize the signature.
    final approved = await _showSwapReviewSheet(
      feeText: feeText,
      net: network,
      inputSymbol: inputSymbol,
      outputSymbol: outputSymbol,
      inputAmount: inputAmount,
      outputAmount: outputAmount,
      inputMint: inputMint,
      inputImageUrl: inputImageUrl,
      outputMint: outputMint ?? '',
      outputImageUrl: outputImageUrl,
      closeTokenAccount: closeTokenAccount,
    );
    if (approved != true ||
        !mounted ||
        !isCurrent() ||
        !_hasQuote ||
        quoteRequest != _quoteRequest) {
      return;
    }

    final auth = await authorizeBatch(context, transactionReviewed: true);
    if (auth == null) return;
    if (!isCurrent() || !_hasQuote || quoteRequest != _quoteRequest) return;

    final viaOkx = _lwQuote != null;
    final receiptScope = wallet.swapReceiptScope;
    final receiptNetwork = wallet.swapReceiptNetwork;
    final isSolana = wallet.kind != WalletKind.inapp || _isSolana;
    setState(() {
      _swapping = true;
      _error = null;
      _errorReport = null;
    });

    try {
      String hash;
      var orderId = '';
      if (viaOkx) {
        final result = await _executeSwapLibwallet(
          wallet,
          auth,
          closeTokenAccount: closeTokenAccount,
        );
        hash = result.hash;
        orderId = result.orderId;
      } else {
        hash = await _executeSwapJupiter(wallet, auth);
      }
      final submitted = SwapReceipt(
        id: orderId.isEmpty ? hash : orderId,
        hash: hash,
        orderId: orderId,
        isSolana: isSolana,
        usesNativeAsset:
            inputMint == (isSolana ? wsolMint : evmNativeSwapMint) ||
            outputMint == (isSolana ? wsolMint : evmNativeSwapMint),
      );
      final journal = SwapReceiptJournal.instance;
      if (receiptScope != null) {
        await journal.record(receiptScope, submitted).catchError((Object _) {});
      }
      if (!isCurrent()) return;
      final receipt = await checkSwapReceipt(
        submitted,
        network: receiptNetwork,
        orderStatus: wallet.swapOrderStatus,
      );
      if (receiptScope != null &&
          (receipt.hash != hash || receipt.status != submitted.status)) {
        await journal.record(receiptScope, receipt).catchError((Object _) {});
      }
      if (!mounted || !isCurrent()) return;
      _quoteDebounce?.cancel();
      _quoteRequest++;
      setState(() {
        _jupiterQuote = null;
        _lwQuote = null;
        _hasQuote = false;
        _quoteOutUi = null;
        _amountController.clear();
      });
      // Post-swap refresh through the store: refreshes the dashboard's token
      // list + headline now and on the confirmation schedule, plus an adaptive
      // settle loop that keeps reloading until the balance actually moves
      // (covers slow Jupiter/RPC indexing past the fixed re-polls).
      context.read<BalancesStore>().onTxCommitted(
        receipt.hash.isEmpty ? null : receipt.hash,
      );
      void afterConfirmation() {
        if (!mounted || accountContext != _accountContext) return;
        refreshAfterTx(_loadHoldings);
        // Register outputs that are new to the portfolio before reloading it.
        if (outputMint != null && outputMint != wsolMint) {
          unawaited(
            wallet.libwallet
                .ensureTokenTracked(
                  mint: outputMint,
                  name: outputName,
                  symbol: outputSymbol,
                  decimals: outputDecimals,
                )
                .then((added) {
                  if (added && mounted && accountContext == _accountContext) {
                    wallet.notifyTxCommitted();
                  }
                }),
          );
        }
      }

      if (receipt.status == SolanaSignatureStatus.confirmed) {
        afterConfirmation();
      }
      _pushSwapReceipt(
        receipt: receipt,
        scope: receiptScope,
        network: receiptNetwork,
        onConfirmed: afterConfirmation,
        inputSymbol: inputSymbol,
        outputSymbol: outputSymbol,
        inputAmount: inputAmount,
        outputAmount: outputAmount,
        inputMint: inputMint,
        inputImageUrl: inputImageUrl,
        outputMint: outputMint ?? '',
        outputImageUrl: outputImageUrl,
      );
    } catch (e) {
      logError('[swap._executeSwap] error: $e');
      if (!mounted) return;
      setState(() {
        _error = walletErrorMessageForContext(context, e);
        _errorReport = WalletError.isSecurityRefusal(e)
            ? (e as lw.LibwalletException).supportReport
            : null;
      });
    } finally {
      if (mounted) {
        setState(() => _swapping = false);
      }
    }
  }

  /// Pre-authorization review of the swap: the two tokens + amounts and the
  /// network, mirroring the send review sheet. Returns true when confirmed.
  Future<bool?> _showSwapReviewSheet({
    required String feeText,
    required lw.Network? net,
    required bool closeTokenAccount,
    required String inputSymbol,
    required String outputSymbol,
    required double inputAmount,
    required double outputAmount,
    required String inputMint,
    required String? inputImageUrl,
    required String outputMint,
    required String? outputImageUrl,
  }) {
    return showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.tibaneColors.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => _SwapReviewSheet(
        feeText: feeText,
        closeTokenAccount: closeTokenAccount,
        inputSymbol: inputSymbol,
        outputSymbol: outputSymbol,
        inputAmount: inputAmount,
        outputAmount: outputAmount,
        inputMint: inputMint,
        inputImageUrl: inputImageUrl,
        outputMint: outputMint,
        outputImageUrl: outputImageUrl,
        net: net,
      ),
    );
  }

  void _pushSwapReceipt({
    required SwapReceipt receipt,
    required String? scope,
    required lw.Network? network,
    required VoidCallback onConfirmed,
    required String inputSymbol,
    required String outputSymbol,
    required double inputAmount,
    required double outputAmount,
    required String inputMint,
    required String? inputImageUrl,
    required String outputMint,
    required String? outputImageUrl,
  }) {
    if (!mounted) return;
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => SwapReceiptScreen(
            receipt: receipt,
            scope: scope,
            onConfirmed: onConfirmed,
            inputSymbol: inputSymbol,
            outputSymbol: outputSymbol,
            inputAmount: inputAmount,
            outputAmount: outputAmount,
            inputMint: inputMint,
            inputImageUrl: inputImageUrl,
            outputMint: outputMint,
            outputImageUrl: outputImageUrl,
            net: network,
          ),
        ),
      ),
    );
  }

  Future<String> _executeSwapJupiter(
    WalletService wallet,
    BatchAuth auth,
  ) async {
    final q = _jupiterQuote!;
    final txBytes = base64Decode(q.transaction);
    final signedBytes = await signOne(
      wallet,
      Uint8List.fromList(txBytes),
      auth.keys,
    );
    if (signedBytes == null) {
      throw Exception('Transaction signing was rejected');
    }
    final signedBase64 = base64Encode(signedBytes);
    return _jupiter.executeSwap(
      signedTransactionBase64: signedBase64,
      requestId: q.requestId,
    );
  }

  Future<void> _copyErrorReport() async {
    final report = _errorReport;
    if (report == null) return;
    await Clipboard.setData(ClipboardData(text: report));
    if (!mounted) return;
    context.showSnackBar(
      SnackBar(content: Text(context.l10n.swapCopyReportDone)),
    );
  }

  Future<lw.SwapResult> _executeSwapLibwallet(
    WalletService wallet,
    BatchAuth auth, {
    required bool closeTokenAccount,
  }) async {
    final q = _lwQuote!;
    final client = await wallet.libwallet.ensureClient();
    // In-app swaps always authorize via the sign sheet, so the batch keys are
    // collected up front by authorizeBatch.
    final keys = auth.keys!;
    debugPrint(
      '[swap.exec] execute quoteId=${q.quoteId} '
      'provider=${q.provider} net=${wallet.libwallet.currentNetwork?.id} '
      'in=${q.amountIn} out=${q.amountOut} keys=${keys.length}',
    );
    final result = await client.swap.execute(
      quoteId: q.quoteId,
      keys: keys,
      closeTokenAccount: closeTokenAccount,
    );
    debugPrint(
      '[swap.exec] RESULT hash=${result.hash} orderId=${result.orderId} '
      'provider=${result.provider} chain=${result.chain} url=${result.url} '
      'closeAccount=${result.closeAccount?.status} '
      '${result.closeAccount?.reason ?? ''}',
    );
    return result;
  }

  void _selectInput(TokenHolding holding) {
    setState(() {
      _selectedInput = holding;
      _jupiterQuote = null;
      _lwQuote = null;
      _hasQuote = false;
      _quoteOutUi = null;
      _quoteError = null;
      _amountController.clear();
    });
  }

  void _flipTokens() {
    final oldInput = _selectedInput;
    final oldOutput = _selectedOutput;
    if (oldInput == null || oldOutput == null) return;
    final oldOutputImage = _outputImageUrl ?? oldOutput.imageUrl;
    final newInput =
        _holdingFor(oldOutput.mint) ??
        TokenHolding(
          mint: oldOutput.mint,
          symbol: oldOutput.symbol,
          name: oldOutput.name,
          imageUrl: oldOutputImage,
          balance: BigInt.zero,
          decimals: _outputDecimals,
          uiBalance: 0,
        );

    // An amount and any in-flight quote belong to the old direction.
    _quoteDebounce?.cancel();
    _quoteRequest++;
    _amountRequest++;
    setState(() {
      _selectedInput = newInput;
      _selectedOutput = _SwapToken(
        mint: oldInput.mint,
        symbol: oldInput.symbol,
        name: oldInput.name,
        imageUrl: oldInput.imageUrl,
      );
      _outputHolding = oldInput;
      _outputDecimals = oldInput.decimals;
      _outputImageUrl = oldInput.imageUrl;
      _jupiterQuote = null;
      _lwQuote = null;
      _loadingQuote = false;
      _loadingMax = false;
      _amountPreset = null;
      _maxSpendableRaw = null;
      _maxSpendableForPair = null;
      _hasQuote = false;
      _quoteOutUi = null;
      _quoteError = null;
      _amountController.clear();
    });
  }

  void _showOutputPicker() {
    showModalBottomSheet(
      context: context,
      backgroundColor: context.tibaneColors.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      isScrollControlled: true,
      builder: (context) => _OutputTokenPicker(
        isSolana: _isSolana,
        isVerifiedMint: _isVerifiedMint,
        evmTokens: _isSolana
            ? const <TokenHolding>[]
            : _holdings
                  .where((h) => !_sameMint(h.mint, _selectedInput?.mint))
                  .toList(),
        onSelect: (mint, symbol, name, imageUrl, decimals) {
          Navigator.pop(context);
          setState(() {
            _selectedOutput = _SwapToken(
              mint: mint,
              symbol: symbol,
              name: name,
              imageUrl: imageUrl,
            );
            _outputDecimals = decimals;
            _outputImageUrl = imageUrl;
            // Clear the prior token's holding so we don't flash its balance
            // for the new output; _loadHoldings repopulates it.
            _outputHolding = null;
            _jupiterQuote = null;
            _lwQuote = null;
            _hasQuote = false;
            _quoteOutUi = null;
            _quoteError = null;
          });
          // Reload holdings excluding new output
          _loadHoldings();
          // Re-fetch quote if we have input and amount
          if (_selectedInput != null && _amountController.text.isNotEmpty) {
            _quoteDebounce?.cancel();
            _quoteDebounce = Timer(
              const Duration(milliseconds: 300),
              _fetchQuote,
            );
          }
        },
      ),
    );
  }

  void _showInputPicker() {
    final candidates = _holdings
        .where((h) => !_sameMint(h.mint, _selectedOutput?.mint))
        .toList();
    if (candidates.isEmpty) return;
    showModalBottomSheet(
      context: context,
      backgroundColor: context.tibaneColors.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      isScrollControlled: true,
      builder: (context) => _InputTokenPicker(
        holdings: candidates,
        isVerifiedMint: _isVerifiedMint,
        onSelect: (holding) {
          Navigator.pop(context);
          _selectInput(holding);
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final wallet = context.watch<WalletService>();
    if (context.watch<UkComplianceService>().isUk) {
      return const _SwapUnavailableInRegion();
    }
    return GestureDetector(
      // Tap anywhere outside the amount field to dismiss the iOS
      // numeric keyboard (which has no Done key by default).
      onTap: () => context.unfocus(),
      behavior: HitTestBehavior.translucent,
      child: Column(
        children: [
          Expanded(
            child: RefreshIndicator(
              onRefresh: _loadHoldings,
              color: context.tibaneColors.orange,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                // Scrolling the list also dismisses the keyboard.
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                children: [
                  if (!wallet.isConnected) ...[
                    TibaneCard(
                      child: Center(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 40),
                          child: Column(
                            children: [
                              Icon(
                                Icons.account_balance_wallet_outlined,
                                size: 48,
                                color: context.tibaneColors.textDim,
                              ),
                              const SizedBox(height: 16),
                              Text(
                                l10n.swapConnectWallet,
                                style: context.textTheme.bodyLarge,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ] else if (_swapAvailability != null &&
                      !_swapAvailability!.available) ...[
                    _buildUnavailableBanner(),
                  ] else ...[
                    // From section
                    _buildFromSection(l10n),
                    const SizedBox(height: 8),

                    // Flip button
                    Center(
                      child: IconButton(
                        onPressed:
                            _selectedInput == null || _selectedOutput == null
                            ? null
                            : _flipTokens,
                        icon: Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: context.tibaneColors.surface,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: context.tibaneColors.border,
                            ),
                          ),
                          child: Icon(
                            Icons.swap_vert,
                            color: context.tibaneColors.orange,
                            size: 24,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),

                    // To section
                    _buildToSection(l10n),
                    SizedBox(height: _hasQuote ? 2 : 6),

                    // Quote details
                    if (_loadingQuote)
                      Padding(
                        padding: EdgeInsets.symmetric(vertical: 12),
                        child: Center(
                          child: SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: context.tibaneColors.orange,
                            ),
                          ),
                        ),
                      ),

                    if (_quoteError != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: TibaneCard(
                          padding: const EdgeInsets.all(12),
                          child: Row(
                            children: [
                              Icon(
                                Icons.warning_amber,
                                color: context.tibaneColors.warning,
                                size: 18,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  _quoteError!,
                                  style: TextStyle(
                                    color: context.tibaneColors.warning,
                                    fontSize: 13,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),

                    if (_hasQuote) _buildQuoteDetails(l10n),

                    // Error
                    if (_error != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: TibaneCard(
                          padding: const EdgeInsets.all(12),
                          child: Row(
                            children: [
                              Icon(
                                Icons.error_outline,
                                color: context.tibaneColors.error,
                                size: 18,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  _error!,
                                  style: TextStyle(
                                    color: context.tibaneColors.error,
                                    fontSize: 13,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    if (_error != null && _errorReport != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: TextButton.icon(
                          key: const Key('swap-copy-report'),
                          onPressed: _copyErrorReport,
                          icon: const Icon(Icons.copy, size: 16),
                          label: Text(l10n.swapCopyReport),
                        ),
                      ),

                    // Slippage selector — only the in-app (OKX) path honors it.
                    if (wallet.kind == WalletKind.inapp)
                      _buildSlippageSelector(l10n),
                    const SizedBox(height: 8),
                    SafeArea(
                      top: false,
                      child: GradientButton(
                        key: const Key('swap-submit'),
                        label: _swapping ? l10n.swapSwapping : l10n.swapButton,
                        icon: Icons.swap_horiz,
                        expanded: true,
                        loading: _swapping,
                        onPressed: _hasQuote && !_swapping
                            ? _executeSwap
                            : null,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFromSection(AppLocalizations l10n) {
    final preset = _amountPreset;
    final selectedPercent =
        preset == null ||
            (preset.maxPair != null && preset.maxPair != _swapPairKey)
        ? null
        : preset.percent;
    return TibaneCard(
      padding: _tokenPanelPadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                l10n.labelFrom,
                style: context.tibaneMono(
                  fontSize: 11,
                  color: context.tibaneColors.textDim,
                ),
              ),
              if (_selectedInput != null) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    l10n.commonBalanceLabel(_formatBalance(_selectedInput)),
                    textAlign: TextAlign.end,
                    style: context.tibaneMono(
                      fontSize: _balanceFontSize,
                      color: context.tibaneColors.textMuted,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              // Token selector
              Expanded(
                child: InkWell(
                  key: const Key('swap-input-selector'),
                  onTap: _loadingHoldings ? null : _showInputPicker,
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: context.tibaneColors.inset,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: context.tibaneColors.border),
                    ),
                    child: Row(
                      children: [
                        if (_selectedInput != null) ...[
                          TokenIcon(
                            key: const Key('swap-input-token'),
                            imageUrl: _selectedInput!.imageUrl,
                            mint: _selectedInput!.mint,
                            symbol: _selectedInput!.symbol,
                            size: _selectedTokenIconSize,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _selectedTokenLabel(
                              _selectedInput!.symbol,
                              _selectedInput!.mint,
                            ),
                          ),
                        ] else ...[
                          if (_loadingHoldings)
                            SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: context.tibaneColors.orange,
                              ),
                            )
                          else
                            Icon(
                              Icons.token,
                              color: context.tibaneColors.textDim,
                              size: 20,
                            ),
                          const SizedBox(width: 8),
                          Text(
                            _loadingHoldings
                                ? l10n.swapLoadingTokens
                                : l10n.swapSelectToken,
                            style: TextStyle(
                              color: context.tibaneColors.textMuted,
                            ),
                          ),
                        ],
                        const SizedBox(width: 4),
                        Icon(
                          Icons.keyboard_arrow_down,
                          size: 18,
                          color: context.tibaneColors.textDim,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          // Amount input
          TextField(
            key: const Key('swap-amount-input'),
            controller: _amountController,
            focusNode: _amountFocus,
            canRequestFocus: !_reviewingSwap,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => context.unfocus(),
            style: context.tibaneMono(fontSize: _amountFontSize),
            decoration: InputDecoration(
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: _amountVerticalPadding,
              ),
              hintText: '0.00',
              hintStyle: context.tibaneMono(
                fontSize: _amountFontSize,
                color: context.tibaneColors.textDim,
              ),
              suffixText:
                  _selectedInput != null && _selectedInput!.priceUsd != null
                  ? '\$${(_formatUsd(parseAmount(_amountController.text) ?? 0, _selectedInput!.priceUsd!))}'
                  : null,
              suffixStyle: context.tibaneMono(
                fontSize: _amountUsdFontSize,
                color: context.tibaneColors.textMuted,
              ),
            ),
          ),
          const SizedBox(height: 8),
          // Percent buttons
          Row(
            children: [
              for (final pct in [25, 50, 75, 100])
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.only(right: pct == 100 ? 0 : 6),
                    child: _PercentButton(
                      key: Key('swap-percent-$pct'),
                      label: pct == 100 ? l10n.sendMax : '$pct%',
                      selected: selectedPercent == pct,
                      loading: pct == 100 && _loadingMax,
                      onTap:
                          _selectedInput != null && !(pct == 100 && _loadingMax)
                          ? () => _setPercent(pct)
                          : null,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildToSection(AppLocalizations l10n) {
    return TibaneCard(
      padding: _tokenPanelPadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                l10n.labelTo,
                style: context.tibaneMono(
                  fontSize: 11,
                  color: context.tibaneColors.textDim,
                ),
              ),
              if (_selectedOutput != null) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    l10n.commonBalanceLabel(_formatBalance(_outputHolding)),
                    textAlign: TextAlign.end,
                    style: context.tibaneMono(
                      fontSize: _balanceFontSize,
                      color: context.tibaneColors.textMuted,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 12),
          InkWell(
            key: const Key('swap-output-selector'),
            onTap: _showOutputPicker,
            borderRadius: BorderRadius.circular(8),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: context.tibaneColors.inset,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: context.tibaneColors.border),
              ),
              child: Row(
                children: [
                  if (_selectedOutput != null) ...[
                    TokenIcon(
                      key: const Key('swap-output-token'),
                      imageUrl: _outputImageUrl ?? _selectedOutput!.imageUrl,
                      mint: _selectedOutput!.mint,
                      symbol: _selectedOutput!.symbol,
                      size: _selectedTokenIconSize,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _selectedTokenLabel(
                        _selectedOutput!.symbol,
                        _selectedOutput!.mint,
                      ),
                    ),
                  ] else ...[
                    Icon(
                      Icons.token,
                      color: context.tibaneColors.textDim,
                      size: 20,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      l10n.swapSelectToken,
                      style: TextStyle(color: context.tibaneColors.textMuted),
                    ),
                  ],
                  const SizedBox(width: 4),
                  Icon(
                    Icons.keyboard_arrow_down,
                    size: 18,
                    color: context.tibaneColors.textDim,
                  ),
                ],
              ),
            ),
          ),
          if (_hasQuote && _quoteOutUi != null) ...[
            const SizedBox(height: 12),
            Container(
              key: const Key('swap-amount-output'),
              width: double.infinity,
              padding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: _amountVerticalPadding,
              ),
              decoration: BoxDecoration(
                color: context.tibaneColors.inset,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _formatOutputAmount(_quoteOutUi!),
                      style: context.tibaneMono(
                        fontSize: _amountFontSize,
                        color: context.tibaneColors.cyan,
                      ),
                    ),
                  ),
                  if (_outputUsdValue() != null) ...[
                    const SizedBox(width: 8),
                    Text(
                      '\$${_outputUsdValue()!.toStringAsFixed(2)}',
                      style: context.tibaneMono(
                        fontSize: _amountUsdFontSize,
                        color: context.tibaneColors.textMuted,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildQuoteDetails(AppLocalizations l10n) {
    if (_lwQuote != null) return _buildLwQuoteDetails(_lwQuote!, l10n);
    if (_jupiterQuote != null) {
      return _buildJupiterQuoteDetails(_jupiterQuote!, l10n);
    }
    return const SizedBox.shrink();
  }

  /// Percent label for a basis-points value: 50 → "0.5%", 100 → "1%".
  static String _formatBps(int bps) {
    final pct = bps / 100;
    final s = pct.toStringAsFixed(2);
    return '${s.replaceFirst(RegExp(r'\.?0+$'), '')}%';
  }

  /// Slippage tolerance selector. Changing it re-quotes (slippage is baked into
  /// the quote). Raising it fixes thin-route 0xb (min-output) reverts.
  Widget _buildSlippageSelector(AppLocalizations l10n) {
    final isCustom = !_slippagePresets.contains(_slippageBps);
    return Padding(
      key: const Key('swap-slippage'),
      padding: const EdgeInsets.only(bottom: 4),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 340;
          final gap = compact ? 5.0 : 8.0;
          final chipHorizontalPadding = compact ? 8.0 : 10.0;
          final chipFontSize = compact ? 11.0 : 12.0;
          final labelFontSize = compact ? 12.0 : 13.0;
          final chips = Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final bps in _slippagePresets) ...[
                if (bps != _slippagePresets.first) SizedBox(width: gap),
                _slippageChip(
                  _formatBps(bps),
                  _slippageBps == bps,
                  () => _setSlippage(bps),
                  horizontalPadding: chipHorizontalPadding,
                  fontSize: chipFontSize,
                ),
              ],
              SizedBox(width: gap),
              _slippageChip(
                isCustom ? _formatBps(_slippageBps) : l10n.swapSlippageCustom,
                isCustom,
                _promptCustomSlippage,
                horizontalPadding: chipHorizontalPadding,
                fontSize: chipFontSize,
              ),
            ],
          );
          return Row(
            children: [
              Text(
                l10n.swapMaxSlippage,
                style: TextStyle(
                  color: context.tibaneColors.textMuted,
                  fontSize: labelFontSize,
                ),
              ),
              SizedBox(width: gap),
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: chips,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _slippageChip(
    String label,
    bool selected,
    VoidCallback onTap, {
    double horizontalPadding = 10,
    double fontSize = 12,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: horizontalPadding,
          vertical: 6,
        ),
        decoration: BoxDecoration(
          color: selected
              ? context.tibaneColors.orange.withValues(alpha: 0.15)
              : context.tibaneColors.inset,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: selected
                ? context.tibaneColors.orange
                : context.tibaneColors.border,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected
                ? context.tibaneColors.orange
                : context.tibaneColors.textMuted,
            fontSize: fontSize,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }

  void _setSlippage(int bps) {
    if (bps == _slippageBps) return;
    setState(() => _slippageBps = bps);
    // Re-quote so the new tolerance is reflected (and baked into the quoteId).
    if (_amountController.text.trim().isNotEmpty) _fetchQuote();
  }

  Future<void> _promptCustomSlippage() async {
    final l10n = context.l10n;
    final ctrl = TextEditingController(text: (_slippageBps / 100).toString());
    final bps = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: context.tibaneColors.card,
        title: Text(l10n.swapCustomSlippageTitle),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(
            labelText: l10n.swapSlippagePercent,
            hintText: l10n.swapSlippageHint,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(l10n.actionCancel),
          ),
          TextButton(
            onPressed: () {
              final pct = double.tryParse(ctrl.text.trim());
              if (pct == null || pct <= 0) {
                Navigator.pop(ctx);
                return;
              }
              // Clamp to 0.01%–50% (1–5000 bps).
              final clamped = (pct * 100).round().clamp(1, 5000);
              Navigator.pop(ctx, clamped);
            },
            child: Text(l10n.swapSlippageSet),
          ),
        ],
      ),
    );
    if (bps != null) _setSlippage(bps);
  }

  Widget _buildJupiterQuoteDetails(SwapQuote q, AppLocalizations l10n) {
    return _expandableFees(
      title: l10n.swapFees,
      children: [
        if (q.inUsdValue != null)
          _quoteRow(l10n.swapYouPay, '\$${q.inUsdValue!.toStringAsFixed(2)}'),
        if (q.outUsdValue != null)
          _quoteRow(
            l10n.swapYouReceive,
            '\$${q.outUsdValue!.toStringAsFixed(2)}',
          ),
        _quoteRow(l10n.swapPriceImpact, '${q.priceImpactPct}%'),
        if (q.gasless)
          _quoteRow(
            l10n.swapGas,
            l10n.swapGasless,
            valueColor: context.tibaneColors.cyan,
          ),
        _quoteRow(l10n.swapNetworkFee, _networkFeeText(l10n, null)),
        _quoteRow(l10n.swapFee, '0.5%'),
      ],
    );
  }

  Widget _buildLwQuoteDetails(lw.SwapQuote q, AppLocalizations l10n) {
    final provider = q.providerLabel.isNotEmpty ? q.providerLabel : q.provider;
    return _expandableFees(
      title: l10n.swapFees,
      children: [
        _quoteRow(l10n.swapProvider, provider),
        _quoteRow(
          l10n.swapYouReceive,
          '${_formatOutputAmount(q.amountOut.toDouble())} ${q.tokenOut.symbol}',
        ),
        _quoteRow(
          l10n.swapMinReceive,
          _formatOutputAmount(q.minAmountOut.toDouble()),
        ),
        if (q.priceImpact > 0)
          _quoteRow(
            l10n.swapPriceImpact,
            '${(q.priceImpact * 100).toStringAsFixed(2)}%',
          ),
        _quoteRow(
          l10n.swapNetworkFee,
          _networkFeeText(l10n, _wallet?.libwallet.currentNetwork),
        ),
        _quoteRow(l10n.swapFee, '${(q.feeBps / 100).toStringAsFixed(1)}%'),
        if (q.route.isNotEmpty)
          _quoteRow(l10n.swapRoute, q.route.map((h) => h.venue).join(' → ')),
      ],
    );
  }

  String _networkFeeText(AppLocalizations l10n, lw.Network? network) {
    final quote = _lwQuote;
    if (quote != null) {
      final fee = quote.networkFee;
      if (fee == null || fee.isMax || fee.value <= BigInt.zero) {
        return l10n.sendFeeUnavailable;
      }
      final symbol = network?.currencySymbol ?? (_isSolana ? 'SOL' : 'ETH');
      return '${formatExactTokenAmount(fee.value, fee.exp)} $symbol';
    }
    final order = _jupiterQuote;
    final fee = order?.networkFeeLamports;
    if (fee != null) {
      return '${formatExactTokenAmount(BigInt.from(fee), 9)} SOL';
    }
    return order?.gasless == true ? l10n.swapGasless : l10n.sendFeeUnavailable;
  }

  /// Details are opt-in; only the arrow expands the compact Fees header.
  Widget _expandableFees({
    required String title,
    required List<Widget> children,
  }) {
    return Padding(
      key: const Key('swap-fees-details'),
      padding: const EdgeInsets.only(bottom: 1),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    title,
                    style: context.tibaneMono(
                      fontSize: 11 * 1.15,
                      color: context.tibaneColors.textMuted,
                    ),
                  ),
                ),
              ),
              IconButton(
                key: const Key('swap-fees-toggle'),
                tooltip: title,
                constraints: const BoxConstraints.tightFor(
                  width: 44,
                  height: 36,
                ),
                style: const ButtonStyle(
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                alignment: Alignment.topCenter,
                padding: const EdgeInsets.only(top: 5),
                onPressed: () => setState(
                  () => _quoteDetailsExpanded = !_quoteDetailsExpanded,
                ),
                icon: Icon(
                  _quoteDetailsExpanded ? Icons.expand_less : Icons.expand_more,
                ),
                color: context.tibaneColors.textDim,
                iconSize: 18,
              ),
            ],
          ),
          if (_quoteDetailsExpanded) ...[
            const SizedBox(height: 6),
            ...children,
            const SizedBox(height: 4.8),
          ],
        ],
      ),
    );
  }

  Widget _quoteRow(String label, String value, {Color? valueColor}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Text(
              label,
              style: context.tibaneMono(
                fontSize: 11,
                color: context.tibaneColors.textMuted,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: context.tibaneMono(
                fontSize: 11,
                color: valueColor ?? context.tibaneColors.text,
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _formatBalance(TokenHolding? holding) {
    if (holding != null) {
      final special = formatSpecialAssetAmount(
        holding.balance,
        holding.decimals,
        holding.mint,
      );
      if (special != null) return special;
    }
    final balance = holding?.uiBalance ?? 0;
    if (balance >= 1e9) return '${(balance / 1e9).toStringAsFixed(2)}B';
    if (balance >= 1e6) return '${(balance / 1e6).toStringAsFixed(2)}M';
    if (balance >= 1e3) return '${(balance / 1e3).toStringAsFixed(2)}K';
    if (balance >= 1) return balance.toStringAsFixed(4);
    return balance.toStringAsFixed(6);
  }

  String _formatOutputAmount(double amount) {
    if (amount >= 1e9) return '${(amount / 1e9).toStringAsFixed(4)}B';
    if (amount >= 1e6) return '${(amount / 1e6).toStringAsFixed(4)}M';
    if (amount >= 1e3) return '${(amount / 1e3).toStringAsFixed(4)}K';
    if (amount >= 1) return amount.toStringAsFixed(6);
    return amount.toStringAsFixed(8);
  }

  String _formatUsd(double amount, double price) {
    final usd = amount * price;
    return usd.toStringAsFixed(2);
  }

  /// USD value of the current quote's output amount — the To-section mirror of
  /// the From field's amount×price suffix. Prefers Jupiter's own out-USD figure
  /// (MWA path); falls back to the output amount × the output token's market
  /// price (in-app path, when we hold the token and thus have its price).
  /// Returns null when neither is available so the readout is simply omitted,
  /// matching how the From suffix hides itself without a price.
  double? _outputUsdValue() {
    final out = _quoteOutUi;
    if (out == null) return null;
    final jup = _jupiterQuote?.outUsdValue;
    if (jup != null) return jup;
    final price = _outputHolding?.priceUsd;
    if (price != null) return out * price;
    return null;
  }
}

// Simple model for selected output token
class _SwapToken {
  final String mint;
  final String symbol;
  final String name;
  final String? imageUrl;

  _SwapToken({
    required this.mint,
    required this.symbol,
    required this.name,
    this.imageUrl,
  });
}

// Percent button
class _PercentButton extends StatelessWidget {
  final String label;
  final VoidCallback? onTap;
  final bool loading;
  final bool selected;

  const _PercentButton({
    super.key,
    required this.label,
    this.onTap,
    this.loading = false,
    this.selected = false,
  });

  @override
  Widget build(BuildContext context) {
    final orange = context.tibaneColors.orange.withValues(alpha: 0.9);
    final button = InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        height: 36,
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        decoration: BoxDecoration(
          color: selected
              ? context.tibaneColors.orange.withValues(alpha: 0.15)
              : context.tibaneColors.surface,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: selected
                ? context.tibaneColors.orange
                : context.tibaneColors.border,
          ),
        ),
        child: Center(
          child: Stack(
            alignment: Alignment.center,
            children: [
              Opacity(
                opacity: loading ? 0 : 1,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    label,
                    maxLines: 1,
                    style: context.tibaneMono(
                      fontSize: 15.84,
                      fontWeight: FontWeight.w500,
                      color: onTap != null
                          ? orange
                          : context.tibaneColors.textDim,
                    ),
                  ),
                ),
              ),
              if (loading)
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: orange,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    return Semantics(selected: selected, child: button);
  }
}

// Input token picker bottom sheet
class _InputTokenPicker extends StatelessWidget {
  final List<TokenHolding> holdings;
  final void Function(TokenHolding) onSelect;
  final bool Function(String) isVerifiedMint;

  const _InputTokenPicker({
    required this.holdings,
    required this.onSelect,
    required this.isVerifiedMint,
  });

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      initialChildSize: 0.6,
      maxChildSize: 0.9,
      minChildSize: 0.3,
      expand: false,
      builder: (context, scrollController) => Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    context.l10n.swapSelectInputToken,
                    style: context.textTheme.titleMedium,
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close, size: 20),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView.builder(
              controller: scrollController,
              itemCount: holdings.length,
              itemBuilder: (context, index) {
                final h = holdings[index];
                return TokenPickerTile(
                  imageUrl: h.imageUrl,
                  mint: h.mint,
                  name: h.name,
                  symbol: h.symbol,
                  verified: isVerifiedMint(h.mint),
                  trailing: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        formatSpecialAssetAmount(
                              h.balance,
                              h.decimals,
                              h.mint,
                            ) ??
                            _formatHoldingBalance(h.uiBalance),
                        style: context.tibaneMono(fontSize: 14.4),
                      ),
                      if (h.valueUsd != null)
                        Text(
                          '\$${h.valueUsd!.toStringAsFixed(2)}',
                          style: context.tibaneMono(
                            fontSize: 12,
                            color: context.tibaneColors.textMuted,
                          ),
                        ),
                    ],
                  ),
                  onTap: () => onSelect(h),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  String _formatHoldingBalance(double balance) {
    if (balance >= 1e6) return '${(balance / 1e6).toStringAsFixed(2)}M';
    if (balance >= 1e3) return '${(balance / 1e3).toStringAsFixed(2)}K';
    if (balance >= 1) return balance.toStringAsFixed(4);
    return balance.toStringAsFixed(6);
  }
}

// Output token picker bottom sheet
class _OutputTokenPicker extends StatefulWidget {
  final void Function(
    String mint,
    String symbol,
    String name,
    String? imageUrl,
    int decimals,
  )
  onSelect;

  /// Solana shows the curated `commonTokens` list + Helius mint-paste; other
  /// chains show the account's [evmTokens] (from libwallet getAssets) and
  /// resolve a pasted contract via libwallet (chain-aware).
  final bool isSolana;
  final bool Function(String) isVerifiedMint;
  final List<TokenHolding> evmTokens;

  const _OutputTokenPicker({
    required this.onSelect,
    required this.isSolana,
    required this.isVerifiedMint,
    required this.evmTokens,
  });

  @override
  State<_OutputTokenPicker> createState() => _OutputTokenPickerState();
}

class _OutputTokenPickerState extends State<_OutputTokenPicker> {
  /// Called when the user pastes a mint and submits — fetches the
  /// on-chain metadata so the swap selector gets the right decimals /
  /// symbol / logo. Curated-list taps go through [_selectResult] and
  /// skip this since they already carry the metadata.
  ///
  /// [TokenSearch] awaits the returned future and drives its suffix
  /// spinner for the duration, so no local loading flag is needed.
  Future<void> _selectByMint(String mint) async {
    // Non-Solana: resolve the pasted contract via libwallet (chain-aware) —
    // the Helius RpcService path below is Solana-only.
    if (!widget.isSolana) {
      final meta = await context
          .read<WalletService>()
          .libwallet
          .resolveTokenByAddress(mint);
      if (!mounted) return;
      if (meta == null) {
        context.showSnackBar(
          SnackBar(content: Text(context.l10n.swapTokenNotFoundOnNetwork)),
        );
        return;
      }
      widget.onSelect(
        mint,
        meta.symbol.isNotEmpty ? meta.symbol : shortenAddress(mint),
        meta.name.isNotEmpty ? meta.name : mint,
        null,
        meta.decimals,
      );
      return;
    }
    final rpc = RpcService();
    try {
      final meta = await rpc.getAsset(mint);
      if (!mounted) return;
      if (meta == null) {
        context.showSnackBar(
          SnackBar(content: Text(context.l10n.tokenNotFound)),
        );
        return;
      }
      widget.onSelect(
        mint,
        meta.symbol ?? shortenAddress(mint),
        meta.name ?? mint,
        meta.imageUrl,
        meta.decimals,
      );
    } catch (e) {
      logError('[swap._selectByMint] error: $e');
      if (!mounted) return;
      showWalletError(context, e);
    } finally {
      rpc.dispose();
    }
  }

  void _selectResult(TokenSearchResult r) {
    // Curated list carries decimals; fall back to 6 (most SPL tokens)
    // when the entry is missing it for whatever reason.
    widget.onSelect(
      r.mint,
      r.symbol ?? shortenAddress(r.mint),
      r.name ?? r.mint,
      r.imageUrl,
      r.decimals ?? 6,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;

    return DraggableScrollableSheet(
      initialChildSize: 0.7,
      maxChildSize: 0.9,
      minChildSize: 0.3,
      expand: false,
      builder: (context, scrollController) => Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    l10n.swapSelectOutputToken,
                    style: context.textTheme.titleMedium,
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close, size: 20),
                ),
              ],
            ),
          ),
          Expanded(
            child: TokenSearch(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              scrollController: scrollController,
              onResultSelected: _selectResult,
              onMintSubmitted: _selectByMint,
              emptyBody: widget.isSolana
                  ? ListView(
                      controller: scrollController,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                          child: Text(
                            l10n.swapPopular,
                            style: context.tibaneMono(
                              fontSize: 10,
                              color: context.tibaneColors.textDim,
                            ),
                          ),
                        ),
                        for (final token in commonTokens)
                          TokenPickerTile(
                            imageUrl: token.imageUrl,
                            mint: token.mint,
                            name: token.name,
                            symbol: token.symbol,
                            verified: widget.isVerifiedMint(token.mint),
                            onTap: () {
                              // SOL=9, USDC/USDT/pump=6
                              final decimals = token.mint == wsolMint ? 9 : 6;
                              widget.onSelect(
                                token.mint,
                                token.symbol,
                                token.name,
                                token.imageUrl,
                                decimals,
                              );
                            },
                          ),
                      ],
                    )
                  : _evmEmptyBody(scrollController),
            ),
          ),
        ],
      ),
    );
  }

  /// Show held tokens on non-Solana chains before the user searches or pastes
  /// a contract. Typed searches use the active network's curated catalog.
  Widget _evmEmptyBody(ScrollController scrollController) {
    final l10n = context.l10n;
    final tokens = widget.evmTokens;
    return ListView(
      controller: scrollController,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Text(
            tokens.isEmpty
                ? l10n.swapPasteTokenAddressAbove
                : l10n.swapYourTokens,
            style: context.tibaneMono(
              fontSize: 10,
              color: context.tibaneColors.textDim,
            ),
          ),
        ),
        for (final h in tokens)
          TokenPickerTile(
            imageUrl: h.imageUrl,
            mint: h.mint,
            name: h.name,
            symbol: h.symbol,
            verified: widget.isVerifiedMint(h.mint),
            onTap: () => widget.onSelect(
              h.mint,
              h.symbol,
              h.name,
              h.imageUrl,
              h.decimals,
            ),
          ),
      ],
    );
  }
}

/// The two-token "in → out" hero shared by the swap review sheet and the
/// swap success screen: each token's logo above its amount, an arrow between.
/// [approxOutput] prefixes the output amount with `~` (an estimate) in review.
Widget _swapPairRow(
  BuildContext context, {
  required String inputSymbol,
  required double inputAmount,
  required String inputMint,
  required String? inputImageUrl,
  required String outputSymbol,
  required double outputAmount,
  required String outputMint,
  required String? outputImageUrl,
  bool approxOutput = false,
}) {
  return Row(
    children: [
      Expanded(
        child: _swapTokenColumn(
          context,
          imageUrl: inputImageUrl,
          mint: inputMint,
          symbol: inputSymbol,
          amount: inputAmount,
          approx: false,
        ),
      ),
      Padding(
        padding: EdgeInsets.symmetric(horizontal: 8),
        child: Icon(
          Icons.arrow_forward,
          color: context.tibaneColors.textDim,
          size: 20,
        ),
      ),
      Expanded(
        child: _swapTokenColumn(
          context,
          imageUrl: outputImageUrl,
          mint: outputMint,
          symbol: outputSymbol,
          amount: outputAmount,
          approx: approxOutput,
        ),
      ),
    ],
  );
}

Widget _swapTokenColumn(
  BuildContext context, {
  required String? imageUrl,
  required String mint,
  required String symbol,
  required double amount,
  required bool approx,
}) {
  return Column(
    children: [
      TokenIcon(imageUrl: imageUrl, mint: mint, symbol: symbol, size: 56),
      const SizedBox(height: 12),
      Text(
        '${approx ? '~' : ''}${formatAmountGrouped(amount)} $symbol',
        textAlign: TextAlign.center,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: context.tibaneColors.text,
          fontSize: 15,
          fontWeight: FontWeight.w700,
        ),
      ),
    ],
  );
}

/// Pre-authorization review of a swap: the two tokens + amounts, the network,
/// and Cancel / Confirm. A mix of the send review sheet's chrome with the swap
/// two-token summary.
class _SwapReviewSheet extends StatelessWidget {
  final String feeText;
  final bool closeTokenAccount;
  final String inputSymbol;
  final String outputSymbol;
  final double inputAmount;
  final double outputAmount;
  final String inputMint;
  final String? inputImageUrl;
  final String outputMint;
  final String? outputImageUrl;
  final lw.Network? net;

  const _SwapReviewSheet({
    required this.feeText,
    required this.closeTokenAccount,
    required this.inputSymbol,
    required this.outputSymbol,
    required this.inputAmount,
    required this.outputAmount,
    required this.inputMint,
    required this.inputImageUrl,
    required this.outputMint,
    required this.outputImageUrl,
    required this.net,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: EdgeInsets.only(
          left: 20,
          right: 20,
          top: 12,
          bottom: 20 + context.keyboardInset,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: context.tibaneColors.borderHover,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: 20),
            Text(l10n.swapReviewTitle, style: context.textTheme.titleLarge),
            const SizedBox(height: 6),
            Text(
              l10n.swapReviewSubtitle,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: context.tibaneColors.textMuted,
                fontSize: 13,
              ),
            ),
            const SizedBox(height: 28),
            _swapPairRow(
              context,
              inputSymbol: inputSymbol,
              inputAmount: inputAmount,
              inputMint: inputMint,
              inputImageUrl: inputImageUrl,
              outputSymbol: outputSymbol,
              outputAmount: outputAmount,
              outputMint: outputMint,
              outputImageUrl: outputImageUrl,
              approxOutput: true,
            ),
            const SizedBox(height: 24),
            if (net != null) _networkCard(context, net!, l10n),
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      l10n.sendEstimatedNetworkFee,
                      style: TextStyle(
                        color: context.tibaneColors.textMuted,
                        fontSize: 13,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Flexible(
                    child: Text(
                      feeText,
                      key: const Key('swap-review-network-fee'),
                      textAlign: TextAlign.right,
                      style: context.tibaneMono(fontSize: 13),
                    ),
                  ),
                ],
              ),
            ),
            if (closeTokenAccount) ...[
              const SizedBox(height: 12),
              Text(l10n.swapMaxCloseNotice),
            ],
            const SizedBox(height: 24),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => Navigator.pop(context, false),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: context.tibaneColors.textMuted,
                      side: BorderSide(color: context.tibaneColors.borderHover),
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    child: Text(l10n.actionCancel),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    onPressed: () => Navigator.pop(context, true),
                    style: FilledButton.styleFrom(
                      backgroundColor: context.tibaneColors.orange,
                      foregroundColor: TibaneColors.black,
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    child: Text(
                      l10n.actionConfirm,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _networkCard(
    BuildContext context,
    lw.Network net,
    AppLocalizations l10n,
  ) {
    final logoAsset = networkLogoAsset(net);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: context.tibaneColors.inset,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: context.tibaneColors.border),
      ),
      child: Row(
        children: [
          if (logoAsset != null)
            Image.asset(
              logoAsset,
              width: 32,
              height: 32,
              fit: BoxFit.contain,
              errorBuilder: (_, _, _) => Icon(
                Icons.public,
                size: 28,
                color: context.tibaneColors.textMuted,
              ),
            )
          else
            Icon(Icons.public, size: 28, color: context.tibaneColors.textMuted),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.labelNetwork,
                  style: context.tibaneMono(
                    fontSize: 10,
                    color: context.tibaneColors.textDim,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  net.name,
                  style: TextStyle(
                    color: context.tibaneColors.text,
                    fontWeight: FontWeight.w600,
                    fontSize: 15,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The same full-screen receipt for submitted and settled swaps on any chain.
class SwapReceiptScreen extends StatelessWidget {
  final SwapReceipt receipt;
  final String? scope;
  final VoidCallback? onConfirmed;
  final String inputSymbol;
  final String outputSymbol;
  final double inputAmount;
  final double outputAmount;
  final String inputMint;
  final String? inputImageUrl;
  final String outputMint;
  final String? outputImageUrl;
  final lw.Network? net;

  const SwapReceiptScreen({
    super.key,
    required this.receipt,
    required this.scope,
    this.onConfirmed,
    required this.inputSymbol,
    required this.outputSymbol,
    required this.inputAmount,
    required this.outputAmount,
    required this.inputMint,
    required this.inputImageUrl,
    required this.outputMint,
    required this.outputImageUrl,
    required this.net,
  });

  @override
  Widget build(BuildContext context) => SwapReceiptTracker(
    scope: scope,
    network: net,
    receipt: receipt,
    onConfirmed: onConfirmed,
    builder: _buildReceipt,
  );

  Widget _buildReceipt(
    BuildContext context,
    SwapReceipt receipt,
    VoidCallback? checkStatus,
  ) {
    final l10n = context.l10n;
    final signature = receipt.hash;
    final url = signature.isEmpty
        ? null
        : net == null && receipt.isSolana
        ? solscanTxUrl(signature)
        : explorerTxUrl(net, signature);
    final exName = net == null
        ? (receipt.isSolana ? 'Solscan' : null)
        : explorerNameFor(net!.type, net!.chainId);
    final (mark, title, subtitle) = switch (receipt.status) {
      SolanaSignatureStatus.pending => (
        Icon(Icons.schedule, size: 96, color: context.tibaneColors.orange),
        l10n.swapReceiptPending,
        l10n.transactionSubmittedBody,
      ),
      SolanaSignatureStatus.confirmed => (
        txSuccessMark(context),
        l10n.swapSuccessTitle,
        l10n.swapSuccessSubtitle,
      ),
      SolanaSignatureStatus.failed => (
        Icon(Icons.error_outline, size: 96, color: context.tibaneColors.error),
        l10n.swapReceiptFailedTitle,
        l10n.swapReceiptFailed,
      ),
    };
    final pending = receipt.status == SolanaSignatureStatus.pending;
    return Scaffold(
      backgroundColor: context.tibaneColors.background,
      appBar: AppBar(title: Text(l10n.swapButton)),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Column(
                  children: [
                    const SizedBox(height: 36),
                    mark,
                    const SizedBox(height: 28),
                    Text(
                      title,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: context.tibaneColors.text,
                        fontSize: 26,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      subtitle,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: context.tibaneColors.textMuted,
                        fontSize: 14,
                      ),
                    ),
                    const SizedBox(height: 32),
                    _swapPairRow(
                      context,
                      inputSymbol: inputSymbol,
                      inputAmount: inputAmount,
                      inputMint: inputMint,
                      inputImageUrl: inputImageUrl,
                      outputSymbol: outputSymbol,
                      outputAmount: outputAmount,
                      outputMint: outputMint,
                      outputImageUrl: outputImageUrl,
                      approxOutput:
                          receipt.status != SolanaSignatureStatus.confirmed,
                    ),
                    const SizedBox(height: 32),
                    if (signature.isNotEmpty || receipt.orderId.isEmpty)
                      txReceiptCard(
                        context,
                        icon: Icons.receipt_long_outlined,
                        label: l10n.labelTransaction,
                        value:
                            shortenTxHash(signature) ?? l10n.sendTxUnavailable,
                        onTap: signature.isEmpty
                            ? null
                            : () => copyWithToast(
                                context,
                                signature,
                                l10n.labelTransactionId,
                              ),
                      ),
                    if (receipt.orderId.isNotEmpty &&
                        (pending || signature.isEmpty)) ...[
                      if (signature.isNotEmpty) const SizedBox(height: 12),
                      txReceiptCard(
                        context,
                        icon: Icons.receipt_long_outlined,
                        label: l10n.swapReceiptOrderId,
                        value:
                            shortenTxHash(receipt.orderId) ?? receipt.orderId,
                        onTap: () => copyWithToast(
                          context,
                          receipt.orderId,
                          l10n.swapReceiptOrderId,
                        ),
                      ),
                    ],
                    if (url != null) ...[
                      const SizedBox(height: 16),
                      txExplorerLink(
                        context,
                        onTap: () => openExplorerUrl(context, url),
                        label: exName != null
                            ? l10n.viewOnExplorerNamed(exName)
                            : l10n.viewOnExplorer,
                      ),
                    ],
                    if (pending &&
                        (signature.isNotEmpty || receipt.orderId.isNotEmpty))
                      TextButton.icon(
                        onPressed: checkStatus,
                        icon: const Icon(Icons.refresh, size: 18),
                        label: Text(l10n.transactionCheckStatus),
                      ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
              child: txBackToHomeButton(context, label: l10n.backToHome),
            ),
          ],
        ),
      ),
    );
  }
}

/// Static "unavailable in your region" screen shown to UK users in place
/// of the swap form. Reachable in case a UK user navigates here from a
/// deep link or older shortcut. Points them to the browser tab for any
/// third-party DEX they want to use directly.
class _SwapUnavailableInRegion extends StatelessWidget {
  const _SwapUnavailableInRegion();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.public_off,
              color: context.tibaneColors.textDim,
              size: 48,
            ),
            const SizedBox(height: 16),
            Text(
              context.l10n.swapUkUnavailableTitle,
              style: context.textTheme.titleMedium,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            Text(
              context.l10n.swapUkUnavailableBody,
              style: TextStyle(
                color: context.tibaneColors.textMuted,
                height: 1.5,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}
