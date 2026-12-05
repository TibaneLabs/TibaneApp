import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tibaneapp/services/rpc_service.dart';
import 'package:tibaneapp/services/swap_receipt_journal.dart';

const _receipt = SwapReceipt(
  id: 'order',
  orderId: 'order',
  hash: 'original-hash',
  isSolana: false,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'receipt survives reopening, is scoped, and is removed by reset',
    () async {
      final journal = SwapReceiptJournal();
      await journal.record('eth:account-a', _receipt);
      final reopened = SwapReceiptJournal();
      final saved = (await reopened.read('eth:account-a')).single;
      expect(saved.hash, 'original-hash');
      expect(saved.orderId, 'order');
      expect(saved.usesNativeAsset, isNull);
      expect(await reopened.read('eth:account-b'), isEmpty);
      expect(await reopened.read('sol:account-a'), isEmpty);
      await reopened.clear();
      expect(await journal.read('eth:account-a'), isEmpty);
    },
  );

  test('native swap metadata survives restart and status updates', () async {
    final journal = SwapReceiptJournal();
    await journal.record(
      'eth:account-a',
      const SwapReceipt(id: 'order', isSolana: false, usesNativeAsset: true),
    );
    final saved = (await journal.read('eth:account-a')).single;
    expect(saved.usesNativeAsset, isTrue);
    await journal.record(
      'eth:account-a',
      saved.update('confirmed-hash', SolanaSignatureStatus.confirmed),
    );
    expect(
      (await journal.read('eth:account-a')).single.usesNativeAsset,
      isTrue,
    );
  });

  test(
    'status error and missing provider hash keep the original hash',
    () async {
      final unavailable = await checkSwapReceipt(
        _receipt,
        network: null,
        orderStatus: (_) async => throw StateError('temporarily unavailable'),
      );
      expect(unavailable.hash, _receipt.hash);
      expect(unavailable.status, SolanaSignatureStatus.pending);
      final pending = await checkSwapReceipt(
        _receipt,
        network: null,
        orderStatus: (_) async =>
            (txHash: '', isSuccess: false, isFailed: false),
      );
      expect(pending.hash, _receipt.hash);
      expect(pending.orderId, _receipt.orderId);
    },
  );

  test('a delayed order discovers its hash and settles', () async {
    final confirmed = await checkSwapReceipt(
      const SwapReceipt(id: 'order', orderId: 'order', isSolana: false),
      network: null,
      orderStatus: (_) async =>
          (txHash: 'final-hash', isSuccess: true, isFailed: false),
    );
    expect(confirmed.status, SolanaSignatureStatus.confirmed);
    expect(confirmed.hash, 'final-hash');
    final journal = SwapReceiptJournal();
    await journal.record('eth:account-a', confirmed);
    await journal.record('eth:account-a', _receipt);
    expect((await journal.read('eth:account-a')).single.hash, 'final-hash');
  });
}
