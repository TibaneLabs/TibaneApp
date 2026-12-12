class PortfolioPosition24h {
  final double currentValueUsd;
  final double? percentChange24h;

  const PortfolioPosition24h({
    required this.currentValueUsd,
    required this.percentChange24h,
  });
}

class PortfolioPerformance24h {
  final double amountUsd;
  final double percent;
  final bool isPartial;

  const PortfolioPerformance24h({
    required this.amountUsd,
    required this.percent,
    this.isPartial = false,
  });
}

/// Calculates market movement over the last 24 hours using today's quantities.
/// Deposits and withdrawals are therefore not counted as profit or loss.
/// In strict mode, an asset without a usable 24-hour quote prevents a total.
/// In partial mode, exclude that asset from both time periods and flag the result.
PortfolioPerformance24h? calculatePortfolioPerformance24h(
  Iterable<PortfolioPosition24h> positions, {
  bool allowPartial = false,
}) {
  var currentTotal = 0.0;
  var previousTotal = 0.0;
  var hasPosition = false;
  var isPartial = false;

  for (final position in positions) {
    final current = position.currentValueUsd;
    if (!current.isFinite || current <= 0) continue;
    final change = position.percentChange24h;
    if (change == null || !change.isFinite || change <= -100) {
      if (!allowPartial) return null;
      isPartial = true;
      continue;
    }

    hasPosition = true;
    currentTotal += current;
    previousTotal += current / (1 + change / 100);
  }

  if (!hasPosition || previousTotal <= 0 || !previousTotal.isFinite) {
    return null;
  }
  final amount = currentTotal - previousTotal;
  return PortfolioPerformance24h(
    amountUsd: amount,
    percent: amount / previousTotal * 100,
    isPartial: isPartial,
  );
}
