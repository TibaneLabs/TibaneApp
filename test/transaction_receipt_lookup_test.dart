import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:libwallet/libwallet.dart';
import 'package:tibaneapp/services/rpc_service.dart';
import 'package:tibaneapp/services/transaction_receipt_lookup.dart';

const _id = '1111111111111111111111111111111111111111111111111111111111111111';
const _evmHash = '0x$_id';

Network _network(NetworkType type, String chain) => Network(
  id: chain,
  type: type,
  chainId: chain,
  name: chain,
  rpc: 'auto',
  currencySymbol: '',
  currencyDecimals: 8,
  blockExplorer: '',
  testNet: false,
  priority: 0,
  created: DateTime.utc(2026),
  updated: DateTime.utc(2026),
);

void main() {
  test('Ethereum checks the mined receipt and its exact hash', () async {
    final receipt = <String, Object>{
      'transactionHash': _evmHash,
      'blockNumber': '0x10',
      'status': '0x1',
    };
    final rpc = TransactionReceiptLookup(
      client: MockClient((request) async {
        expect(request.url.path, '/chain/ethereum/rpc');
        final params = jsonDecode(request.body) as Map;
        expect(params['method'], 'eth_getTransactionReceipt');
        expect(params['params'], [_evmHash]);
        return http.Response(jsonEncode({'result': receipt}), 200);
      }),
    );
    addTearDown(rpc.dispose);
    final network = _network(NetworkType.evm, '1');
    expect(await rpc.check(network, _evmHash), SolanaSignatureStatus.confirmed);
    receipt['status'] = '0x0';
    expect(await rpc.check(network, _evmHash), SolanaSignatureStatus.failed);
    receipt['transactionHash'] = '0x00';
    expect(await rpc.check(network, _evmHash), SolanaSignatureStatus.pending);
  });

  for (final chain in ['bitcoin', 'bitcoin-cash', 'dogecoin', 'litecoin']) {
    test('$chain requires at least one block confirmation', () async {
      var confirmations = 0;
      final rpc = TransactionReceiptLookup(
        client: MockClient((request) async {
          expect(request.url.path, '/chain/$chain/rpc');
          final params = jsonDecode(request.body) as Map;
          expect(params['method'], 'getrawtransaction');
          expect(params['params'], [_id, true]);
          return http.Response(
            jsonEncode({
              'result': {'txid': _id, 'confirmations': confirmations},
            }),
            200,
          );
        }),
      );
      addTearDown(rpc.dispose);
      final network = _network(NetworkType.bitcoin, chain);
      expect(await rpc.check(network, _id), SolanaSignatureStatus.pending);
      confirmations++;
      expect(await rpc.check(network, _id), SolanaSignatureStatus.confirmed);
    });
  }

  test(
    'an unavailable lookup stays pending without switching networks',
    () async {
      var calls = 0;
      final rpc = TransactionReceiptLookup(
        client: MockClient((_) async {
          calls++;
          return http.Response('{"error":{"code":-5}}', 200);
        }),
      );
      addTearDown(rpc.dispose);
      expect(
        await rpc.check(_network(NetworkType.bitcoin, 'bitcoin'), _id),
        SolanaSignatureStatus.pending,
      );
      expect(
        await rpc.check(_network(NetworkType.evm, '8453'), _evmHash),
        SolanaSignatureStatus.pending,
      );
      expect(calls, 1);
    },
  );
}
