import 'package:flutter_test/flutter_test.dart';
import 'package:libwallet/libwallet.dart';
import 'package:tibaneapp/services/wallet/libwallet_backend.dart';
import 'package:tibaneapp/utils/wallet_error.dart';

const _resetDuringSimulation =
    'env error: rpc simulateTransaction request failed: io error: Connection reset by peer (os error 54)';

class _Transport implements Transport {
  Object? error;
  int transientMaxFailures = 0;
  int transientSimulationFailures = 0;
  int returnedSimulationFailures = 0;
  bool successfulSimulation = false;
  final calls = <String>[];
  Map<String, dynamic>? transaction;

  @override
  Future<dynamic> request(
    String path,
    String verb, [
    Map<String, dynamic>? params,
  ]) async {
    calls.add(path);
    transaction = params;
    if (path == 'Account/source-account') {
      return {
        'Id': 'source-account',
        'Type': 'ethereum',
        'Address': '0x1111111111111111111111111111111111111111',
        'Created': '2026-01-01T00:00:00Z',
        'Updated': '2026-01-01T00:00:00Z',
      };
    }
    if (error != null) throw error!;
    if (path == 'Transaction:simulate' && transientSimulationFailures-- > 0) {
      throw const LibwalletException(
        code: '500',
        message:
            'env error: rpc getLatestBlockhash request failed: unexpected end of response',
      );
    }
    if (path == 'Transaction:simulate' && returnedSimulationFailures-- > 0) {
      return {
        'chain': 'solana',
        'willRevert': true,
        'revertReason': _resetDuringSimulation,
      };
    }
    if (path == 'Transaction:maxSendable') {
      if (transientMaxFailures-- > 0) {
        throw StateError('Resource temporarily unavailable (os error 35)');
      }
      return {
        'chain': 'solana',
        'max': {'v': '1234567', 'e': 9},
        'balance': {'v': '2125447', 'e': 9},
        'fee': {'v': '5000', 'e': 9},
      };
    }
    return {
      'chain': 'solana',
      'willRevert': !successfulSimulation,
      if (!successfulSimulation) 'revertReason': 'insufficient funds',
    };
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Client implements LibwalletClient {
  _Client(Transport transport)
    : transactions = TransactionApi(transport),
      accounts = AccountApi(transport);
  @override
  final TransactionApi transactions;
  @override
  final AccountApi accounts;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Backend extends LibwalletBackend {
  _Backend(this.client);
  final LibwalletClient client;
  bool evm = false;
  String selectedAccount = 'source-account';
  @override
  String? get accountId => selectedAccount;
  @override
  Future<LibwalletClient> ensureClient() async => client;
  @override
  Network get currentNetwork => Network(
    id: 'solana',
    type: evm ? NetworkType.evm : NetworkType.solana,
    chainId: evm ? '1' : 'mainnet',
    name: 'Solana',
    rpc: '',
    currencySymbol: 'SOL',
    currencyDecimals: 9,
    blockExplorer: '',
    testNet: false,
    priority: 0,
    created: DateTime(2026),
    updated: DateTime(2026),
  );
}

void main() {
  late _Transport transport;
  late _Backend backend;
  setUp(() {
    transport = _Transport();
    backend = _Backend(_Client(transport));
  });
  tearDown(() => backend.dispose());

  test(
    'native MAX retries temporary read errors without changing the contract',
    () async {
      transport.transientMaxFailures = 2;
      final result = await backend.maxSendable(
        asset: 'solana.mainnet.NATIVE',
        to: 'recipient',
      );
      expect(result.max.value, BigInt.from(1234567));
      expect(transport.calls, List.filled(3, 'Transaction:maxSendable'));
      expect(transport.transaction!['from'], 'source-account');
    },
  );

  test('native MAX does not retry a permanent error', () async {
    transport.error = StateError('Insufficient funds');
    await expectLater(backend.maxSendable(), throwsStateError);
    expect(transport.calls, ['Transaction:maxSendable']);
  });

  test(
    'send uses official simulation and preserves a failed preview',
    () async {
      final simulation = await backend.simulateSend(
        to: 'recipient',
        amount: Amount(BigInt.from(1000000), 9),
        asset: 'solana.mainnet.NATIVE',
      );
      expect(transport.calls, ['Transaction:simulate']);
      expect(transport.transaction!['from'], 'source-account');
      expect(transport.transaction!['asset'], 'solana.mainnet.NATIVE');
      expect(simulation.willRevert, isTrue);
      expect(simulation.revertReason, 'insufficient funds');
    },
  );

  test('simulation exceptions must not become successful previews', () async {
    transport.error = StateError('RPC unavailable');
    await expectLater(
      backend.simulateSend(
        to: 'recipient',
        amount: Amount(BigInt.from(1000000), 6),
        asset: 'solana.mainnet.fixture-mint',
      ),
      throwsStateError,
    );
    expect(transport.calls, ['Transaction:simulate']);
  });

  test(
    'simulation retries incomplete RPC reads but preserves a revert',
    () async {
      transport.transientSimulationFailures = 2;
      final simulation = await backend.simulateSend(
        to: 'recipient',
        amount: Amount(BigInt.from(1000000), 9),
        asset: 'solana.mainnet.NATIVE',
      );
      expect(transport.calls, List.filled(3, 'Transaction:simulate'));
      expect(simulation.willRevert, isTrue);
      expect(simulation.revertReason, 'insufficient funds');
    },
  );

  test(
    'simulation stops after three failed reads and never broadcasts',
    () async {
      transport.transientSimulationFailures = 10;
      await expectLater(
        backend.simulateSend(
          to: 'recipient',
          amount: Amount(BigInt.from(1000000), 9),
          asset: 'solana.mainnet.NATIVE',
        ),
        throwsA(
          isA<WalletError>()
              .having(
                (error) => error.key,
                'key',
                WalletErrorKey.sendSimulationRpcUnavailable,
              )
              .having(
                (error) => error.raw,
                'raw',
                contains('unexpected end of response'),
              ),
        ),
      );
      expect(transport.calls, List.filled(3, 'Transaction:simulate'));
    },
  );

  test('retry handles a reset reported inside a would-revert result', () async {
    transport.returnedSimulationFailures = 2;
    transport.successfulSimulation = true;
    final result = await backend.simulateSend(
      to: 'recipient',
      amount: Amount(BigInt.from(1000000), 9),
      asset: 'solana.mainnet.NATIVE',
    );
    expect(result.willRevert, isFalse);
    expect(transport.calls, List.filled(3, 'Transaction:simulate'));
  });

  test(
    'a persistent returned RPC failure never reaches the review sheet',
    () async {
      transport.returnedSimulationFailures = 10;
      await expectLater(
        backend.simulateSend(
          to: 'recipient',
          amount: Amount(BigInt.from(1000000), 9),
          asset: 'solana.mainnet.NATIVE',
        ),
        throwsA(
          isA<WalletError>()
              .having(
                (error) => error.key,
                'key',
                WalletErrorKey.sendSimulationRpcUnavailable,
              )
              .having((error) => error.raw, 'raw', _resetDuringSimulation),
        ),
      );
      expect(transport.calls, List.filled(3, 'Transaction:simulate'));
    },
  );

  test('server unavailability thrown before preview is retried', () async {
    transport.error = const LibwalletException(
      code: '503',
      message: 'env error: Server unavailable. Try again later.',
    );
    await expectLater(
      backend.simulateSend(
        to: 'recipient',
        amount: Amount(BigInt.from(1000000), 9),
        asset: 'solana.mainnet.NATIVE',
      ),
      throwsA(
        isA<WalletError>()
            .having(
              (error) => error.key,
              'key',
              WalletErrorKey.sendSimulationRpcUnavailable,
            )
            .having((error) => error.code, 'code', '503'),
      ),
    );
    expect(transport.calls, List.filled(3, 'Transaction:simulate'));
  });

  test('simulation never retries certificate or permanent errors', () async {
    for (final message in [
      'env error: rpc getLatestBlockhash request failed: tls: UnknownIssuer',
      'Insufficient funds',
      'bad account pubkey',
    ]) {
      transport.calls.clear();
      transport.error = LibwalletException(code: '500', message: message);
      await expectLater(
        backend.simulateSend(
          to: 'recipient',
          amount: Amount(BigInt.from(1000000), 9),
          asset: 'solana.mainnet.NATIVE',
        ),
        throwsA(isA<LibwalletException>()),
      );
      expect(transport.calls, ['Transaction:simulate']);
    }
  });

  test('simulation retry stops when the selected account changes', () async {
    transport.transientSimulationFailures = 2;
    final pending = backend.simulateSend(
      to: 'recipient',
      amount: Amount(BigInt.from(1000000), 9),
      asset: 'solana.mainnet.NATIVE',
    );
    await Future<void>.delayed(Duration.zero);
    backend.selectedAccount = 'other-account';
    await expectLater(pending, throwsStateError);
    expect(transport.calls, ['Transaction:simulate']);
  });

  test(
    'EVM simulation still uses the public sender, not its account ID',
    () async {
      backend.evm = true;
      await backend.simulateSend(
        to: '0x2222222222222222222222222222222222222222',
        amount: Amount(BigInt.from(1000000), 18),
        asset: 'evm.1.NATIVE',
      );
      expect(transport.calls, [
        'Account/source-account',
        'Transaction:simulate',
      ]);
      expect(
        transport.transaction!['from'],
        '0x1111111111111111111111111111111111111111',
      );
      expect(transport.transaction!['type'], 'evm');
    },
  );
}
