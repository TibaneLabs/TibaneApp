import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:libwallet/libwallet.dart';
import 'package:tibaneapp/constants/solana_constants.dart';
import 'package:tibaneapp/models/transaction_activity.dart';
import 'package:tibaneapp/services/wallet/libwallet_backend.dart';
import 'package:tibaneapp/services/wallet/unified_account.dart';
import 'package:tibaneapp/services/wallet/wallet_activity_reader.dart';

Network _network(String chain, NetworkType type) => Network(
  id: '$chain-network',
  type: type,
  chainId: chain,
  name: chain,
  rpc: '',
  currencySymbol: chain == '1' ? 'ETH' : 'LTC',
  currencyDecimals: 8,
  blockExplorer: '',
  testNet: false,
  priority: 0,
  created: DateTime.utc(2026),
  updated: DateTime.utc(2026),
);

const _ltc = UnifiedAccount(
  backend: AccountBackend.inapp,
  chain: 'litecoin',
  address: 'ltc1-test',
  label: 'Test Wallet',
  accountId: 'hd',
  walletId: 'wallet',
);
const _eth = UnifiedAccount(
  backend: AccountBackend.inapp,
  chain: 'ethereum',
  address: '0x1111111111111111111111111111111111111111',
  label: 'Test Wallet',
  accountId: 'eth',
  walletId: 'wallet',
);

class _Accounts implements AccountApi {
  @override
  Future<Account> get(String id) async => Account.fromJson({
    'Id': id,
    'Address': 'bc1-backing',
    'Created': '2026-01-01T00:00:00Z',
    'Updated': '2026-01-01T00:00:00Z',
  });

  @override
  Future<AddressListing> allAddresses(String id, {String? network}) async {
    expect(network, 'litecoin-network');
    return const AddressListing(
      receive: [],
      change: [
        HdAddress(
          index: 0,
          address: 'ltc1-change',
          path: 'm/1/0',
          clean: false,
        ),
      ],
    );
  }

  @override
  Future<AddressFormatsResult> addressFormats(
    String id, {
    String? network,
  }) async => const AddressFormatsResult(chainId: 'litecoin', formats: []);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Client implements LibwalletClient {
  @override
  final AccountApi accounts = _Accounts();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Backend extends LibwalletBackend {
  final seen = <String>[];
  @override
  Future<LibwalletClient> ensureClient() async => _Client();
  @override
  Future<List<Network>> listNetworks() async => [
    _network('litecoin', NetworkType.bitcoin),
    _network('1', NetworkType.evm),
  ];

  @override
  Future<TransactionHistoryPage> getActivityPage({
    int limit = 50,
    String? forAddress,
    String? before,
    int maxPages = 5,
    Network? forNetwork,
    Set<String> addressAliases = const {},
  }) async {
    seen.add(forNetwork!.id);
    if (forNetwork.type != NetworkType.bitcoin) {
      return const TransactionHistoryPage([], null, false);
    }
    expect(forAddress, _ltc.address);
    expect(addressAliases, {'bc1-backing'});
    return const TransactionHistoryPage(
      [
        Transaction(
          id: 'local',
          type: 'bitcoin_transfer',
          asset: 'bitcoin.litecoin.NATIVE',
          from: 'bc1-backing',
          to: 'ltc1-recipient',
          gas: 0,
          nonce: 0,
          hash: 'local-hash',
        ),
      ],
      null,
      false,
    );
  }
}

void main() {
  test('native activity excludes unrelated assets and gas-only movements', () {
    Transaction tx(String asset, int amount) => Transaction(
      id: 'test',
      type: 'transfer',
      asset: asset,
      from: 'from',
      to: 'to',
      gas: 0,
      nonce: 0,
      amount: Amount(BigInt.from(amount), 8),
    );
    expect(
      usesNativeActivityAsset(
        'litecoin',
        tx('bitcoin.litecoin.NATIVE', 1),
        null,
      ),
      isTrue,
    );
    expect(
      usesNativeActivityAsset(
        'bitcoin',
        tx('bitcoin.litecoin.NATIVE', 1),
        null,
      ),
      isFalse,
    );
    expect(
      usesNativeActivityAsset('ethereum', tx('evm.1.NATIVE', 0), null),
      isFalse,
    );
    expect(
      usesNativeActivityAsset('ethereum', tx('evm.1.0xabc', 1), null),
      isFalse,
    );
    TransactionActivity swap(bool withSol) => TransactionActivity(
      kind: ActivityKind.swap,
      changes: [
        ActivityTokenChange(mint: 'spl', amount: BigInt.one, decimals: 6),
        if (withSol)
          ActivityTokenChange(mint: wsolMint, amount: -BigInt.one, decimals: 9),
      ],
      failed: false,
      fee: BigInt.from(5000),
    );
    expect(
      usesNativeActivityAsset(
        'solana',
        tx('solana.mainnet.spl', 1),
        swap(true),
      ),
      isTrue,
    );
    expect(
      usesNativeActivityAsset(
        'solana',
        tx('solana.mainnet.spl', 1),
        swap(false),
      ),
      isFalse,
    );
  });

  test(
    'reads Litecoin including change and Ethereum without changing network',
    () async {
      final backend = _Backend();
      final funding = 'a' * 64;
      final spend = 'b' * 64;
      final evm = '0x${'c' * 64}';
      final client = MockClient((request) async {
        final rpc = jsonDecode(request.body) as Map;
        final params = rpc['params'] as List;
        final method = rpc['method'];
        if (method == 'eth_blockNumber') {
          return http.Response('{"result":"0x12345"}', 200);
        }
        if (method == 'eth_getLogs') {
          return http.Response('{"result":[]}', 200);
        }
        expect(method, 'modchain_historyByAddress');
        expect(params.first, isNot('bc1-backing'));
        final rows = request.url.path.contains('/litecoin/')
            ? [
                {
                  'tx': funding,
                  'data': {
                    'blocktime': 1796200000,
                    'vin': [],
                    'vout': [
                      {
                        'n': 0,
                        'value': 1,
                        'scriptPubKey': {'address': 'ltc1-change'},
                      },
                    ],
                  },
                },
                {
                  'tx': spend,
                  'data': {
                    'blocktime': 1796200300,
                    'vin': [
                      {'txid': funding, 'vout': 0},
                    ],
                    'vout': [
                      {
                        'n': 0,
                        'value': 0.25,
                        'scriptPubKey': {'address': 'ltc1-recipient'},
                      },
                      {
                        'n': 1,
                        'value': 0.74,
                        'scriptPubKey': {'address': 'ltc1-change'},
                      },
                    ],
                  },
                },
              ]
            : [
                {
                  'tx': evm,
                  'data': {
                    'from': _eth.address,
                    'to': '0x2222222222222222222222222222222222222222',
                    'timestamp': '0x6b2e1c00',
                    'value': '0x1234',
                  },
                },
              ];
        return http.Response(
          jsonEncode({
            'result': {'results': rows},
          }),
          200,
        );
      });
      final reader = WalletActivityReader(backend, client: client);
      addTearDown(reader.dispose);
      addTearDown(client.close);
      addTearDown(backend.dispose);
      final entries = <WalletActivityEntry>[];
      final contexts = await reader.contexts([_ltc, _eth]);
      expect(await reader.load(contexts, entries.add), isTrue);
      expect(backend.seen.toSet(), {'litecoin-network', '1-network'});
      expect(
        entries.singleWhere((e) => e.transaction.id == 'local').owner,
        'bc1-backing',
      );
      final sent = entries.singleWhere((e) => e.transaction.hash == spend);
      expect(sent.owner, sent.transaction.from);
      expect(sent.transaction.amount!.value, BigInt.from(25000000));
      final received = entries.singleWhere(
        (e) => e.transaction.hash == funding,
      );
      expect(received.transaction.to, _ltc.address);
      expect(
        entries.singleWhere((e) => e.transaction.hash == evm).network.type,
        NetworkType.evm,
      );
    },
  );
}
