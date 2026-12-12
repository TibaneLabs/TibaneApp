import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:google_fonts/google_fonts.dart';

import '../l10n/l10n.dart';
import '../theme/tibane_theme.dart';
import 'tibane_card.dart';
import 'token_icon.dart';

class TokenPickerTile extends StatelessWidget {
  final String mint;
  final String name;
  final String? symbol;
  final String? imageUrl;
  final Widget? trailing;
  final bool framed;
  final bool verified;
  final VoidCallback onTap;

  const TokenPickerTile({
    super.key,
    required this.mint,
    required this.name,
    this.symbol,
    this.imageUrl,
    this.trailing,
    this.framed = false,
    this.verified = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final content = Row(
      children: [
        TokenIcon(
          imageUrl: imageUrl,
          mint: mint,
          symbol: symbol ?? '?',
          size: 43.2,
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Flexible(
                    child: Text(
                      name,
                      style: TextStyle(
                        color: context.tibaneColors.text,
                        fontSize: 17.5,
                        fontWeight: FontWeight.w600,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (verified) ...[
                    const SizedBox(width: 4),
                    const VerifiedTokenBadge(),
                  ],
                ],
              ),
              if (symbol != null)
                Text(
                  '\$$symbol',
                  style: GoogleFonts.dmSans(
                    textStyle: context.tibaneMono(
                      fontSize: 12.65,
                      color: context.tibaneColors.textMuted,
                    ),
                    fontWeight: FontWeight.w500,
                  ).copyWith(fontFamilyFallback: cjkFallback),
                  overflow: TextOverflow.ellipsis,
                ),
            ],
          ),
        ),
        if (trailing != null) ...[const SizedBox(width: 8), trailing!],
      ],
    );
    if (framed) {
      return TibaneCard(
        onTap: onTap,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: content,
      );
    }
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: content,
      ),
    );
  }
}

class VerifiedTokenBadge extends StatelessWidget {
  const VerifiedTokenBadge({super.key});

  @override
  Widget build(BuildContext context) => Tooltip(
    message: context.l10n.tokenVerified,
    child: SvgPicture.asset(
      'assets/icons/verified-orange.svg',
      colorMapper: const _VerifiedBadgeColors(),
      width: 16,
      height: 16,
    ),
  );
}

class _VerifiedBadgeColors extends ColorMapper {
  const _VerifiedBadgeColors();

  @override
  Color substitute(
    String? id,
    String elementName,
    String attributeName,
    Color color,
  ) => elementName == 'path' && attributeName == 'fill'
      ? TibaneColors.orange
      : color;
}
