import 'package:flutter_test/flutter_test.dart';
import 'package:tibaneapp/constants/solana_constants.dart';
import 'package:tibaneapp/utils/asset_display.dart';

void main() {
  test('BTC keeps five places without masking a dust balance as zero', () {
    String btc(int sats) =>
        formatWalletAssetBalance(BigInt.from(sats), 8, bitcoinNativeAssetId);
    expect(btc(10000), '0.00010');
    expect(btc(123456789), '1.23457');
    expect(btc(1), '<0.00001');
    expect(btc(0), '0.00000');
  });

  test('Solana token summaries show two places on k/M/B suffixes', () {
    String spl(int units) =>
        formatWalletAssetBalance(BigInt.from(units), 3, chiefPussyMint);
    expect(spl(3453600), '3.45k');
    expect(spl(321540000), '321.54k');
    expect(spl(5120123000), '5.12M');
    expect(spl(999999000), '1.00M');
    expect(spl(500), '0.5000');
  });

  test('ETH and other native assets keep their existing wallet precision', () {
    expect(
      formatWalletAssetBalance(
        BigInt.parse('5000000000000000'),
        18,
        'evm.1.NATIVE',
      ),
      '0.0050',
    );
    expect(formatWalletAssetBalance(BigInt.one, 18, 'evm.1.NATIVE'), '<0.0001');
    expect(
      formatWalletAssetBalance(
        BigInt.from(3453600),
        3,
        'bitcoin.litecoin.NATIVE',
      ),
      '3.4536K',
    );
    expect(formatSpecialAssetAmount(BigInt.from(3453600), 3, wsolMint), isNull);
    expect(
      formatSpecialAssetAmount(
        BigInt.from(3453600),
        3,
        '0x1234567890abcdef1234567890abcdef12345678',
      ),
      isNull,
    );
    expect(formatUsdDisplay(50800), r'$50,800.00');
    expect(formatUsdDisplay(2300.456), r'$2,300.46');
  });
}
