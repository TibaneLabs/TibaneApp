import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:libwallet/libwallet.dart' show CuratedToken, Network;

import '../coinbase_spot_price_service.dart';
import '../ethereum_rpc_service.dart';
import '../jupiter_service.dart';
import 'bitcoin_native_balance.dart';
import 'libwallet_backend.dart';
import 'unified_account.dart';

const portfolioChains = [
  'solana',
  'ethereum',
  'bitcoin',
  'bitcoin-cash',
  'dogecoin',
  'litecoin',
];

String portfolioNativeMint(String chain) => switch (chain) {
  'solana' => 'solana.mainnet.NATIVE',
  'ethereum' => 'evm.1.NATIVE',
  _ => 'bitcoin.$chain.NATIVE',
};

TokenHolding portfolioNativeHolding(
  String chain, {
  BigInt? balance,
  double? price,
  double? change,
}) {
  final amount = balance ?? BigInt.zero;
  final decimals = switch (chain) {
    'solana' => 9,
    'ethereum' => 18,
    _ => 8,
  };
  final quantity = amount / BigInt.from(10).pow(decimals);
  return TokenHolding(
    mint: portfolioNativeMint(chain),
    name: chainLabel(chain),
    symbol: chainTicker(chain),
    balance: amount,
    decimals: decimals,
    uiBalance: quantity,
    priceUsd: price,
    valueUsd: amount == BigInt.zero
        ? 0
        : price == null
        ? null
        : quantity * price,
    priceChange24h: change,
  );
}

class PortfolioPosition {
  const PortfolioPosition(this.account, this.holding, {this.available = true});

  final UnifiedAccount account;
  final TokenHolding holding;
  final bool available;
}

enum PortfolioReadState { provisional, partial, complete }

class PortfolioRead {
  const PortfolioRead(
    this.holdings, {
    this.state = PortfolioReadState.complete,
  });

  final List<TokenHolding> holdings;
  final PortfolioReadState state;
}

class PortfolioAsset {
  const PortfolioAsset(this.chain, this.holding, this.positions);

  final String chain;
  final TokenHolding holding;
  final List<PortfolioPosition> positions;

  String get id => portfolioAssetId(chain, holding.mint);
  bool get available => positions.any((position) => position.available);
}

String portfolioAssetId(String chain, String mint) =>
    '$chain/${chain == 'ethereum' ? mint.toLowerCase() : mint}';

/// A ticker is never an identity. Only the same chain and mint/contract can
/// roll up together, including holdings across derived accounts.
List<PortfolioAsset> mergePortfolioPositions(
  Iterable<PortfolioPosition> input,
) {
  final byAsset = <String, List<PortfolioPosition>>{};
  for (final position in input) {
    final key = portfolioAssetId(position.account.chain, position.holding.mint);
    byAsset.putIfAbsent(key, () => []).add(position);
  }
  final rows = [for (final positions in byAsset.values) _mergeAsset(positions)];
  rows.sort((a, b) {
    final value = (b.holding.valueUsd ?? 0).compareTo(a.holding.valueUsd ?? 0);
    if (value != 0) return value;
    final left = portfolioChains.indexOf(a.chain);
    final right = portfolioChains.indexOf(b.chain);
    if (left != right) return left.compareTo(right);
    final native = portfolioNativeMint(a.chain);
    if (a.holding.mint == native && b.holding.mint != native) return -1;
    if (a.holding.mint != native && b.holding.mint == native) return 1;
    return a.id.compareTo(b.id);
  });
  return rows;
}

PortfolioAsset _mergeAsset(List<PortfolioPosition> positions) {
  final valid = positions.where((position) => position.available).toList();
  final first = (valid.firstOrNull ?? positions.first).holding;
  final decimals = first.decimals;
  final holdings = valid
      .map((p) => p.holding)
      .where((h) => h.decimals == decimals)
      .toList();
  final amount = holdings.fold(BigInt.zero, (total, h) => total + h.balance);
  final uiBalance = amount / BigInt.from(10).pow(decimals);
  final priced = holdings.where((h) => h.priceUsd != null).firstOrNull;
  final price = priced?.priceUsd;
  return PortfolioAsset(
    positions.first.account.chain,
    TokenHolding(
      mint: first.mint,
      symbol: first.symbol,
      name: first.name,
      imageUrl: first.imageUrl,
      balance: amount,
      decimals: decimals,
      uiBalance: uiBalance,
      priceUsd: price,
      valueUsd: valid.isEmpty
          ? null
          : amount == BigInt.zero
          ? 0
          : price != null
          ? uiBalance * price
          : holdings.every((h) => h.valueUsd != null)
          ? holdings.fold<double>(0, (total, h) => total + h.valueUsd!)
          : null,
      priceChange24h: priced?.priceChange24h,
    ),
    positions,
  );
}

class WalletPortfolioReader {
  WalletPortfolioReader(this.backend, {http.Client? client})
    : _client = client ?? http.Client(),
      _ownsClient = client == null {
    _bitcoin = BitcoinNativeBalance(client: _client);
    _ethereum = EthereumRpcService(client: _client);
  }

  final LibwalletBackend backend;
  final http.Client _client;
  final bool _ownsClient;
  final _jupiter = JupiterService();
  late final BitcoinNativeBalance _bitcoin;
  late final EthereumRpcService _ethereum;
  final _spotPrices = <String, CoinbaseSpotPriceService>{};
  Map<String, TokenPriceQuote> _quotes = const {};
  DateTime? _quotesFetched;
  Future<Map<String, TokenPriceQuote>>? _loadingQuotes;
  Future<Map<String, CuratedToken>>? _ethCatalog;
  bool _disposed = false;

  /// Each account fails independently. Neither the native SDK selection nor
  /// the active signer are changed to obtain a snapshot.
  Future<void> load(
    List<UnifiedAccount> accounts,
    void Function(UnifiedAccount, PortfolioRead) onAccount,
  ) async {
    final pending = accounts
        .where((a) => portfolioChains.contains(a.chain))
        .toList();
    final networks = pending.any((a) => isBitcoinFamilyChain(a.chain))
        ? _networks()
        : Future.value(<String, Network>{});
    final bitcoinLookups = <String, Future<String?>>{};
    if (pending.isEmpty || _disposed) return;
    unawaited(_marketQuotes());

    var next = 0;
    Future<void> readNext() async {
      while (!_disposed && next < pending.length) {
        final account = pending[next++];
        var finished = false;
        void publish(PortfolioRead read) {
          if (!_disposed) onAccount(account, read);
        }

        final read = await _attempt(
          () => _accountHoldings(account, networks, bitcoinLookups, (holdings) {
            if (!finished) {
              publish(
                PortfolioRead(holdings, state: PortfolioReadState.provisional),
              );
            }
          }),
        );
        finished = true;
        publish(
          read ?? const PortfolioRead([], state: PortfolioReadState.partial),
        );
      }
    }

    // Give all six main networks a slot, refilling it as each read completes.
    await Future.wait([for (final _ in pending.take(6)) readNext()]);
  }

  Future<Map<String, Network>> _networks() async {
    try {
      return {
        for (final n in await backend.listNetworks().timeout(
          const Duration(seconds: 8),
        ))
          if (!n.testNet) n.id: n,
      };
    } catch (_) {
      return {};
    }
  }

  Future<PortfolioRead> _accountHoldings(
    UnifiedAccount account,
    Future<Map<String, Network>> networks,
    Map<String, Future<String?>> bitcoinLookups,
    void Function(List<TokenHolding>) onProvisional,
  ) async {
    final chain = account.chain;
    final address = account.address;
    if (chain == 'solana') {
      if (address.isEmpty || address == 'N/A') {
        throw StateError('Missing Solana address');
      }
      final nativeMint = portfolioNativeMint(chain);
      final holdings = await _jupiter
          .fetchPortfolioHoldings(
            address,
            nativeMint,
            onNativeBalance: (amount) {
              onProvisional([_provisionalNative(chain, amount)]);
            },
            onTokenBalances: onProvisional,
          )
          .timeout(const Duration(seconds: 18));
      final native = holdings.firstWhere((h) => h.mint == nativeMint);
      final quote = native.priceUsd == null && native.balance > BigInt.zero
          ? await _nativeQuote('SOL')
          : null;
      return PortfolioRead([
        portfolioNativeHolding(
          chain,
          balance: native.balance,
          price: native.priceUsd ?? quote?.priceUsd,
          change: native.priceChange24h ?? quote?.percentChange24h,
        ),
        ...holdings.where((h) => h.mint != nativeMint),
      ]);
    }
    if (chain == 'ethereum') return _ethereumHoldings(address, onProvisional);
    final network = (await networks)[account.networkId];
    final accountId = account.accountId;
    if (network == null || accountId == null) {
      throw StateError('Missing Bitcoin-family account or network');
    }
    final lookup = await bitcoinLookups.putIfAbsent(
      accountId,
      () => backend
          .bitcoinBalanceLookup(accountId)
          .timeout(const Duration(seconds: 8)),
    );
    if (lookup == null) throw StateError('Missing Bitcoin-family lookup');
    final asset = await _bitcoin.load(network, lookup);
    onProvisional([_provisionalNative(chain, asset.amount.value)]);
    final quote = asset.amount.value > BigInt.zero
        ? await _nativeQuote(chainTicker(chain))
        : null;
    return PortfolioRead([
      portfolioNativeHolding(
        chain,
        balance: asset.amount.value,
        price: quote?.priceUsd,
        change: quote?.percentChange24h,
      ),
    ]);
  }

  TokenHolding _provisionalNative(String chain, BigInt amount) {
    final quote = _quotes[chainTicker(chain)];
    return portfolioNativeHolding(
      chain,
      balance: amount,
      price: quote?.priceUsd,
      change: quote?.percentChange24h,
    );
  }

  Future<PortfolioRead> _ethereumHoldings(
    String address,
    void Function(List<TokenHolding>) onProvisional,
  ) async {
    if (!_evmAddress.hasMatch(address)) {
      throw const FormatException('Invalid Ethereum address');
    }
    final lookup = address.toLowerCase();
    BigInt? directBalance;
    BigInt? latestBalance;
    Future<TokenPriceQuote?>? nativeQuoteFuture;
    void publishBalance(BigInt amount) {
      latestBalance = amount;
      final holding = _provisionalNative('ethereum', amount);
      onProvisional([holding]);
      if (amount > BigInt.zero && holding.priceUsd == null) {
        unawaited(
          (nativeQuoteFuture ??= _nativeQuote('ETH')).then((quote) {
            if (quote == null || latestBalance != amount) return;
            onProvisional([
              portfolioNativeHolding(
                'ethereum',
                balance: amount,
                price: quote.priceUsd,
                change: quote.percentChange24h,
              ),
            ]);
          }),
        );
      }
    }

    final nativeFuture = _attempt(() => _ethereum.getBalanceWei(lookup)).then((
      amount,
    ) {
      directBalance = amount;
      if (amount != null) publishBalance(amount);
      return amount;
    });
    final indexed = await _attempt(() => _ethereumAssets(lookup));
    final indexedBalance = indexed
        ?.where((a) => a.mint == 'NATIVE')
        .firstOrNull
        ?.balance;
    if (directBalance == null && indexedBalance != null) {
      publishBalance(indexedBalance);
    }
    final tokens = indexed?.where((a) => a.mint != 'NATIVE').toList() ?? [];
    if (tokens.isNotEmpty) {
      onProvisional([
        for (final token in tokens) _ethereumToken(token, null, const {}),
      ]);
    }
    final catalogFuture = tokens.isEmpty ? null : _catalog();
    final nativeBalance = await nativeFuture ?? indexedBalance;
    final quotes = tokens.isEmpty
        ? const <String, TokenPriceQuote>{}
        : await _marketQuotes();
    final catalog = await catalogFuture ?? const <String, CuratedToken>{};
    final nativeQuote = nativeBalance != null && nativeBalance > BigInt.zero
        ? await (nativeQuoteFuture ?? _nativeQuote('ETH'))
        : null;
    return PortfolioRead(
      [
        if (nativeBalance != null)
          portfolioNativeHolding(
            'ethereum',
            balance: nativeBalance,
            price: nativeQuote?.priceUsd,
            change: nativeQuote?.percentChange24h,
          ),
        for (final token in tokens)
          _ethereumToken(token, catalog[token.mint], quotes),
      ],
      state: indexed != null && nativeBalance != null
          ? PortfolioReadState.complete
          : PortfolioReadState.partial,
    );
  }

  Future<List<EthereumPortfolioBalance>> _ethereumAssets(String address) async {
    final response = await _client
        .post(
          Uri.https('rpc.modchain.net', '/chain/ethereum/rpc'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'modchain_assets',
            'params': [address],
          }),
        )
        .timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) {
      throw StateError('Ethereum holdings unavailable');
    }
    return decodeEthereumPortfolio(jsonDecode(response.body));
  }

  Future<T?> _attempt<T>(Future<T> Function() read) async {
    try {
      return await read();
    } catch (_) {
      return null;
    }
  }

  TokenHolding _ethereumToken(
    EthereumPortfolioBalance token,
    CuratedToken? known,
    Map<String, TokenPriceQuote> quotes,
  ) {
    final symbol = known?.symbol ?? token.symbol;
    // Quotes are keyed by ticker. Never price an arbitrary contract by a
    // ticker it supplied itself (e.g. an unsolicited counterfeit USDC).
    final quote = known?.verified == true ? quotes[symbol] : null;
    final quantity = token.balance / BigInt.from(10).pow(token.decimals);
    return TokenHolding(
      mint: token.mint,
      name: known?.name ?? symbol,
      symbol: symbol,
      imageUrl: known?.logoUri,
      balance: token.balance,
      decimals: token.decimals,
      uiBalance: quantity,
      priceUsd: quote?.priceUsd,
      valueUsd: quote == null ? null : quantity * quote.priceUsd,
      priceChange24h: quote?.percentChange24h,
    );
  }

  Future<Map<String, CuratedToken>> _catalog() => _ethCatalog ??= () async {
    try {
      final client = await backend.ensureClient();
      final tokens = await client.tokens.listCurated('evm.1');
      return {for (final token in tokens) token.address.toLowerCase(): token};
    } catch (_) {
      _ethCatalog = null;
      return <String, CuratedToken>{};
    }
  }();

  Future<TokenPriceQuote?> _nativeQuote(String symbol) async {
    final quote = (await _marketQuotes())[symbol];
    if (quote != null) return quote;
    try {
      final spot = _spotPrices.putIfAbsent(
        symbol,
        () => CoinbaseSpotPriceService(symbol: symbol, client: _client),
      );
      return TokenPriceQuote(
        priceUsd: await spot.getPriceUsd(),
        percentChange24h: null,
      );
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, TokenPriceQuote>> _marketQuotes() {
    if (_quotesFetched != null &&
        DateTime.now().difference(_quotesFetched!) <
            const Duration(minutes: 3)) {
      return Future.value(_quotes);
    }
    return _loadingQuotes ??= _fetchQuotes().whenComplete(
      () => _loadingQuotes = null,
    );
  }

  Future<Map<String, TokenPriceQuote>> _fetchQuotes() async {
    try {
      // Same quote table as LibWallet's fiat conversion, with no wallet data.
      final reply = await _client
          .get(
            Uri.https(
              'www.atonline.com',
              '/_special/rest/Crypto/DataCache:quotes',
            ),
            headers: {'Sec-Rest-Http': 'false'},
          )
          .timeout(const Duration(seconds: 5));
      if (reply.statusCode != 200) return _quotes;
      final json = jsonDecode(reply.body);
      final entries = json is Map ? json['data'] : null;
      if (entries is! List) return _quotes;
      final prices = <String, TokenPriceQuote>{};
      final ambiguous = <String>{};
      for (final row in entries.whereType<Map>()) {
        final symbol = row['symbol'];
        final usd = row['quote'] is Map ? (row['quote'] as Map)['USD'] : null;
        final price = usd is Map ? usd['price'] : null;
        if (symbol is! String ||
            price is! num ||
            !price.isFinite ||
            price <= 0) {
          continue;
        }
        if (prices.containsKey(symbol)) ambiguous.add(symbol);
        final change = usd['percent_change_24h'];
        prices[symbol] = TokenPriceQuote(
          priceUsd: price.toDouble(),
          percentChange24h: change is num && change.isFinite
              ? change.toDouble()
              : null,
        );
      }
      for (final symbol in ambiguous) {
        prices.remove(symbol);
      }
      _quotes = prices;
      return prices;
    } catch (_) {
      return _quotes;
    } finally {
      _quotesFetched = DateTime.now();
    }
  }

  void dispose() {
    _disposed = true;
    _jupiter.dispose();
    _bitcoin.dispose();
    _ethereum.dispose();
    if (_ownsClient) _client.close();
  }
}

typedef EthereumPortfolioBalance = ({
  String mint,
  String symbol,
  int decimals,
  BigInt balance,
});

final _evmAddress = RegExp(r'^0x[0-9a-fA-F]{40}$');
final _evmBalance = RegExp(r'^0x[0-9a-fA-F]{1,64}$');

List<EthereumPortfolioBalance> decodeEthereumPortfolio(Object? json) {
  final result = json is Map && json['error'] == null ? json['result'] : null;
  final assets = result is Map ? result['assets'] : null;
  if (assets is! List) throw const FormatException('Invalid Ethereum holdings');
  final balances = <String, EthereumPortfolioBalance>{};
  for (final row in assets.whereType<Map>()) {
    final mint = row['asset'];
    final hex = row['balance'];
    final decimals = row['decimals'];
    final native = mint == 'NATIVE';
    if (mint is! String || (!native && !_evmAddress.hasMatch(mint))) continue;
    if (hex is! String ||
        !_evmBalance.hasMatch(hex) ||
        decimals is! int ||
        decimals < 0 ||
        decimals > 255 ||
        (native && decimals != 18)) {
      continue;
    }
    final amount = BigInt.parse(hex.substring(2), radix: 16);
    if (!native && amount == BigInt.zero) continue;
    final key = native ? mint : mint.toLowerCase();
    final label = row['symbol'];
    final symbol = label is String ? label.trim() : '';
    balances[key] = (
      mint: key,
      symbol: native
          ? 'ETH'
          : symbol.isEmpty
          ? abbreviateAccountAddress(key)
          : String.fromCharCodes(symbol.runes.take(36)),
      decimals: decimals,
      balance: amount,
    );
  }
  return balances.values.toList();
}
