import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../services/wallet/unified_account.dart';
import '../../../theme/tibane_theme.dart';
import '../../../widgets/network_logos.dart';

class OrangeNetworkMark extends StatelessWidget {
  const OrangeNetworkMark({
    super.key,
    required this.chain,
    this.size = regularSize,
  });

  static const regularSize = 34.0;
  final String chain;
  final double size;

  @override
  Widget build(BuildContext context) {
    final orange = context.tibaneColors.orange;
    final asset = orangeNetworkLogoAssetForChain(chain);
    final scale = size / regularSize;
    final Widget fallback =
        isBitcoinFamilyChain(chain) &&
            (chain == 'bitcoin' || chain == 'bitcoin-cash')
        ? Transform.rotate(
            angle: chain == 'bitcoin-cash' ? -math.pi / 10 : 0,
            child: Icon(
              Icons.currency_bitcoin,
              size: 20 * scale,
              color: orange,
            ),
          )
        : Center(
            child: Text(
              chainTicker(chain),
              style: context
                  .tibaneMono(fontSize: 10 * scale, color: orange)
                  .copyWith(fontWeight: FontWeight.w800),
            ),
          );
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: orange.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(9 * scale),
        border: Border.all(color: orange.withValues(alpha: 0.24), width: scale),
      ),
      child: asset == null
          ? fallback
          : Padding(
              padding: EdgeInsets.all(7 * scale),
              child: Image.asset(
                asset,
                fit: BoxFit.contain,
                errorBuilder: (_, _, _) => fallback,
              ),
            ),
    );
  }
}
