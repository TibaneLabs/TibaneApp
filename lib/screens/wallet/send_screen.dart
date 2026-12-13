import 'dart:async';

import 'package:flutter/material.dart';
import 'package:libwallet/libwallet.dart'
    show
        Amount,
        Asset,
        Network,
        NetworkType,
        RecipientCheck,
        TransactionSimulation,
        MaxSendableResult;
import 'package:provider/provider.dart';

import '../../constants/solana_constants.dart';
import '../../l10n/l10n.dart';
import '../../services/balances_store.dart';
import '../../services/jupiter_service.dart';
import '../../services/rpc_service.dart';
import '../../services/transaction_receipt_lookup.dart';
import '../../services/solana_common.dart';
import '../../services/wallet/asset_network.dart';
import '../../services/wallet/send_asset.dart';
import '../../services/wallet/unified_account.dart'
    show chainLabel, abbreviateAccountAddress;
import '../../services/wallet_service.dart';
import '../../theme/tibane_theme.dart';
import '../../widgets/keyboard_safe_form.dart';
import '../../widgets/network_logos.dart';
import '../../widgets/tibane_card.dart';
import '../../widgets/token_icon.dart';
import '../../widgets/token_picker_tile.dart';
import '../../widgets/tx_success.dart';
import '../../widgets/wallet_error_display.dart';
import 'widgets/authorize_and_sign.dart';
import 'widgets/send_account_picker.dart';
import 'widgets/send_recipient_status.dart';
import '../../utils/amount.dart';
import '../../utils/asset_display.dart';
import '../../utils/log.dart';
import '../../utils/wallet_error.dart';
import '../../utils/context_extensions.dart';

/// Per-unit USD price for a token holding: the direct [priceUsd] when present,
/// else the fiat total ÷ balance (for chains that only report a value total),
/// else null. Pure, for unit-testing the send-screen USD estimate.
@visibleForTesting
double? holdingUnitPriceUsd({
  required double? priceUsd,
  required double? valueUsd,
  required double uiBalance,
}) {
  if (priceUsd != null) return priceUsd;
  if (valueUsd != null && uiBalance > 0) return valueUsd / uiBalance;
  return null;
}

/// Formats a USD amount for the send-screen estimate: `< $0.01` for dust,
/// K/M/B suffixes for large values, two decimals otherwise. Pure, for tests.
@visibleForTesting
String formatSendUsd(double v) {
  if (v > 0 && v < 0.01) return '< \$0.01';
  if (v >= 1e9) return '\$${(v / 1e9).toStringAsFixed(2)}B';
  if (v >= 1e6) return '\$${(v / 1e6).toStringAsFixed(2)}M';
  if (v >= 1e3) return '\$${(v / 1e3).toStringAsFixed(2)}K';
  return '\$${v.toStringAsFixed(2)}';
}

double? _positivePrice(double? price) =>
    price != null && price.isFinite && price > 0 ? price : null;

/// Formats a send amount for the review sheet with the entered token's exact
/// [decimals] as the precision cap. Thin wrapper over the shared grouped
/// formatter (kept for the send-specific call sites + unit tests).
@visibleForTesting
String formatSendAmountGrouped(double v, int decimals) =>
    formatAmountGrouped(v, maxDecimals: decimals);

enum SendAddressFamily { solana, ethereum, bitcoin }

@visibleForTesting
SendAddressFamily? detectSendAddressFamily(String input) {
  final address = input.trim();
  if (address.isEmpty || address.contains('.')) return null;
  if (RegExp(r'^0x[0-9a-fA-F]{40}$').hasMatch(address)) {
    return SendAddressFamily.ethereum;
  }
  final lower = address.toLowerCase();
  if (RegExp(
    r'^(bc1|tb1|bcrt1|ltc1)[ac-hj-np-z02-9]{11,87}$',
  ).hasMatch(lower)) {
    return SendAddressFamily.bitcoin;
  }
  if (RegExp(r'^(bitcoincash|bchtest):[a-z0-9]{20,}$').hasMatch(lower)) {
    return SendAddressFamily.bitcoin;
  }
  try {
    final decoded = base58Decode(address);
    if (decoded.length == 25 &&
        const {
          0, // Bitcoin/BCH legacy P2PKH
          5, // Bitcoin/BCH legacy P2SH
          22, // Dogecoin P2SH
          30, // Dogecoin P2PKH
          48, // Litecoin P2PKH
          50, // Litecoin P2SH
          58, // Litecoin testnet P2SH
          111, // Bitcoin-family testnet P2PKH
          113, // Dogecoin testnet P2PKH
          196, // Bitcoin-family testnet P2SH
        }.contains(decoded.first)) {
      return SendAddressFamily.bitcoin;
    }
    if (decoded.length == 32) return SendAddressFamily.solana;
  } catch (_) {
    return null;
  }
  return null;
}

@visibleForTesting
SendAddressFamily? sendAddressFamilyForAccountChain(String? chain) {
  switch (chain) {
    case 'solana':
      return SendAddressFamily.solana;
    case 'ethereum':
    case 'evm':
      return SendAddressFamily.ethereum;
    case 'bitcoin':
    case 'bitcoin-cash':
    case 'dogecoin':
    case 'litecoin':
      return SendAddressFamily.bitcoin;
    default:
      return null;
  }
}

/// A specific coin within the Bitcoin address family. [SendAddressFamily]
/// collapses BTC/BCH/DOGE/LTC into a single `bitcoin` member; this enum keeps
/// them apart for the send-side cross-coin guard (they share one secp256k1
/// account but have distinct, incompatible address formats).
enum BitcoinCoin { bitcoin, bitcoinCash, dogecoin, litecoin }

/// The [BitcoinCoin] a bitcoin-family account [chain] denotes, or null when the
/// chain isn't bitcoin-family.
BitcoinCoin? bitcoinCoinForChain(String? chain) => switch (chain) {
  'bitcoin' => BitcoinCoin.bitcoin,
  'bitcoin-cash' => BitcoinCoin.bitcoinCash,
  'dogecoin' => BitcoinCoin.dogecoin,
  'litecoin' => BitcoinCoin.litecoin,
  _ => null,
};

String _chainForBitcoinCoin(BitcoinCoin coin) => switch (coin) {
  BitcoinCoin.bitcoin => 'bitcoin',
  BitcoinCoin.bitcoinCash => 'bitcoin-cash',
  BitcoinCoin.dogecoin => 'dogecoin',
  BitcoinCoin.litecoin => 'litecoin',
};

/// The set of bitcoin-family coins [input] could be a valid recipient for.
///
/// bech32 (`bc1…`/`ltc1…`) and CashAddr (`bitcoincash:…`) carry a unique,
/// self-describing prefix, so they resolve to exactly one coin. Legacy base58
/// addresses are identified by version byte — but **Bitcoin and Bitcoin Cash
/// legacy addresses share the same version bytes and are indistinguishable**,
/// so a legacy P2PKH/P2SH resolves to `{bitcoin, bitcoinCash}`. Returns an
/// empty set when [input] isn't a recognizable bitcoin-family address (the
/// caller then leaves it to the server's `Transaction:validate`).
@visibleForTesting
Set<BitcoinCoin> bitcoinCoinsForAddress(String input) {
  final lower = input.trim().toLowerCase();
  if (lower.startsWith('bc1')) return const {BitcoinCoin.bitcoin};
  if (lower.startsWith('ltc1')) return const {BitcoinCoin.litecoin};
  if (lower.startsWith('bitcoincash:') || lower.startsWith('bchtest:')) {
    return const {BitcoinCoin.bitcoinCash};
  }
  try {
    final decoded = base58Decode(input.trim());
    if (decoded.length == 25) {
      switch (decoded.first) {
        case 0: // P2PKH — BTC and BCH legacy are byte-identical here
        case 5: // P2SH  — BTC and BCH legacy are byte-identical here
          return const {BitcoinCoin.bitcoin, BitcoinCoin.bitcoinCash};
        case 22: // Dogecoin P2SH
        case 30: // Dogecoin P2PKH
          return const {BitcoinCoin.dogecoin};
        case 48: // Litecoin P2PKH
        case 50: // Litecoin P2SH
          return const {BitcoinCoin.litecoin};
      }
    }
  } catch (_) {
    return const {};
  }
  return const {};
}

@visibleForTesting
SendAddressFamily? sendAddressFamilyForNetworkType(NetworkType? type) {
  switch (type) {
    case NetworkType.solana:
      return SendAddressFamily.solana;
    case NetworkType.evm:
      return SendAddressFamily.ethereum;
    case NetworkType.bitcoin:
      return SendAddressFamily.bitcoin;
    default:
      return null;
  }
}

class SendScreen extends StatefulWidget {
  /// Optional SPL mint to send instead of native SOL. When null the
  /// screen behaves as a SOL transfer (the default).
  final String? mint;

  /// Ticker shown in the AppBar / amount label when [mint] is set.
  final String? symbol;

  /// On-chain decimals for [mint]. Required when [mint] is non-null
  /// — the scale of the amount input depends on it.
  final int? decimals;

  final String? imageUrl;

  const SendScreen({
    super.key,
    this.mint,
    this.symbol,
    this.decimals,
    this.imageUrl,
  });

  @override
  State<SendScreen> createState() => _SendScreenState();
}

bool _verifiedNative(Network? net) {
  if (net == null || net.testNet) return false;
  return switch (net.type) {
    NetworkType.solana => net.chainId == 'mainnet',
    NetworkType.evm => net.chainId == '1',
    NetworkType.bitcoin => const {
      'BTC',
      'BCH',
      'DOGE',
      'LTC',
    }.contains(net.currencySymbol),
    _ => false,
  };
}

class _SendScreenState extends State<SendScreen> {
  final _addrCtrl = TextEditingController();
  final _amountCtrl = TextEditingController();
  bool _sending = false;
  bool _reviewingSend = false;
  bool _loadingMax = false;
  int _maxRequest = 0;
  Object? _error;

  // ENS / SNS resolution state for the recipient field.
  Timer? _resolveDebounce;
  String? _resolvingName;
  String? _resolvedAddress;
  String? _resolvedName;
  String? _resolveError;

  // Currently selected token. A null [_mint] means native SOL; non-null
  // is the SPL mint address. [_symbol] / [_decimals] / [_imageUrl] are
  // mirrored as state so the picker can update them without losing the
  // widget-supplied default.
  String? _mint;
  String _symbol = 'SOL';
  int _decimals = 9;
  String? _imageUrl;

  // Per-unit USD price of the native asset (Solana: the wSOL price from
  // Jupiter; other chains: derived from the native asset's fiat total). SPL /
  // token prices come from each [TokenHolding.priceUsd]. Drives the ~$ estimate
  // of the entered amount shown under the balance. Null until loaded / unknown.
  double? _nativePriceUsd;

  // The current account's network — drives the native asset's symbol/decimals
  // and the per-chain asset key so send is correct on every chain (Phase 5a).
  // Resolved authoritatively in _loadHoldings (the cached value can be stale).
  Network? _net;
  String _nativeSymbol = 'SOL';
  int _nativeDecimals = 9;

  // Tokens to offer in the picker. Solana SPL rows come from the shared
  // BalancesStore (read reactively in build); non-Solana rows are loaded here
  // from libwallet getAssets (chain-aware) into [_holdings], with [_assets]
  // also kept for the native balance.
  List<TokenHolding> _holdings = [];
  Map<String, String> _tokenLogos = const {};
  Set<String> _verifiedTokens = const {};

  bool _isVerified(String? mint) => mint == null
      ? _verifiedNative(_net)
      : _verifiedTokens.contains(
          _net?.type == NetworkType.evm ? mint.toLowerCase() : mint,
        );

  String? get _nativeLogo => _net == null ? null : networkLogoAsset(_net!);
  String? get _selectedImage => _imageUrl ?? _tokenLogos[_mint?.toLowerCase()];
  List<Asset> _assets = const [];
  bool _loadingHoldings = true;
  WalletService? _observedWallet;
  String? _observedContext;
  int _holdingsRequest = 0;
  MaxSendableResult? _maxPlan;
  String? _maxPlanContext;
  String get _sendContext {
    final wallet = _observedWallet;
    return '${wallet?.kind}:${wallet?.currentAccount?.id}:${wallet?.publicKey}:'
        '${wallet?.libwallet.currentNetwork?.id}';
  }

  String get _planContext =>
      '$_sendContext:$_assetKey:${_addrCtrl.text.trim()}';

  void _onWalletContextChanged() {
    if (!mounted || _observedContext == _sendContext) return;
    _observedContext = _sendContext;
    _holdingsRequest++;
    _maxRequest++;
    _maxPlan = null;
    _maxPlanContext = null;
    _amountCtrl.clear();
    setState(() {
      _mint = null;
      _imageUrl = null;
      _tokenLogos = const {};
      _verifiedTokens = const {};
      _holdings = [];
      _assets = [];
      _nativePriceUsd = null;
      _loadingHoldings = true;
      _net = _observedWallet?.libwallet.currentNetwork;
      _error = null;
    });
    _loadHoldings();
  }

  SendAddressFamily _activeFamily(WalletService wallet) {
    return sendAddressFamilyForNetworkType(_net?.type) ??
        sendAddressFamilyForNetworkType(
          wallet.libwallet.currentNetwork?.type,
        ) ??
        sendAddressFamilyForAccountChain(wallet.currentAccount?.chain) ??
        SendAddressFamily.solana;
  }

  @override
  void initState() {
    super.initState();
    _net = context.read<WalletService>().libwallet.currentNetwork;
    _observedWallet = context.read<WalletService>();
    _observedContext = _sendContext;
    _observedWallet!.addListener(_onWalletContextChanged);
    _mint = widget.mint;
    _imageUrl = widget.imageUrl;
    // Safe Solana-first defaults. _loadHoldings resolves the real network and
    // corrects native symbol/decimals per chain before the user can send — the
    // cached network here can be a stale default (Ethereum/18) and must NOT be
    // trusted for amount scaling.
    _symbol = widget.symbol ?? 'SOL';
    _decimals = widget.decimals ?? 9;
    _addrCtrl.addListener(_onAddrChanged);
    // Recompute the ~$ estimate as the amount changes — a listener (not the
    // field's onChanged) so it also fires when MAX sets the text programmatically.
    _amountCtrl.addListener(_onAmountChanged);
    _loadHoldings();
  }

  @override
  void dispose() {
    _observedWallet?.removeListener(_onWalletContextChanged);
    _addrCtrl.removeListener(_onAddrChanged);
    _amountCtrl.removeListener(_onAmountChanged);
    _resolveDebounce?.cancel();
    _addrCtrl.dispose();
    _amountCtrl.dispose();
    super.dispose();
  }

  void _onAmountChanged() {
    _maxRequest++;
    _maxPlan = null;
    _maxPlanContext = null;
    if (mounted) {
      setState(() {
        _error = null;
        _loadingMax = false;
      });
    }
  }

  Future<void> _chooseRecipientAccount() async {
    final wallet = context.read<WalletService>();
    final network = _net;
    if (network == null || _sending) return;
    context.unfocus();
    final sourceId = wallet.currentAccount?.id;
    final recipient = await showSendAccountPicker(context, network: network);
    if (!mounted || recipient == null || _sending) return;
    if (wallet.currentAccount?.id != sourceId || _net?.id != network.id) return;
    _addrCtrl.value = TextEditingValue(
      text: recipient.address,
      selection: TextSelection.collapsed(offset: recipient.address.length),
    );
  }

  Future<void> _loadHoldings() async {
    final wallet = context.read<WalletService>();
    final request = ++_holdingsRequest;
    final source = _sendContext;
    bool isCurrent() =>
        mounted && request == _holdingsRequest && source == _sendContext;
    final addr = wallet.publicKey ?? wallet.currentAccount?.address;
    if (addr == null) {
      if (mounted) setState(() => _loadingHoldings = false);
      return;
    }
    // Resolve the REAL active network before deriving native decimals/symbol or
    // the asset key — the cached value can be a stale default and mis-scale the
    // amount (a SOL send scaled by 18 instead of 9).
    final net =
        await wallet.libwallet.refreshCurrentNetwork() ??
        wallet.libwallet.currentNetwork;
    if (!isCurrent()) return;
    final type = net?.type.name ?? 'solana';
    final isSolana = type == 'solana';
    // Per-family fallback used until/unless the native asset's own decimals are
    // available. The authoritative source is the native Asset's Amount.exp
    // (resolved from getAssets below for non-Solana); Network.currencyDecimals
    // is deliberately NOT used (it can report 18 for Solana on a stale net).
    final fallbackDec = nativeDecimalsForType(type);
    final fallbackSym = isSolana
        ? 'SOL'
        : (net != null && net.currencySymbol.isNotEmpty
              ? net.currencySymbol
              : 'ETH');
    // Apply the resolved native metadata; update the live selection too when
    // it's the native asset (not a caller-specified token).
    void applyNative(int dec, String sym, VoidCallback rest) {
      setState(() {
        _net = net;
        _nativeSymbol = sym;
        _nativeDecimals = dec;
        if (widget.mint == null && _mint == null) {
          _symbol = sym;
          _decimals = dec;
        }
        rest();
      });
    }

    try {
      if (isSolana) {
        // Solana: SPL rows come from the shared BalancesStore (kept fresh by
        // the balance poller); build reads store.holdings. Native SOL is 9
        // decimals (the fallback constant is authoritative here). The wSOL
        // price is fetched for the native-send USD estimate (SPL rows carry
        // their own priceUsd from the store).
        final solPrice = (await JupiterService().fetchTokenPrices([
          wsolMint,
        ]))[wsolMint];
        if (!isCurrent()) return;
        applyNative(fallbackDec, fallbackSym, () {
          _nativePriceUsd = solPrice;
          _loadingHoldings = false;
          // If opened for a specific SPL mint, pull its imageUrl from the
          // store's holdings so the selector chip shows a proper logo.
          if (_mint != null && _imageUrl == null) {
            for (final h in context.read<BalancesStore>().holdings) {
              if (h.mint == _mint) {
                _imageUrl = h.imageUrl;
                break;
              }
            }
          }
        });
      } else {
        // Non-Solana tokens come from libwallet. For Ethereum mainnet, the
        // shared wallet snapshot also supplies the native ETH RPC balance.
        final isEthereumMainnet =
            wallet.kind == WalletKind.inapp &&
            net?.type == NetworkType.evm &&
            net?.chainId == '1';
        if (isEthereumMainnet) await wallet.refreshBalances();
        final assets = isEthereumMainnet
            ? wallet.assets
            : await wallet.libwallet.getAssets();
        if (!isCurrent()) return;
        Asset? nativeAsset;
        for (final a in assets) {
          if (a.isNative && (net == null || assetBelongsToNetwork(a, net))) {
            nativeAsset = a;
            break;
          }
        }
        final dec = nativeAsset?.amount.exp ?? fallbackDec;
        final sym = (nativeAsset != null && nativeAsset.symbol.isNotEmpty)
            ? nativeAsset.symbol
            : fallbackSym;
        // Per-unit native price from the native asset's fiat total ÷ balance.
        final nativeUi = nativeAsset?.amount.toDouble() ?? 0;
        final nativeFiat = nativeAsset?.fiatAmount?.toDouble();
        final nativePrice =
            _positivePrice(nativeAsset?.fiatQuote?.price) ??
            _positivePrice(
              nativeFiat != null && nativeUi > 0 ? nativeFiat / nativeUi : null,
            ) ??
            (isEthereumMainnet
                ? wallet.ethPriceUsd
                : wallet.bitcoinFamilyPriceUsd);
        applyNative(dec, sym, () {
          _assets = assets;
          _nativePriceUsd = nativePrice;
          _holdings = [
            for (final a in assets)
              if (!a.isNative && (net == null || assetBelongsToNetwork(a, net)))
                TokenHolding(
                  mint: mintFromAssetKey(a.key),
                  symbol: a.symbol.isNotEmpty ? a.symbol : a.name,
                  name: a.name,
                  balance: a.amount.value,
                  decimals: a.amount.exp,
                  uiBalance: a.amount.toDouble(),
                  valueUsd: a.fiatAmount?.toDouble(),
                ),
          ];
          _loadingHoldings = false;
        });
        if (net?.type == NetworkType.evm) {
          final logos = await wallet.libwallet.curatedTokenLogos(
            network: '${net!.type.name}.${net.chainId}',
          );
          if (isCurrent()) setState(() => _tokenLogos = logos);
        }
      }
      if (net != null &&
          !net.testNet &&
          isCurrent() &&
          (net.type == NetworkType.evm || net.type == NetworkType.solana)) {
        final verified = await wallet.libwallet.verifiedCuratedTokenAddresses(
          network: '${net.type.name}.${net.chainId}',
        );
        if (isCurrent()) {
          setState(
            () => _verifiedTokens = net.type == NetworkType.evm
                ? verified.map((mint) => mint.toLowerCase()).toSet()
                : verified,
          );
        }
      }
    } catch (e) {
      if (!isCurrent()) return;
      setState(() => _loadingHoldings = false);
      debugPrint('[send] holdings load failed: $e');
    }
  }

  /// UI balance of the current account's native asset, per chain. Solana uses
  /// the cached SOL balance (populated before getAssets returns); other chains
  /// read the native entry from getAssets.
  double _nativeUiBalance(WalletService wallet) {
    final net = _net;
    if (wallet.kind == WalletKind.mwa ||
        net == null ||
        net.type == NetworkType.solana) {
      return wallet.solBalance.toDouble() / 1e9;
    }
    if (net.type == NetworkType.evm && net.chainId == '1') {
      final ethWei = wallet.ethBalanceWei;
      if (ethWei != null) return ethWei.toDouble() / 1e18;
    }
    for (final a in _assets) {
      if (a.isNative && assetBelongsToNetwork(a, net)) {
        return a.amount.toDouble();
      }
    }
    return 0;
  }

  String? get _nativeBitcoinDisplayBalance {
    final net = _net;
    if (net == null ||
        net.type != NetworkType.bitcoin ||
        _nativeSymbol != 'BTC') {
      return null;
    }
    final balance = _assets
        .where((asset) => asset.isNative && assetBelongsToNetwork(asset, net))
        .firstOrNull
        ?.amount;
    return formatSpecialAssetAmount(
      balance?.value ?? BigInt.zero,
      balance?.exp ?? 8,
      bitcoinNativeAssetId,
    );
  }

  void _selectToken({
    required String? mint,
    required String symbol,
    required int decimals,
    String? imageUrl,
  }) {
    if (mint == _mint) return;
    setState(() {
      _mint = mint;
      _symbol = symbol;
      _decimals = decimals;
      _imageUrl = imageUrl;
      _amountCtrl.clear();
      _error = null;
    });
  }

  Future<void> _openTokenPicker(List<TokenHolding> holdings) async {
    if (_sending) return;
    final wallet = context.read<WalletService>();
    final activeFamily = _activeFamily(wallet);
    final isSolana = activeFamily == SendAddressFamily.solana;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.tibaneColors.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => _SendTokenPicker(
        holdings: holdings,
        loading: _loadingHoldings,
        nativeSymbol: _nativeSymbol,
        nativeName: isSolana ? 'Solana' : (_net?.name ?? _nativeSymbol),
        nativeDecimals: _nativeDecimals,
        nativeUiBalance: _nativeUiBalance(wallet),
        formattedNativeBalance: _nativeBitcoinDisplayBalance,
        nativeIconMint: isSolana ? wsolMint : '',
        nativeIconAsset: _nativeLogo,
        tokenLogos: _tokenLogos,
        isVerified: _isVerified,
        selectedMint: _mint,
        onSelect: (mint, symbol, decimals, imageUrl) {
          Navigator.pop(ctx);
          _selectToken(
            mint: mint,
            symbol: symbol,
            decimals: decimals,
            imageUrl: imageUrl,
          );
        },
      ),
    );
  }

  void _onAddrChanged() {
    _maxRequest++;
    _maxPlan = null;
    _maxPlanContext = null;
    setState(() {
      _error = null;
      _loadingMax = false;
    });
    final raw = _addrCtrl.text.trim();
    // Only resolve when the input looks like a name (contains a dot and
    // isn't already a base58/0x-shaped address). Solana addresses are
    // 32-44 chars and don't contain dots, so a "." is a robust signal.
    final looksLikeName =
        raw.contains('.') && !raw.startsWith('0x') && raw.length < 64;
    if (!looksLikeName) {
      _resolveDebounce?.cancel();
      setState(() {
        _resolvingName = null;
        _resolvedAddress = null;
        _resolvedName = null;
        _resolveError = null;
      });
      return;
    }
    if (raw == _resolvedName || raw == _resolvingName) return;
    _resolveDebounce?.cancel();
    _resolveDebounce = Timer(const Duration(milliseconds: 350), () {
      _resolveName(raw);
    });
  }

  Future<void> _resolveName(String name) async {
    setState(() {
      _resolvingName = name;
      _resolvedAddress = null;
      _resolvedName = null;
      _resolveError = null;
    });
    try {
      final wallet = context.read<WalletService>();
      final client = await wallet.libwallet.ensureClient();
      final r = await client.names.resolve(name);
      if (!mounted) return;
      // Only commit the result if the input is still the name we resolved
      // — otherwise the user kept typing and we should drop this answer.
      if (_addrCtrl.text.trim() != name) return;
      setState(() {
        _resolvingName = null;
        _resolvedName = name;
        _resolvedAddress = r.address;
      });
    } catch (e) {
      logError('[Send._resolveName] resolve "$name" error: $e');
      if (!mounted) return;
      if (_addrCtrl.text.trim() != name) return;
      setState(() {
        _resolvingName = null;
        _resolveError = context.l10n.sendResolveNameError(name);
      });
    }
  }

  String _recipientAddressForValidation() {
    final typed = _addrCtrl.text.trim();
    if (typed == _resolvedName && _resolvedAddress != null) {
      return _resolvedAddress!;
    }
    return typed;
  }

  String _familyLabel(AppLocalizations l10n, SendAddressFamily family) {
    switch (family) {
      case SendAddressFamily.solana:
        return l10n.sendNetworkSolana;
      case SendAddressFamily.ethereum:
        return l10n.sendNetworkEthereum;
      case SendAddressFamily.bitcoin:
        return l10n.sendNetworkBitcoin;
    }
  }

  String _recipientHelper(AppLocalizations l10n, SendAddressFamily family) {
    switch (family) {
      case SendAddressFamily.solana:
        return l10n.sendRecipientHelperSolana;
      case SendAddressFamily.ethereum:
        return l10n.sendRecipientHelperEthereum;
      case SendAddressFamily.bitcoin:
        return l10n.sendRecipientHelperNetwork(_activeNetworkName(l10n));
    }
  }

  String _activeNetworkName(AppLocalizations l10n) {
    final net = _net;
    if (net != null && net.name.isNotEmpty) return net.name;
    final current = context.read<WalletService>().currentAccount;
    return current?.networkName ??
        current?.networkSymbol ??
        _familyLabel(l10n, SendAddressFamily.bitcoin);
  }

  String? _recipientNetworkWarning(
    AppLocalizations l10n,
    SendAddressFamily activeFamily,
  ) {
    final recipient = _recipientAddressForValidation();
    final detected = detectSendAddressFamily(recipient);
    // Cross-family mismatch (e.g. a Solana address on an Ethereum account).
    if (detected != null && detected != activeFamily) {
      return l10n.sendRecipientWrongNetwork(
        _familyLabel(l10n, detected),
        activeFamily == SendAddressFamily.bitcoin
            ? _activeNetworkName(l10n)
            : _familyLabel(l10n, activeFamily),
      );
    }
    // Within the Bitcoin family (BTC/BCH/DOGE/LTC all map to one
    // SendAddressFamily.bitcoin) the family check can't tell the coins apart.
    // Guard at the coin level: block a recipient that is provably a *different*
    // bitcoin-family coin than the active account. The BTC/BCH legacy pair is
    // byte-identical and stays ambiguous — left to the server's validate.
    final activeCoin = bitcoinCoinForChain(
      context.read<WalletService>().currentAccount?.chain,
    );
    if (activeCoin != null) {
      final possible = bitcoinCoinsForAddress(recipient);
      if (possible.isNotEmpty && !possible.contains(activeCoin)) {
        return l10n.sendRecipientWrongNetwork(
          chainLabel(_chainForBitcoinCoin(possible.first)),
          _activeNetworkName(l10n),
        );
      }
    }
    return null;
  }

  Future<void> _setMax() async {
    final wallet = context.read<WalletService>();
    final sourceId = wallet.currentAccount?.id;
    final asset = _assetKey;
    final recipient = _recipientAddressForValidation();
    final request = ++_maxRequest;
    bool isCurrent() =>
        mounted &&
        request == _maxRequest &&
        wallet.currentAccount?.id == sourceId &&
        _assetKey == asset &&
        _recipientAddressForValidation() == recipient;
    setState(() {
      _error = null;
      _loadingMax = true;
    });
    try {
      if (_mint != null) {
        final holdings = _activeFamily(wallet) == SendAddressFamily.solana
            ? context.read<BalancesStore>().holdings
            : _holdings;
        final holding = holdings.where((h) => h.mint == _mint).firstOrNull;
        if (holding != null) {
          _amountCtrl.text = formatExactTokenAmount(
            holding.balance,
            holding.decimals,
          );
          return;
        }
      }
      final result = await wallet.libwallet.maxSendable(
        to: recipient.isNotEmpty ? recipient : null,
        asset: asset,
      );
      if (!isCurrent()) return;
      // result.max is an Amount scaled by the asset's decimals.
      _amountCtrl.text = formatExactTokenAmount(
        result.max.value,
        result.max.exp,
      );
      if (result.chain == 'bitcoin') {
        _maxPlan = result;
        _maxPlanContext = _planContext;
      }
    } catch (e) {
      logError('[Send._setMax] max sendable error: $e');
      if (!isCurrent()) return;
      setState(() => _error = context.l10n.sendMaxAmountUnavailable);
    } finally {
      if (isCurrent()) setState(() => _loadingMax = false);
    }
  }

  /// Asset key passed to libwallet for the selected token, derived per chain
  /// (`<type>.<chainId>.<mint>`); null for the native path. See [sendAssetKey].
  String? get _assetKey => sendAssetKey(
    mint: _mint,
    networkType: _net?.type.name ?? 'solana',
    chainId: _net?.chainId ?? 'mainnet',
  );

  Future<void> _send() async {
    if (_reviewingSend) return;
    _reviewingSend = true;
    try {
      await _reviewAndSend();
    } finally {
      _reviewingSend = false;
    }
  }

  Future<void> _reviewAndSend() async {
    final wallet = context.read<WalletService>();
    if (_sending || _loadingHoldings) return;
    final sourceContext = _sendContext;
    final formContext = _planContext;
    final typedAmount = _amountCtrl.text;
    final asset = _assetKey;
    final sourceId = wallet.libwallet.accountId;
    final sourceAddress = wallet.currentAccount?.address ?? wallet.publicKey;
    final receiptNetwork = _net;
    final receiptSymbol = _symbol;
    final networkId = _net?.id;
    final addr = _recipientAddressForValidation();
    bool isCurrent() =>
        mounted &&
        sourceContext == _sendContext &&
        sourceId == wallet.libwallet.accountId &&
        networkId == _net?.id &&
        addr == _recipientAddressForValidation() &&
        formContext == _planContext &&
        typedAmount == _amountCtrl.text;
    final activeFamily = _activeFamily(wallet);
    final networkWarning = _recipientNetworkWarning(context.l10n, activeFamily);
    if (networkWarning != null) {
      setState(() => _error = networkWarning);
      return;
    }
    final typed = _addrCtrl.text.trim();
    // Reject anything that isn't a recognizable address for a supported chain.
    // (Replaces a `length < 32` heuristic that false-rejected short legacy
    // Bitcoin P2PKH addresses.) The server's validate is the authoritative
    // network-specific check.
    if (detectSendAddressFamily(addr) == null) {
      setState(() => _error = context.l10n.sendInvalidRecipient);
      return;
    }
    final raw = parseTokenAmount(_amountCtrl.text, _decimals);
    if (raw == null || raw <= BigInt.zero) {
      setState(() => _error = context.l10n.sendInvalidAmount);
      return;
    }
    final amount = Amount(raw, _decimals);
    final maxPlan = _maxPlanContext == _planContext ? _maxPlan : null;

    // Pre-flight: simulate before asking for the password / FaceID. This
    // catches "recipient_new_account" rent advice, "will revert" failures,
    // and surfaces the predicted balance changes to the user before any
    // keys come out.
    setState(() {
      _sending = true;
      _error = null;
    });
    TransactionSimulation? sim;
    try {
      sim = await wallet.libwallet.simulateSend(
        to: addr,
        amount: amount,
        asset: asset,
        maxPlan: maxPlan,
      );
    } catch (e) {
      logError('[Send._send] simulate error: $e');
      if (!mounted) return;
      setState(() {
        _sending = false;
        if (isCurrent()) _error = WalletError.from(e);
      });
      return;
    }
    // This lookup uses the same resolved payee as the simulation. It is
    // local to libwallet and does not disclose the destination to a service.
    RecipientCheck? recipient;
    if (isCurrent()) {
      try {
        final client = await wallet.libwallet.ensureClient();
        recipient = await client.recipients.check(
          addr,
          account: sourceId,
          network: networkId,
        );
      } catch (_) {
        // The sheet reports unavailable history and keeps simulation warnings.
      }
    }
    if (!isCurrent()) {
      if (mounted) setState(() => _sending = false);
      return;
    }
    setState(() => _sending = false);
    // Keep a resolved .sol / .eth name alongside its destination address.
    final recipientName = (typed == _resolvedName && _resolvedAddress != null)
        ? _resolvedName
        : null;
    final approved = await _showReviewSheet(
      addr,
      amount,
      sim,
      recipientName,
      recipient,
    );
    if (approved != true || !mounted || !isCurrent()) return;

    // Authorize the spend via the per-transaction sign sheet. In-app wallets
    // sign losslessly (no app-level unlock); MWA uses the swap-first layout and
    // never reaches this screen.
    final keys = await collectSigningKeys(context, transactionReviewed: true);
    if (keys == null) return; // cancelled / unsignable
    if (!isCurrent()) return;

    setState(() {
      _sending = true;
      _error = null;
    });

    try {
      final tx = await wallet.libwallet.sendWithKeys(
        to: addr,
        amount: amount,
        asset: asset,
        keys: keys,
        maxPlan: maxPlan,
        reviewed: sim,
        expectedAccountId: sourceId,
        expectedNetworkId: networkId,
      );
      if (!mounted) return;
      _amountCtrl.clear();
      // One post-tx trigger through the store: refreshes the dashboard's token
      // list + headline now and on the confirmation schedule, and (Solana)
      // confirms on-chain then reloads until the balance settles.
      context.read<BalancesStore>().onTxCommitted(tx.hash);
      // Replace the form with a full-screen success view (From / To / tx +
      // explorer link). Its own buttons own the return navigation.
      _showSuccessScreen(
        from: sourceAddress,
        to: addr,
        hash: tx.hash,
        network: receiptNetwork,
        symbol: receiptSymbol,
      );
    } catch (e) {
      logError('[Send._send] send error: $e');
      if (!mounted) return;
      setState(() => _error = WalletError.from(e));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  /// Full-screen success view shown after a broadcast. Replaces the send form
  /// so the app-bar back arrow returns to wherever send was launched from;
  /// "Back to home" pops the tab stack to the dashboard.
  void _showSuccessScreen({
    required String? from,
    required String to,
    required String? hash,
    required Network? network,
    required String symbol,
  }) {
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) => SendSuccessScreen(
          symbol: symbol,
          fromAddress: from,
          toAddress: to,
          txHash: hash,
          net: network,
        ),
      ),
    );
  }

  Future<bool?> _showReviewSheet(
    String to,
    Amount amount,
    TransactionSimulation sim,
    String? recipientName,
    RecipientCheck? recipient,
  ) {
    final wallet = context.read<WalletService>();
    final activeFamily = _activeFamily(wallet);
    final isSolana = activeFamily == SendAddressFamily.solana;
    final network = _net;
    final price = network?.testNet == true
        ? null
        : _positivePrice(_nativePriceUsd) ??
              _positivePrice(switch (network?.type) {
                NetworkType.evm => wallet.ethPriceUsd,
                NetworkType.bitcoin => wallet.bitcoinFamilyPriceUsd,
                _ => null,
              });
    final fee = sim.fee;
    final amountPrice = _mint == null
        ? price
        : _selectedPriceUsd(
            isSolana ? context.read<BalancesStore>().holdings : _holdings,
          );
    final spotQuote =
        price == null &&
            network != null &&
            !network.testNet &&
            fee != null &&
            !fee.isMax &&
            fee.value > BigInt.zero
        ? wallet.getNativeSpotPriceUsd(network).catchError((Object _) => null)
        : null;
    return showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.tibaneColors.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SendReviewSheet(
        to: to,
        recipientName: recipientName,
        recipient: recipient,
        amountUi: amount.toDouble(),
        amountPriceUsd: amountPrice,
        exactAmount: formatExactTokenAmount(amount.value, amount.exp),
        symbol: _symbol,
        decimals: _decimals,
        imageUrl: _selectedImage,
        verified: _isVerified(_mint),
        iconMint: _mint ?? (isSolana ? wsolMint : ''),
        net: network,
        sim: sim,
        nativePriceUsd: price,
        nativeSpotQuote: spotQuote,
      ),
    );
  }

  /// Display balance for the native asset or the selected token's holding.
  String? _selectedBalance(WalletService wallet, List<TokenHolding> holdings) {
    if (_mint == null) {
      return _nativeBitcoinDisplayBalance ??
          _fmtBalance(_nativeUiBalance(wallet));
    }
    for (final h in holdings) {
      if (h.mint == _mint) {
        return formatSpecialAssetAmount(h.balance, h.decimals, h.mint) ??
            _fmtBalance(h.uiBalance);
      }
    }
    return null;
  }

  String _fmtBalance(double b) {
    if (b >= 1e6) return '${(b / 1e6).toStringAsFixed(2)}M';
    if (b >= 1e3) return '${(b / 1e3).toStringAsFixed(2)}K';
    final s = b.toStringAsFixed(b >= 1 ? 4 : 6);
    return s.contains('.')
        ? s.replaceAll(RegExp(r'0+$'), '').replaceAll(RegExp(r'\.$'), '')
        : s;
  }

  /// Per-unit USD price of the selected token, or null when unknown. Native
  /// uses [_nativePriceUsd]; an SPL / token uses its holding via
  /// [holdingUnitPriceUsd].
  double? _selectedPriceUsd(List<TokenHolding> holdings) {
    if (_mint == null) return _nativePriceUsd;
    for (final h in holdings) {
      if (h.mint != _mint) continue;
      return holdingUnitPriceUsd(
        priceUsd: h.priceUsd,
        valueUsd: h.valueUsd,
        uiBalance: h.uiBalance,
      );
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final wallet = context.watch<WalletService>();
    final store = context.watch<BalancesStore>();
    final activeFamily = _activeFamily(wallet);
    final isSolana = activeFamily == SendAddressFamily.solana;
    final recipientNetworkWarning = _recipientNetworkWarning(
      l10n,
      activeFamily,
    );
    // Solana SPL rows come from the shared store; non-Solana tokens are the
    // getAssets-derived rows loaded locally in _loadHoldings.
    final holdings = isSolana ? store.holdings : _holdings;
    final selectedBalance = _selectedBalance(wallet, holdings);
    final price = _net?.testNet == true
        ? null
        : _positivePrice(_selectedPriceUsd(holdings));
    final amountUi = parseAmount(_amountCtrl.text);
    final usdValue = (price != null && amountUi != null)
        ? _positivePrice(amountUi * price)
        : null;
    return Scaffold(
      backgroundColor: context.tibaneColors.background,
      appBar: AppBar(title: Text(l10n.sendTitle(_symbol))),
      body: SafeArea(
        child: KeyboardSafeForm(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _TokenSelector(
                iconMint: _mint ?? (isSolana ? wsolMint : ''),
                symbol: _symbol,
                imageUrl: _selectedImage,
                assetPath: _mint == null ? _nativeLogo : null,
                verified: _isVerified(_mint),
                loading: _loadingHoldings,
                onTap: _sending ? null : () => _openTokenPicker(holdings),
              ),
              const SizedBox(height: 16),
              TextField(
                key: const Key('send-recipient-input'),
                controller: _addrCtrl,
                enabled: !_sending,
                autocorrect: false,
                onTapOutside: (_) => context.unfocus(),
                decoration: InputDecoration(
                  labelText: l10n.sendRecipientLabel,
                  labelStyle: TextStyle(color: context.tibaneColors.textMuted),
                  helperText: _recipientHelper(l10n, activeFamily),
                  suffixIcon: IconButton(
                    icon: const Icon(Icons.paste, size: 18),
                    tooltip: l10n.sendChooseAccount,
                    onPressed: _sending || _loadingHoldings || _net == null
                        ? null
                        : _chooseRecipientAccount,
                  ),
                ),
              ),
              if (_resolvingName != null) ...[
                const SizedBox(height: 6),
                Row(
                  children: [
                    SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.5,
                        color: context.tibaneColors.textMuted,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      l10n.sendResolvingName(_resolvingName!),
                      style: TextStyle(
                        color: context.tibaneColors.textMuted,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ] else if (recipientNetworkWarning != null) ...[
                const SizedBox(height: 6),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.warning_amber_rounded,
                      color: context.tibaneColors.warning,
                      size: 15,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        recipientNetworkWarning,
                        style: TextStyle(
                          color: context.tibaneColors.warning,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ],
                ),
              ] else if (_resolvedAddress != null) ...[
                const SizedBox(height: 6),
                Row(
                  children: [
                    Icon(
                      Icons.check_circle,
                      color: context.tibaneColors.cyan,
                      size: 14,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        _resolvedAddress!,
                        overflow: TextOverflow.ellipsis,
                        style: context.tibaneMono(
                          fontSize: 12,
                          color: context.tibaneColors.textMuted,
                        ),
                      ),
                    ),
                  ],
                ),
              ] else if (_resolveError != null) ...[
                const SizedBox(height: 6),
                Text(
                  _resolveError!,
                  style: TextStyle(
                    color: context.tibaneColors.error,
                    fontSize: 12,
                  ),
                ),
              ],
              const SizedBox(height: 16),
              TextField(
                key: const Key('send-amount-input'),
                controller: _amountCtrl,
                enabled: !_sending,
                onTapOutside: (_) => context.unfocus(),
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: InputDecoration(
                  labelText: l10n.sendAmountLabel(_symbol),
                  labelStyle: TextStyle(color: context.tibaneColors.textMuted),
                  suffixIconConstraints: const BoxConstraints.tightFor(
                    width: 64,
                    height: 48,
                  ),
                  suffixIcon: TextButton(
                    onPressed: _sending || _loadingMax ? null : _setMax,
                    child: _loadingMax
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Text(
                            l10n.sendMax,
                            style: const TextStyle(fontSize: 12),
                          ),
                  ),
                ),
              ),
              if (selectedBalance != null) ...[
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerRight,
                  child: Text(
                    l10n.sendBalanceLabel(selectedBalance, _symbol),
                    style: TextStyle(
                      color: context.tibaneColors.textMuted,
                      fontSize: 12,
                    ),
                  ),
                ),
              ],
              if (usdValue != null) ...[
                const SizedBox(height: 2),
                Align(
                  alignment: Alignment.centerRight,
                  child: Text(
                    '≈ ${formatSendUsd(usdValue)}',
                    style: TextStyle(
                      color: context.tibaneColors.textDim,
                      fontSize: 12,
                    ),
                  ),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 12),
                if (_error case final WalletError error)
                  walletErrorCard(
                    error,
                    onRetry:
                        error.key == WalletErrorKey.sendSimulationRpcUnavailable
                        ? _send
                        : null,
                  )
                else
                  Text(
                    _error.toString(),
                    style: TextStyle(
                      color: context.tibaneColors.error,
                      fontSize: 13,
                    ),
                  ),
              ],
              const Spacer(),
              FilledButton(
                onPressed: _sending || recipientNetworkWarning != null
                    ? null
                    : _send,
                style: FilledButton.styleFrom(
                  backgroundColor: context.tibaneColors.orange,
                  foregroundColor: TibaneColors.black,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
                child: Text(
                  _sending ? l10n.sendSending : l10n.sendButton,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Pre-broadcast review of an outgoing transfer. Leads with the token, the
/// amount, the recipient, and the network — then surfaces what libwallet's
/// `Transaction:simulate` predicts (will-revert flag, recipient rent, etc.)
/// before the user is asked to authenticate the send.
class SendReviewSheet extends StatelessWidget {
  final String? exactAmount;
  final String to;

  /// Resolved .sol / .eth name shown above its destination address.
  final String? recipientName;
  final RecipientCheck? recipient;
  final double amountUi;
  final double? amountPriceUsd;
  final String symbol;
  final int decimals;

  /// Token-logo inputs, mirrored from the send screen so the review icon
  /// matches the selector (network `imageUrl` first, then bundled/mint logo).
  final String? imageUrl;
  final String iconMint;

  /// Active network — drives the "Network" card name + chain badge.
  final Network? net;
  final TransactionSimulation sim;
  final double? nativePriceUsd;
  final Future<double?>? nativeSpotQuote;
  final bool? verified;

  String? get _nativeIconAsset =>
      iconMint.isEmpty && net != null ? networkLogoAsset(net!) : null;

  const SendReviewSheet({
    super.key,
    this.exactAmount,
    required this.to,
    required this.recipientName,
    this.recipient,
    required this.amountUi,
    this.amountPriceUsd,
    required this.symbol,
    required this.decimals,
    required this.imageUrl,
    required this.iconMint,
    required this.net,
    required this.sim,
    this.nativePriceUsd,
    this.nativeSpotQuote,
    this.verified,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final warnings = [...sim.warnings, ...?recipient?.warnings];
    final denylisted =
        recipient?.denylisted == true ||
        warnings.any((w) => w.code == 'recipient_denylisted');
    final blocking =
        sim.willRevert || denylisted || warnings.any((w) => w.isBlocking);
    final amountUsd = net?.testNet == true
        ? null
        : _positivePrice(amountUi * (amountPriceUsd ?? 0));
    final amountText =
        '${exactAmount ?? formatSendAmountGrouped(amountUi, decimals)} $symbol';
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
            Text(l10n.sendReviewTitle, style: context.textTheme.titleLarge),
            const SizedBox(height: 6),
            Text(
              l10n.sendReviewSubtitle,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: context.tibaneColors.textMuted,
                fontSize: 13 * 1.15,
              ),
            ),
            const SizedBox(height: 28),
            // Token logo with a soft brand glow.
            Container(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(
                    color: context.tibaneColors.orange.withValues(alpha: 0.28),
                    blurRadius: 44,
                    spreadRadius: 2,
                  ),
                ],
              ),
              child: TokenIcon(
                assetPath: _nativeIconAsset,
                imageUrl: imageUrl,
                mint: iconMint,
                symbol: symbol,
                size: 72,
              ),
            ),
            const SizedBox(height: 18),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Flexible(
                  child: Text(
                    amountText,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: context.tibaneColors.text,
                      fontSize: 30,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0,
                    ),
                  ),
                ),
                if (verified ??
                    ((iconMint.isEmpty || iconMint == wsolMint) &&
                        _verifiedNative(net))) ...[
                  const SizedBox(width: 5),
                  const VerifiedTokenBadge(),
                ],
              ],
            ),
            if (amountUsd != null)
              Text(
                amountUsd < 0.01
                    ? formatSendUsd(amountUsd)
                    : '≈ ${formatSendUsd(amountUsd)}',
                key: const Key('send-review-amount-usd'),
                style: context.tibaneMono(
                  fontSize: 14,
                  color: context.tibaneColors.textMuted,
                ),
              ),
            const SizedBox(height: 24),
            Text(
              l10n.labelTo,
              style: TextStyle(
                color: context.tibaneColors.textMuted,
                fontSize: 13 * 1.3,
              ),
            ),
            const SizedBox(height: 8),
            if (recipientName != null) ...[
              Text(
                recipientName!,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: context.tibaneColors.text,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
            ],
            Text(
              to,
              textAlign: TextAlign.center,
              style: context
                  .tibaneMono(
                    fontSize: 13 * 1.25 * 1.15,
                    color: context.tibaneColors.text,
                  )
                  .copyWith(fontWeight: FontWeight.w500, letterSpacing: 0),
            ),
            const SizedBox(height: 10),
            SendRecipientStatus(
              check: recipient,
              denylisted: denylisted,
              firstTime:
                  recipient?.historyCovered != false &&
                  (recipient?.firstTime == true ||
                      warnings.any((w) => w.code == 'recipient_first_time')),
            ),
            const SizedBox(height: 22),
            if (net != null) _networkCard(context, net!, l10n),
            if (sim.transferFee case final fee? when !fee.isZero) ...[
              _tokenAmountRow(context, l10n.sendTokenTransferFee, fee),
              if (sim.recipientAmount case final received?)
                _tokenAmountRow(context, l10n.sendRecipientAmount, received),
            ],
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
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          _networkFeeText(l10n),
                          key: const Key('send-review-network-fee'),
                          textAlign: TextAlign.right,
                          style: context.tibaneMono(fontSize: 13),
                        ),
                        if (nativeSpotQuote case final quote?)
                          FutureBuilder<double?>(
                            future: quote,
                            builder: (context, snapshot) =>
                                _feeUsd(context, snapshot.data),
                          )
                        else
                          _feeUsd(context, nativePriceUsd),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            if (sim.willRevert) ...[
              const SizedBox(height: 14),
              _warning(
                context.tibaneColors.error,
                Icons.error_outline,
                l10n.sendSimWillFail(sim.revertReason ?? l10n.sendUnknownError),
              ),
            ],
            // The local check and simulation can report the same advisory.
            // The status panel renders known recipient details once, in full.
            for (final w in warnings.where(
              (w) => switch (w.code) {
                'recipient_new_account' => w.isBlocking,
                'recipient_first_time' => w.isBlocking,
                'recipient_denylisted' => false,
                'recipient_lookalike' =>
                  recipient?.isLookalike != true || w.isBlocking,
                _ => true,
              },
            )) ...[
              const SizedBox(height: 10),
              _warning(
                w.severity == 'block'
                    ? context.tibaneColors.error
                    : (w.severity == 'info'
                          ? context.tibaneColors.textMuted
                          : context.tibaneColors.warning),
                w.severity == 'block'
                    ? Icons.error_outline
                    : Icons.warning_amber_rounded,
                w.code == 'recipient_no_checksum'
                    ? l10n.sendRecipientNoChecksum
                    : w.message.isNotEmpty
                    ? w.message
                    : w.code,
              ),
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
                    onPressed: blocking
                        ? null
                        : () => Navigator.pop(context, true),
                    style: FilledButton.styleFrom(
                      backgroundColor: context.tibaneColors.orange,
                      foregroundColor: TibaneColors.black,
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    child: Text(
                      blocking ? l10n.sendCannotSend : l10n.actionConfirm,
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

  Widget _tokenAmountRow(BuildContext context, String label, Amount amount) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 0),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                color: context.tibaneColors.textMuted,
                fontSize: 13,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Flexible(
            child: Text(
              '${formatExactTokenAmount(amount.value, amount.exp)} $symbol',
              textAlign: TextAlign.right,
              style: context.tibaneMono(fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }

  String _networkFeeText(AppLocalizations l10n) {
    final estimated = sim.fee;
    final currency =
        net?.currencySymbol ?? (sim.chain == 'solana' ? 'SOL' : '');
    if (estimated == null ||
        estimated.isMax ||
        estimated.value.isNegative ||
        currency.isEmpty) {
      return l10n.sendFeeUnavailable;
    }
    return '${formatExactTokenAmount(estimated.value, estimated.exp)} $currency';
  }

  Widget _feeUsd(BuildContext context, double? price) {
    final fee = sim.fee;
    final spot = _positivePrice(price);
    if (net?.testNet == true ||
        fee == null ||
        fee.isMax ||
        fee.value <= BigInt.zero ||
        spot == null) {
      return nativeSpotQuote == null
          ? const SizedBox.shrink()
          : const SizedBox(height: 18);
    }
    final usd = fee.toDouble() * spot;
    if (!usd.isFinite || usd <= 0) return const SizedBox.shrink();
    final formatted = formatSendUsd(usd);
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Text(
        usd < 0.01 ? formatted : '≈ $formatted',
        key: const Key('send-review-network-fee-usd'),
        textAlign: TextAlign.right,
        style: context.tibaneMono(
          fontSize: 12,
          color: context.tibaneColors.textMuted,
        ),
      ),
    );
  }

  Widget _networkCard(
    BuildContext context,
    Network net,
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
          TokenIcon(
            assetPath: _nativeIconAsset,
            imageUrl: imageUrl,
            mint: iconMint,
            symbol: symbol,
            size: 32,
          ),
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
          if (logoAsset != null)
            TokenIcon(
              key: const Key('send-review-network-logo'),
              assetPath: logoAsset,
              symbol: net.currencySymbol,
              size: 22,
            ),
        ],
      ),
    );
  }

  Widget _warning(Color color, IconData icon, String text) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, color: color, size: 16),
        const SizedBox(width: 8),
        Expanded(
          child: Text(text, style: TextStyle(color: color, fontSize: 12)),
        ),
      ],
    );
  }
}

/// Transfer receipt. Pending is kept distinct from on-chain success or failure.
class SendSuccessScreen extends StatefulWidget {
  final String symbol;

  final String? fromAddress;
  final String toAddress;
  final String? txHash;
  final Network? net;

  const SendSuccessScreen({
    super.key,
    required this.symbol,
    required this.fromAddress,
    required this.toAddress,
    required this.txHash,
    required this.net,
  });

  @override
  State<SendSuccessScreen> createState() => _SendSuccessScreenState();
}

class _SendSuccessScreenState extends State<SendSuccessScreen> {
  SolanaSignatureStatus _status = SolanaSignatureStatus.pending;
  RpcService? _rpc;
  TransactionReceiptLookup? _otherRpc;
  bool _watching = false;
  Timer? _retry;
  Timer? _deadline;

  @override
  void initState() {
    super.initState();
    _startConfirmation();
  }

  void _startConfirmation() {
    final net = widget.net;
    final hash = widget.txHash;
    if (net == null || hash == null || hash.isEmpty) return;
    final isSolana = net.type == NetworkType.solana;
    if (isSolana) {
      if (net.chainId != 'mainnet' || net.testNet) return;
      _rpc = RpcService();
    } else {
      if (TransactionReceiptLookup.endpointFor(net) == null) return;
      _otherRpc = TransactionReceiptLookup();
    }
    _watching = true;
    _deadline = Timer(Duration(seconds: isSolana ? 25 : 90), () {
      if (!isSolana && mounted) {
        setState(_stopConfirmation);
      } else {
        _stopConfirmation();
      }
    });
    unawaited(_checkConfirmation(net, hash));
  }

  Future<void> _checkConfirmation(Network network, String hash) async {
    var status = SolanaSignatureStatus.pending;
    try {
      final rpc = _rpc;
      status =
          await (rpc != null
                  ? rpc
                        .getSignatureStatuses([hash])
                        .then((statuses) => statuses.single)
                  : _otherRpc!.check(network, hash))
              .timeout(const Duration(seconds: 4));
    } catch (_) {
      // An unavailable RPC response does not mean the send failed.
    }
    if (!mounted || !_watching) return;
    if (status == SolanaSignatureStatus.pending) {
      _retry = Timer(
        Duration(milliseconds: _rpc != null ? 500 : 3000),
        () => unawaited(_checkConfirmation(network, hash)),
      );
    } else {
      _stopConfirmation();
      setState(() => _status = status);
    }
  }

  void _stopConfirmation() {
    _watching = false;
    _retry?.cancel();
    _deadline?.cancel();
    _rpc?.dispose();
    _rpc = null;
    _otherRpc?.dispose();
    _otherRpc = null;
  }

  @override
  void dispose() {
    _stopConfirmation();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final SendSuccessScreen(:symbol, :fromAddress, :toAddress, :txHash, :net) =
        widget;
    final url = explorerTxUrl(net, txHash);
    final exName = net == null ? null : explorerNameFor(net.type, net.chainId);
    final (mark, title, subtitle) = switch (_status) {
      SolanaSignatureStatus.pending => (
        Icon(Icons.schedule, size: 88, color: context.tibaneColors.orange),
        l10n.transactionSubmittedTitle,
        l10n.transactionSubmittedBody,
      ),
      SolanaSignatureStatus.confirmed => (
        txSuccessMark(context, size: 88),
        l10n.sendSuccessTitle,
        l10n.sendSuccessSubtitle(symbol),
      ),
      SolanaSignatureStatus.failed => (
        Icon(Icons.error_outline, size: 88, color: context.tibaneColors.error),
        l10n.sendReceiptFailedTitle,
        l10n.sendReceiptFailedBody,
      ),
    };
    return Scaffold(
      backgroundColor: context.tibaneColors.background,
      appBar: AppBar(title: Text(l10n.sendTitle(symbol))),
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
                        fontSize: 26 * 1.1,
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
                    txReceiptCard(
                      context,
                      label: l10n.labelFrom,
                      labelFontSize: 11 * 1.2,
                      value: fromAddress == null
                          ? '—'
                          : abbreviateAccountAddress(fromAddress),
                      onTap: fromAddress == null
                          ? null
                          : () => copyWithToast(
                              context,
                              fromAddress,
                              l10n.labelAddress,
                            ),
                    ),
                    const SizedBox(height: 12),
                    txReceiptCard(
                      context,
                      label: l10n.labelTo,
                      labelFontSize: 11 * 1.2,
                      value: abbreviateAccountAddress(toAddress),
                      onTap: () =>
                          copyWithToast(context, toAddress, l10n.labelAddress),
                    ),
                    const SizedBox(height: 12),
                    txReceiptCard(
                      context,
                      icon: Icons.receipt_long_outlined,
                      label: l10n.labelTransaction,
                      value: shortenTxHash(txHash) ?? l10n.sendTxUnavailable,
                      onTap: txHash == null
                          ? null
                          : () => copyWithToast(
                              context,
                              txHash,
                              l10n.labelTransactionId,
                            ),
                      trailing: url == null
                          ? null
                          : txExplorerLink(
                              context,
                              onTap: () => openExplorerUrl(context, url),
                              label: exName != null
                                  ? l10n.viewOnExplorerNamed(exName)
                                  : l10n.viewOnExplorer,
                            ),
                    ),
                    if (_status == SolanaSignatureStatus.pending &&
                        !_watching &&
                        net != null &&
                        txHash != null &&
                        txHash.isNotEmpty &&
                        TransactionReceiptLookup.endpointFor(net) != null)
                      TextButton.icon(
                        onPressed: () => setState(_startConfirmation),
                        icon: const Icon(Icons.refresh),
                        label: Text(l10n.transactionCheckStatus),
                      ),
                    const SizedBox(height: 20),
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

/// Tap target at the top of the send screen showing which token is
/// active. Acts like a dropdown — pressing it opens the picker sheet.
class _TokenSelector extends StatelessWidget {
  final String iconMint;
  final String symbol;
  final String? imageUrl;
  final String? assetPath;
  final bool verified;
  final bool loading;
  final VoidCallback? onTap;

  const _TokenSelector({
    required this.iconMint,
    required this.symbol,
    required this.imageUrl,
    required this.assetPath,
    required this.verified,
    required this.loading,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return TibaneCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      onTap: onTap,
      child: Row(
        children: [
          TokenIcon(
            assetPath: assetPath,
            imageUrl: imageUrl,
            mint: iconMint,
            symbol: symbol,
            size: 32,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.sendTokenSectionLabel,
                  style: context.tibaneMono(
                    fontSize: 10,
                    color: context.tibaneColors.textDim,
                  ),
                ),
                const SizedBox(height: 2),
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        symbol,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: context.tibaneColors.text,
                          fontWeight: FontWeight.w600,
                          fontSize: 15,
                        ),
                      ),
                    ),
                    if (verified) ...[
                      const SizedBox(width: 4),
                      const VerifiedTokenBadge(),
                    ],
                  ],
                ),
              ],
            ),
          ),
          if (loading)
            SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(
                strokeWidth: 1.5,
                color: context.tibaneColors.textMuted,
              ),
            )
          else
            Icon(
              Icons.keyboard_arrow_down,
              size: 22,
              color: context.tibaneColors.textMuted,
            ),
        ],
      ),
    );
  }
}

/// Bottom-sheet list of tokens the user can send. Always renders a
/// native SOL row at the top (built from [solBalance]) followed by the
/// SPL holdings returned by Jupiter. Tapping a row reports the picked
/// token via [onSelect].
class _SendTokenPicker extends StatelessWidget {
  final List<TokenHolding> holdings;
  final bool loading;
  final String nativeSymbol;
  final String nativeName;
  final int nativeDecimals;
  final double nativeUiBalance;
  final String? formattedNativeBalance;
  final String nativeIconMint;
  final String? nativeIconAsset;
  final Map<String, String> tokenLogos;
  final bool Function(String?) isVerified;
  final String? selectedMint;

  /// `mint` is null for the native row, the token mint/contract otherwise.
  final void Function(
    String? mint,
    String symbol,
    int decimals,
    String? imageUrl,
  )
  onSelect;

  const _SendTokenPicker({
    required this.holdings,
    required this.loading,
    required this.nativeSymbol,
    required this.nativeName,
    required this.nativeDecimals,
    required this.nativeUiBalance,
    required this.formattedNativeBalance,
    required this.nativeIconMint,
    required this.nativeIconAsset,
    required this.tokenLogos,
    required this.isVerified,
    required this.selectedMint,
    required this.onSelect,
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
                Text(
                  context.l10n.sendSelectToken,
                  style: context.textTheme.titleMedium,
                ),
                const Spacer(),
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
              itemCount: holdings.length + 1,
              itemBuilder: (context, index) {
                if (index == 0) {
                  return _row(
                    context,
                    mint: null,
                    symbol: nativeSymbol,
                    name: nativeName,
                    imageUrl: null,
                    iconMint: nativeIconMint,
                    decimals: nativeDecimals,
                    uiBalance: nativeUiBalance,
                    formattedBalance: formattedNativeBalance,
                    valueUsd: null,
                    selected: selectedMint == null,
                  );
                }
                final h = holdings[index - 1];
                return _row(
                  context,
                  mint: h.mint,
                  symbol: h.symbol.isNotEmpty ? h.symbol : h.name,
                  name: h.name,
                  imageUrl: h.imageUrl ?? tokenLogos[h.mint.toLowerCase()],
                  iconMint: h.mint,
                  decimals: h.decimals,
                  uiBalance: h.uiBalance,
                  formattedBalance: formatSpecialAssetAmount(
                    h.balance,
                    h.decimals,
                    h.mint,
                  ),
                  valueUsd: h.valueUsd,
                  selected: selectedMint == h.mint,
                );
              },
            ),
          ),
          if (loading)
            Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Center(
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: context.tibaneColors.textMuted,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _row(
    BuildContext context, {
    required String? mint,
    required String symbol,
    required String name,
    required String? imageUrl,
    required String iconMint,
    required int decimals,
    required double uiBalance,
    required String? formattedBalance,
    required double? valueUsd,
    required bool selected,
  }) {
    return ListTile(
      leading: TokenIcon(
        assetPath: mint == null ? nativeIconAsset : null,
        imageUrl: imageUrl,
        mint: iconMint,
        symbol: symbol,
        size: 36,
      ),
      title: Row(
        children: [
          Flexible(
            child: Text(
              symbol,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          if (isVerified(mint)) ...[
            const SizedBox(width: 4),
            const VerifiedTokenBadge(),
          ],
          if (selected) ...[
            const SizedBox(width: 6),
            Icon(Icons.check, size: 14, color: context.tibaneColors.cyan),
          ],
        ],
      ),
      subtitle: name.isNotEmpty && name != symbol
          ? Text(
              name,
              style: TextStyle(
                color: context.tibaneColors.textMuted,
                fontSize: 12,
              ),
            )
          : null,
      trailing: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Text(
            formattedBalance ?? _formatBalance(uiBalance),
            style: context.tibaneMono(fontSize: 12),
          ),
          if (valueUsd != null)
            Text(
              '\$${valueUsd.toStringAsFixed(2)}',
              style: context.tibaneMono(
                fontSize: 10,
                color: context.tibaneColors.textMuted,
              ),
            ),
        ],
      ),
      onTap: () => onSelect(mint, symbol, decimals, imageUrl),
    );
  }

  String _formatBalance(double balance) {
    if (balance >= 1e6) return '${(balance / 1e6).toStringAsFixed(2)}M';
    if (balance >= 1e3) return '${(balance / 1e3).toStringAsFixed(2)}K';
    if (balance >= 1) return balance.toStringAsFixed(4);
    return balance.toStringAsFixed(6);
  }
}
