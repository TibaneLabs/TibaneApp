import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:libwallet/libwallet.dart';
import 'package:tibaneapp/services/jupiter_service.dart';
import 'package:tibaneapp/services/wallet/libwallet_backend.dart';
import 'package:tibaneapp/services/wallet/unified_account.dart';
import 'package:tibaneapp/services/wallet/wallet_portfolio.dart';

const _address = '0xAB11111111111111111111111111111111111111';
const _contract = '0xABCDEF0123456789ABCDEF0123456789ABCDEF01';

UnifiedAccount _account(String chain, String id) => UnifiedAccount(
  backend: AccountBackend.inapp,
  chain: chain,
  address: chain == 'ethereum' ? _address : 'public-$chain',
  label: chain,
  walletId: 'wallet',
  accountId: id,
  networkId: chain,
  idOverride: '$chain:$id',
  isMainWalletContext: true,
);

TokenHolding _usdc(String mint, int units) => TokenHolding(
  mint: mint,
  symbol: 'USDC',
  name: 'USD Coin',
  balance: BigInt.from(units),
  decimals: 6,
  uiBalance: units / 1e6,
  priceUsd: 1,
  valueUsd: units / 1e6,
);

Map<String, Object> _ethereumZero() => {
  'asset': 'NATIVE',
  'balance': '0x0',
  'decimals': 18,
};

class _Backend extends LibwalletBackend {
  int lookups = 0;
  int selections = 0;

  @override
  Future<String?> bitcoinBalanceLookup(String accountId) async {
    expect(accountId, 'bitcoin-hd');
    lookups++;
    return 'synthetic-xpub';
  }

  @override
  Future<List<Network>> listNetworks() async => [
    for (final chain in kBitcoinFamilyChainOrder)
      Network(
        id: chain,
        chainId: chain,
        type: NetworkType.bitcoin,
        name: chainLabel(chain),
        rpc: '',
        currencySymbol: chainTicker(chain),
        currencyDecimals: 8,
        created: DateTime.utc(2026),
        updated: DateTime.utc(2026),
        blockExplorer: '',
        testNet: false,
        priority: 0,
      ),
  ];

  @override
  Future<bool> setCurrentNetwork(String networkId) async {
    selections++;
    return false;
  }
}

void main() {
  test(
    'consolidates matching contracts across accounts, not across chains',
    () {
      final rows = mergePortfolioPositions([
        PortfolioPosition(
          _account('ethereum', 'main'),
          _usdc(_contract, 2000000),
        ),
        PortfolioPosition(
          _account('ethereum', 'derived'),
          _usdc(_contract.toLowerCase(), 3000000),
        ),
        PortfolioPosition(
          _account('solana', 'main'),
          _usdc('fixture-solana-mint', 4000000),
        ),
      ]);
      expect(rows.map((r) => r.chain), ['ethereum', 'solana']);
      expect(rows.map((r) => r.holding.valueUsd), [5, 4]);
      expect(rows.first.holding.balance, BigInt.from(5000000));
      expect(rows.first.positions.length, 2);
    },
  );

  test('zero native balances stay visible; unavailable is not zero USD', () {
    final rows = mergePortfolioPositions([
      for (final chain in portfolioChains)
        PortfolioPosition(
          _account(chain, 'test'),
          portfolioNativeHolding(chain),
          available: chain != 'litecoin',
        ),
    ]);
    expect(rows.map((r) => r.chain), portfolioChains);
    expect(rows.take(5).map((r) => r.holding.valueUsd), [0, 0, 0, 0, 0]);
    expect(rows.last.available, isFalse);
    expect(rows.last.holding.valueUsd, isNull);
  });

  test('ETH indexer parses exact amounts and allows token-only replies', () {
    final values = decodeEthereumPortfolio({
      'result': {
        'assets': [
          _ethereumZero(),
          {
            'asset': _contract,
            'balance': '0xde0b6b3a7640000',
            'decimals': 18,
            'symbol': 'TOKEN',
          },
          {'asset': 'not-an-erc20', 'balance': '0x987', 'decimals': 18},
        ],
      },
    });
    expect(values.map((v) => v.mint), ['NATIVE', _contract.toLowerCase()]);
    expect(values.last.balance, BigInt.from(10).pow(18));
    expect(
      decodeEthereumPortfolio({
        'result': {'assets': []},
      }),
      isEmpty,
    );
  });

  test(
    'read-only balance routes share the xpub and isolate a failed network',
    () async {
      final backend = _Backend();
      final calls = <String>{};
      final client = MockClient((request) async {
        if (request.url.host == 'www.atonline.com') {
          return http.Response(
            jsonEncode({
              'data': [
                {
                  'symbol': 'BTC',
                  'quote': {
                    'USD': {'price': 100000},
                  },
                },
              ],
            }),
            200,
          );
        }
        final segments = request.url.pathSegments;
        final chain = segments[1];
        calls.add(chain);
        expect(request.url.host, 'rpc.modchain.net');
        final body = jsonDecode(request.body) as Map;
        if (body['method'] == 'eth_getBalance') {
          expect(body['params'], [_address.toLowerCase(), 'latest']);
          return http.Response('{"result":"0x0"}', 200);
        }
        expect(body['method'], 'modchain_assets');
        expect(body['params'], [
          chain == 'ethereum' ? _address.toLowerCase() : 'synthetic-xpub',
        ]);
        if (chain == 'dogecoin') return http.Response('Unavailable', 503);
        final assets = [
          if (chain == 'ethereum')
            _ethereumZero()
          else
            {
              'asset': 'NATIVE',
              'balance_obj': {'e': 8, 'v': chain == 'bitcoin' ? '20000' : '0'},
            },
        ];
        return http.Response(
          jsonEncode({
            'result': {'assets': assets},
          }),
          200,
        );
      });
      final reader = WalletPortfolioReader(backend, client: client);
      addTearDown(backend.dispose);
      addTearDown(client.close);
      addTearDown(reader.dispose);
      final results = <String, PortfolioRead>{};
      await reader.load([
        _account('ethereum', 'eth'),
        for (final chain in kBitcoinFamilyChainOrder)
          _account(chain, 'bitcoin-hd'),
      ], (account, rows) => results[account.chain] = rows);
      expect(backend.lookups, 1);
      expect(backend.selections, 0);
      expect(calls, {'ethereum', ...kBitcoinFamilyChainOrder});
      expect(results['bitcoin']!.holdings.single.valueUsd, 20);
      expect(results['litecoin']!.holdings.single.valueUsd, 0);
      expect(results['ethereum']!.holdings.single.valueUsd, 0);
      expect(results['dogecoin']!.state, PortfolioReadState.partial);
      expect(results['dogecoin']!.holdings, isEmpty);
    },
  );

  test('ETH and Litecoin do not wait for a slow token indexer', () async {
    final backend = _Backend();
    final indexer = Completer<http.Response>();
    final earlyEther = Completer<double>();
    final lastNetwork = Completer<void>();
    final client = MockClient((request) async {
      if (request.url.host == 'www.atonline.com') {
        return http.Response(
          '{"data":[{"symbol":"ETH","quote":{"USD":{"price":2000}}}]}',
          200,
        );
      }
      final body = jsonDecode(request.body) as Map;
      if (request.url.pathSegments[1] == 'ethereum') {
        return body['method'] == 'eth_getBalance'
            ? http.Response('{"result":"0x6f05b59d3b20000"}', 200)
            : indexer.future;
      }
      if (request.url.pathSegments[1] == 'litecoin') lastNetwork.complete();
      return http.Response('{"result":{"assets":[]}}', 200);
    });
    final reader = WalletPortfolioReader(backend, client: client);
    addTearDown(backend.dispose);
    addTearDown(client.close);
    addTearDown(reader.dispose);
    final reads = <PortfolioRead>[];
    final load = reader.load(
      [
        _account('ethereum', 'eth'),
        for (final chain in kBitcoinFamilyChainOrder)
          _account(chain, 'bitcoin-hd'),
      ],
      (account, read) {
        if (account.chain != 'ethereum') return;
        reads.add(read);
        final usd = read.holdings.firstOrNull?.valueUsd;
        if (read.state == PortfolioReadState.provisional &&
            usd != null &&
            !earlyEther.isCompleted) {
          earlyEther.complete(usd);
        }
      },
    );
    try {
      await lastNetwork.future.timeout(const Duration(seconds: 2));
      expect(await earlyEther.future.timeout(const Duration(seconds: 2)), 1000);
      expect(indexer.isCompleted, isFalse);
    } finally {
      indexer.complete(http.Response('Unavailable', 503));
      await load;
    }
    expect(reads.last.state, PortfolioReadState.partial);
    expect(reads.last.holdings.single.uiBalance, 0.5);
    expect(reads.last.holdings.single.valueUsd, 1000);
  });
}
