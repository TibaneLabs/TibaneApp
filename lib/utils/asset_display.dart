import 'package:intl/intl.dart';

import '../constants/solana_constants.dart';

const bitcoinNativeAssetId = 'bitcoin.bitcoin.NATIVE';
final _solanaMint = RegExp(
  r'^(?:solana\.[^.]+\.)?([1-9A-HJ-NP-Za-km-z]{32,44})$',
);
final _usd = NumberFormat.currency(
  locale: 'en_US',
  symbol: r'$',
  decimalDigits: 2,
);

/// Presentation only: keep exact base units for inputs and confirmations.
String? formatSpecialAssetAmount(BigInt amount, int decimals, String? assetId) {
  if (assetId == bitcoinNativeAssetId) return _formatFixed(amount, decimals, 5);
  if (assetId == null) return null;
  final mint = _solanaMint.firstMatch(assetId)?.group(1);
  if (mint == null || mint == wsolMint) return null;

  final units = amount.abs();
  final scale = BigInt.from(10).pow(decimals);
  if (units < scale * BigInt.from(1000)) return null;
  for (final (power, suffix) in [(9, 'B'), (6, 'M'), (3, 'k')]) {
    final divisor = BigInt.from(10).pow(decimals + power);
    final rounded =
        (units * BigInt.from(100) + divisor ~/ BigInt.two) ~/ divisor;
    if (rounded >= BigInt.from(100) || power == 3) {
      return '${amount.isNegative ? '-' : ''}${_decimal(rounded, 2)}$suffix';
    }
  }
  return null;
}

String formatWalletAssetBalance(BigInt amount, int decimals, String assetId) {
  final special = formatSpecialAssetAmount(amount, decimals, assetId);
  if (special != null) return special;
  if (amount == BigInt.zero) return '0.0';
  if (amount.abs() < BigInt.from(10).pow(decimals) * BigInt.from(1000)) {
    return _formatFixed(amount, decimals, 4);
  }
  return formatTokenAmount(amount, decimals, displayDecimals: 4);
}

String formatUsdDisplay(double value) => _usd.format(value);

String _formatFixed(BigInt amount, int decimals, int digits) {
  final scale = BigInt.from(10).pow(decimals);
  final factor = BigInt.from(10).pow(digits);
  final rounded = (amount.abs() * factor + scale ~/ BigInt.two) ~/ scale;
  if (amount != BigInt.zero && rounded == BigInt.zero) {
    return '<${_decimal(BigInt.one, digits)}';
  }
  return '${amount.isNegative ? '-' : ''}${_decimal(rounded, digits)}';
}

String _decimal(BigInt units, int digits) {
  final value = units.toString().padLeft(digits + 1, '0');
  final split = value.length - digits;
  return '${value.substring(0, split)}.${value.substring(split)}';
}
