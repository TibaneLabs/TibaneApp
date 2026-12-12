import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:libwallet/libwallet.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tibaneapp/services/wallet/bitcoin_native_balance.dart';
import 'package:tibaneapp/services/wallet/libwallet_backend.dart';

const _xpub = 'example-hd-account-public-key';

class _WalletTransport implements Transport {
  _WalletTransport(
    this.chain, {
    this.watchOnly = false,
    this.testNet = false,
    this.singleKey = false,
  });

  final String chain;
  final bool watchOnly;

  /// A signing account with no chaincode (an imported single key).
  final bool singleKey;
  final bool testNet;
  final requests = <String>[];
  static const _date = '2026-12-02T00:00:00Z';

  @override
  Future<dynamic> request(
    String path,
    String verb, [
    Map<String, dynamic>? params,
  ]) async {
    requests.add(path);
    return switch (path) {
      'Network/@' => {
        'Id': 'network-$chain',
        'Type': 'bitcoin',
        'ChainId': chain,
        'Name': chain,
        'TestNet': testNet,
        'Created': _date,
        'Updated': _date,
      },
      'Account/test-account' => {
        'Id': 'test-account',
        'Wallet': watchOnly ? '' : 'test-wallet',
        'Type': 'bitcoin',
        'Address': watchOnly
            ? 'watched-address'
            : 'stale-other-network-address',
        'Chaincode': watchOnly || singleKey ? '' : 'example-chain-code',
        'Created': _date,
        'Updated': _date,
      },
      'Account/test-account:xpub' when singleKey => throw StateError(
        'account has no chaincode',
      ),
      'Account/test-account:xpub' => {'xpub': _xpub},
      'Asset' => <Object>[],
      _ => throw StateError('Unexpected request: $path'),
    };
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _WalletClient implements LibwalletClient {
  _WalletClient(Transport transport)
    : accounts = AccountApi(transport),
      assets = AssetApi(transport),
      networks = NetworkApi(transport);

  @override
  final AccountApi accounts;
  @override
  final AssetApi assets;
  @override
  final NetworkApi networks;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

http.Response _balanceResponse(String units, {int exponent = 8}) =>
    http.Response(
      jsonEncode({
        'jsonrpc': '2.0',
        'id': 1,
        'result': {
          'assets': [
            {'asset': 'OTHER', 'balance': 5000},
            {
              'asset': 'NATIVE',
              'balance': 0.00000001,
              'balance_obj': {'v': units, 'e': exponent},
            },
          ],
        },
      }),
      200,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(
    () => SharedPreferences.setMockInitialValues({
      'libw_wallet_id': 'test-wallet',
      'libw_account_id': 'test-account',
      'libw_schema_v2': true,
      'libw_biometric_purged_v1': true,
    }),
  );

  Future<LibwalletBackend> backendFor(
    _WalletTransport transport,
    Future<http.Response> Function(http.Request) respond,
  ) async {
    final client = _WalletClient(transport);
    final rpc = MockClient(respond);
    final backend = LibwalletBackend(
      client: client,
      bitcoinNativeBalance: BitcoinNativeBalance(client: rpc),
    );
    addTearDown(rpc.close);
    addTearDown(backend.dispose);
    await backend.tryRestore();
    await backend.refreshCurrentNetwork();
    return backend;
  }

  for (final entry in const {
    'bitcoin': 'BTC',
    'bitcoin-cash': 'BCH',
    'dogecoin': 'DOGE',
    'litecoin': 'LTC',
  }.entries) {
    test('${entry.value} reads the HD balance on its own chain', () async {
      final transport = _WalletTransport(entry.key);
      final backend = await backendFor(transport, (request) async {
        expect(request.url.host, 'rpc.modchain.net');
        expect(request.url.path, '/chain/${entry.key}/rpc');
        final rpc = jsonDecode(request.body) as Map;
        expect(rpc['method'], 'modchain_assets');
        expect(rpc['params'], [_xpub]);
        return _balanceResponse('12345678901');
      });
      final asset = (await backend.getAssets()).single;
      expect(asset.key, 'bitcoin.${entry.key}.NATIVE');
      expect(asset.symbol, entry.value);
      expect(asset.amount.value, BigInt.parse('12345678901'));
      expect(asset.amount.exp, 8);
      expect(transport.requests, isNot(contains('Asset')));
    });
  }

  test('a watch-only account queries its explicit address', () async {
    final backend = await backendFor(
      _WalletTransport('bitcoin', watchOnly: true),
      (request) async {
        expect((jsonDecode(request.body) as Map)['params'], [
          'watched-address',
        ]);
        return _balanceResponse('0');
      },
    );
    expect((await backend.getAssets()).single.amount.value, BigInt.zero);
  });

  test('a single-key account queries its address, not an xpub', () async {
    final transport = _WalletTransport('bitcoin', singleKey: true);
    final backend = await backendFor(transport, (request) async {
      expect((jsonDecode(request.body) as Map)['params'], [
        'stale-other-network-address',
      ]);
      return _balanceResponse('42');
    });
    expect((await backend.getAssets()).single.amount.value, BigInt.from(42));
    expect(transport.requests, isNot(contains('Account/test-account:xpub')));
  });

  test('a bad response does not become a zero balance', () async {
    final backend = await backendFor(
      _WalletTransport('dogecoin'),
      (_) async => _balanceResponse('123456', exponent: 2),
    );
    await expectLater(backend.getAssets(), throwsFormatException);
  });

  test('testnet does not query a mainnet endpoint', () async {
    final transport = _WalletTransport('bitcoin', testNet: true);
    final backend = await backendFor(transport, (_) async {
      fail('Must not query mainnet');
    });
    expect(await backend.getAssets(), isEmpty);
    expect(transport.requests, contains('Asset'));
  });
}
