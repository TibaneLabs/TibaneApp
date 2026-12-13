@TestOn('mac-os')
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:libwallet/libwallet.dart';
import 'package:tibaneapp/services/wallet/libwallet_backend.dart';
import 'package:tibaneapp/services/wallet/token_allowances.dart';

const _owner = '0x7e5f4552091a69125d5dfcb7b8c2659029395bdf';
const _recipient = '0x0000000000000000000000000000000000000002';
const _contract = '0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48';
const _phrase =
    'abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about';
// Chain-specific adapter regressions run by default against the native release
// and a loopback RPC. They never authorize or broadcast transactions.

class _Client implements LibwalletClient {
  _Client(Transport transport, this.transactions)
    : networks = NetworkApi(transport),
      tokens = TokenApi(transport),
      accounts = AccountApi(transport);
  @override
  final TokenApi tokens;
  @override
  final AccountApi accounts;
  @override
  final NetworkApi networks;
  @override
  final TransactionApi transactions;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Backend extends LibwalletBackend {
  _Backend(this.client, this.source);
  final LibwalletClient client;
  final String source;
  @override
  String? get accountId => source;
  @override
  Future<LibwalletClient> ensureClient() async => client;
}

class _LocalRpc implements Transport {
  _LocalRpc(this.inner, this.rpc);
  final Transport inner;
  final String rpc;
  @override
  Future<dynamic> request(
    String path,
    String verb, [
    Map<String, dynamic>? params,
  ]) => inner.request(path, verb, {...?params, 'RPC': rpc});
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late Directory directory;
  late FfiTransport transport;
  late HttpServer server;
  late TransactionApi transactions;
  late _Backend backend;
  late Network ethereumNetwork;
  final requests = <Map<String, dynamic>>[];
  late Account ethereum;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('tibane-transfer-audit-');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    requests.clear();
    server.listen((request) async {
      final body =
          jsonDecode(await utf8.decoder.bind(request).join())
              as Map<String, dynamic>;
      requests.add(body);
      final method = body['method'];
      final result = switch (method) {
        'eth_getBalance' => '0xde0b6b3a7640000',
        'eth_blockNumber' || 'eth_chainId' => '0x1',
        'eth_gasPrice' => '0x3b9aca00',
        'eth_getTransactionCount' => '0x0',
        'eth_maxPriorityFeePerGas' => '0x3b9aca00',
        'eth_getBlockByNumber' => {'number': '0x32', 'timestamp': '0x6553f100'},
        'eth_getLogs' => [
          {
            'address': _contract,
            'topics': [
              '0x8c5be1e5ebec7d5bd14f71427d1e84f3dd0314c0f7b2291e5b200ac8c7c3b925',
              '0x${_owner.substring(2).padLeft(64, '0')}',
              '0x${_recipient.substring(2).padLeft(64, '0')}',
            ],
            'data': '0x${'f' * 64}',
            'blockNumber': '0x10',
          },
        ],
        'eth_call' => switch ((body['params'] as List).first['data']) {
          String s when s.startsWith('0xdd62ed3e') => '0x${'f' * 64}',
          String s when s.startsWith('0x095ea7b3') =>
            '0x${'1'.padLeft(64, '0')}',
          '0x313ce567' => '0x${'6'.padLeft(64, '0')}',
          _ => '0x',
        },
        'eth_getCode' => '0x',
        'eth_estimateGas' => '0x5208',
        'modchain_lookupTxoBIP32' => {'lastI': 0},
        'modchain_assets' => {
          'assets': [
            {
              'asset': 'NATIVE',
              'balance': '1.23456789',
              'txo': [
                {
                  'txo': '${'11' * 32}:0',
                  'amt': '1.23456789',
                  'height': 100,
                  'path': 'm/0/0',
                  'script': 'p2pkh',
                },
              ],
            },
          ],
        },
        'estimatesmartfee' => {'feerate': 0.00001, 'blocks': 6},
        _ => null,
      };
      final error = method == 'debug_traceCall'
          ? {'code': -32601, 'message': 'fixture: tracing disabled'}
          : null;
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode({
          'jsonrpc': '2.0',
          'id': body['id'],
          if (error != null) 'error': error else 'result': result,
        }),
      );
      await request.response.close();
    });
    final binary = Directory(
      '${Directory.current.path}/.dart_tool/hooks_runner/shared/libwallet/build',
    ).listSync().whereType<File>().singleWhere((f) => f.path.endsWith('.dylib'));
    transport = FfiTransport.initialize(
      directory.path,
      library: DynamicLibrary.open(binary.path),
    );
    expect(await InfoApi(transport).version(), libwalletPackageVersion);
    final networks = NetworkApi(transport);
    final network = (await networks.list(
      testNet: false,
    )).firstWhere((n) => n.type == NetworkType.evm && n.chainId == '1');
    ethereumNetwork = network;
    await networks.update(network.id, rpc: 'http://127.0.0.1:${server.port}');
    await networks.setCurrent(network.id);
    ethereum = await AccountApi(
      transport,
    ).createView(type: 'ethereum', address: _owner);
    final local = _LocalRpc(transport, 'http://127.0.0.1:${server.port}');
    transactions = TransactionApi(local);
    backend = _Backend(_Client(local, transactions), ethereum.id);
  });
  tearDown(() async {
    backend.dispose();
    transport.dispose();
    await server.close(force: true);
    await directory.delete(recursive: true);
  });

  test(
    'EVM native simulation resolves account ID and transfers the requested wei',
    () async {
      final amount = Amount(BigInt.parse('123456789012345678'), 18);
      final simulation = await backend.simulateSend(
        to: _recipient,
        amount: amount,
        asset: 'evm.1.NATIVE',
      );
      printOnFailure(
        'AUDIT_ETH_SIM ${jsonEncode({'chain': simulation.chain, 'revert': simulation.willRevert, 'calls': requests})}',
      );
      expect(simulation.chain, 'evm');
      expect(simulation.willRevert, false);
      final fee = simulation.fee;
      expect(fee?.exp, 18);
      expect(
        fee?.value,
        BigInt.from(simulation.gasLimit!) * BigInt.parse(simulation.gasPrice!),
      );
      expect(fee!.value, greaterThan(BigInt.zero));
      final call =
          (requests.firstWhere((r) => r['method'] == 'eth_call')['params']
                      as List)
                  .first
              as Map;
      expect((call['from'] as String).toLowerCase(), _owner);
      expect((call['to'] as String).toLowerCase(), _recipient);
      expect(
        BigInt.parse((call['value'] as String).substring(2), radix: 16),
        amount.value,
      );
      expect(
        requests.any((r) => (r['method'] as String).contains('send')),
        false,
      );
    },
  );

  test(
    'ERC-20 simulation targets the contract with encoded recipient and token units',
    () async {
      final simulation = await backend.simulateSend(
        to: _recipient,
        amount: Amount(BigInt.from(1234567), 6),
        asset: 'evm.1.$_contract',
      );
      printOnFailure(
        'AUDIT_ERC20_SIM ${jsonEncode({'chain': simulation.chain, 'revert': simulation.willRevert, 'calls': requests})}',
      );
      expect(simulation.chain, 'evm');
      expect(simulation.willRevert, false);
      expect(simulation.fee?.exp, 18);
      expect(simulation.fee?.value, greaterThan(BigInt.zero));
      final call =
          (requests.firstWhere((r) => r['method'] == 'eth_call')['params']
                      as List)
                  .first
              as Map;
      expect((call['to'] as String).toLowerCase(), _contract.toLowerCase());
      expect(
        call['data'],
        '0xa9059cbb${_recipient.substring(2).padLeft(64, '0')}${BigInt.from(1234567).toRadixString(16).padLeft(64, '0')}',
      );
      expect(
        requests.any((r) => (r['method'] as String).contains('send')),
        false,
      );
    },
  );

  test(
    'low-level EVM simulation accepts address/value calldata as a control',
    () async {
      final amount = Amount(BigInt.parse('123456789012345678'), 18);
      final sim = await transactions.simulate(
        UnsignedTransaction(
          type: 'evm',
          from: _owner,
          to: _recipient,
          value: amount,
        ),
      );
      expect(sim.willRevert, false);
      final call =
          (requests.firstWhere((r) => r['method'] == 'eth_call')['params']
                      as List)
                  .first
              as Map;
      expect(call['from'], _owner);
      expect(
        BigInt.parse((call['value'] as String).substring(2), radix: 16),
        amount.value,
      );
    },
  );

  test(
    'EVM allowance scan and revocation preview use the selected chain',
    () async {
      final scope = allowanceScope(ethereum.id, _owner, ethereumNetwork)!;
      final grants = await backend.client.tokens.allowances(
        account: scope.accountId,
        network: scope.networkId,
      );
      expect(grants.matches(scope), isTrue);
      expect(grants.chainId, '1');
      expect(grants.approvals.single.unlimited, isTrue);
      final preview = await AllowanceRevocation.prepare(
        client: backend.client,
        scope: scope,
        approval: grants.approvals.single,
        isCurrent: () => true,
      );
      expect(preview.canSign, isTrue);
      final effect = preview.simulation.effects.single;
      expect(effect.isErc20Approve, isTrue);
      expect(effect.amount, '0');
      expect(effect.from.toLowerCase(), _owner);
      expect(effect.to.toLowerCase(), _recipient);
      expect(preview.simulation.fee!.value, BigInt.from(21000 * 1000000000));
      final tx = preview.transaction;
      expect(tx.network, scope.networkId);
      expect(tx.from, scope.accountId);
      expect(tx.to.toLowerCase(), _contract.toLowerCase());
      expect(
        tx.data,
        '0x095ea7b3${_recipient.substring(2).padLeft(64, '0')}${'0' * 64}',
      );
      expect(tx.gas, 21000);
      expect(
        requests.any((r) => (r['method'] as String).contains('send')),
        false,
      );
    },
  );

  test('EVM MAX reserves a gas fee from its native balance', () async {
    final result = await transactions.maxSendable(
      from: ethereum.id,
      asset: 'evm.1.NATIVE',
    );
    expect(result.chain, 'evm');
    expect(result.balance.value, BigInt.parse('1000000000000000000'));
    expect(result.max.exp, 18);
    expect(result.fee.value, greaterThan(BigInt.zero));
    expect(result.max.value + result.fee.value, result.balance.value);
  });

  for (final symbol in ['BTC', 'BCH', 'LTC', 'DOGE']) {
    test(
      '$symbol uses LibWallet native balance and unsigned simulation fee',
      () async {
        final networks = NetworkApi(transport);
        final network = (await networks.list(
          testNet: false,
        )).singleWhere((n) => n.currencySymbol == symbol);
        await networks.update(
          network.id,
          rpc: 'http://127.0.0.1:${server.port}',
        );
        await networks.setCurrent(network.id);
        final accounts = AccountApi(
          _LocalRpc(transport, 'http://127.0.0.1:${server.port}'),
        );
        final key = KeyDescription.password('offline-test-fixture');
        final wallet = await WalletApi(transport).importMnemonic(
          name: 'Public fee preview fixture',
          mnemonic: _phrase,
          curve: 'secp256k1',
          keys: [key],
        );
        final account = await accounts.create(
          name: 'Public fee preview fixture',
          wallet: wallet.id,
          type: 'bitcoin',
          index: 0,
          keys: [key.toJson()],
        );
        final formats = await accounts.addressFormats(
          account.id,
          network: network.id,
        );
        final address = formats.formats.first.address;
        final asset = await accounts.nativeAsset(
          account.id,
          network: network.id,
        );
        expect(asset.key, 'bitcoin.${network.chainId}.NATIVE');
        expect(asset.amount.exp, 8);
        expect(asset.amount.value, BigInt.from(123456789));
        expect(network.txHistoryProvider, 'modchain');
        expect(requests.any((r) => r['method'] == 'modchain_assets'), true);
        final source = _Backend(_Client(transport, transactions), account.id);
        addTearDown(source.dispose);
        final simulation = await source.simulateSend(
          to: address,
          amount: Amount(BigInt.from(10000), 8),
          asset: 'bitcoin.${network.chainId}.NATIVE',
        );
        printOnFailure(
          'AUDIT_${symbol}_SIM ${jsonEncode({'chain': simulation.chain, 'revert': simulation.willRevert, 'reason': simulation.revertReason, 'fee': simulation.bitcoinFee, 'methods': requests.map((r) => r['method']).toList()})}',
        );
        expect(simulation.chain, 'bitcoin');
        expect(simulation.willRevert, isFalse);
        expect(simulation.fee?.exp, 8);
        expect(simulation.bitcoinFee, greaterThan(0));
        expect(simulation.fee?.value, BigInt.from(simulation.bitcoinFee!));
        expect(requests.any((r) => r['method'] == 'sendrawtransaction'), false);
      },
    );
  }
}
