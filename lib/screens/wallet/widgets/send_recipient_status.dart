import 'package:flutter/material.dart';
import 'package:libwallet/libwallet.dart' show RecipientCheck;

import '../../../l10n/l10n.dart';
import '../../../theme/tibane_theme.dart';

/// Describes local evidence for the destination. A past payment or a saved
/// name does not establish ownership, so the full destination stays visible.
class SendRecipientStatus extends StatelessWidget {
  const SendRecipientStatus({
    super.key,
    required this.check,
    required this.denylisted,
    required this.firstTime,
  });

  final RecipientCheck? check;
  final bool denylisted;
  final bool firstTime;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.tibaneColors;
    final (icon, label, color) = switch (check) {
      _ when denylisted => (
        Icons.block,
        l10n.sendRecipientBlocked,
        colors.error,
      ),
      RecipientCheck(isOwnAccount: true) => (
        Icons.account_balance_wallet_outlined,
        l10n.sendRecipientOwnAccount,
        colors.textMuted,
      ),
      RecipientCheck(isContact: true) => (
        Icons.contacts_outlined,
        l10n.sendRecipientSavedContact,
        colors.textMuted,
      ),
      RecipientCheck(sentBefore: true) => (
        Icons.history,
        l10n.sendRecipientSentBefore,
        colors.textMuted,
      ),
      _ when firstTime => (
        Icons.person_add_alt,
        l10n.sendRecipientFirstTime,
        colors.warning,
      ),
      _ => (Icons.info_outline, l10n.sendRecipientUnavailable, colors.warning),
    };
    final detail = denylisted
        ? check?.denylistLabel
        : check?.isContact == true && check?.isOwnAccount == false
        ? check?.contactName
        : null;
    final similar =
        check?.lookalikes.map((m) => m.address).toSet() ?? const <String>{};
    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 18, color: color),
            const SizedBox(width: 6),
            Flexible(
              child: Text(label, style: TextStyle(color: color, fontSize: 13)),
            ),
          ],
        ),
        if (detail != null && detail.trim().isNotEmpty)
          Text(detail, textAlign: TextAlign.center),
        for (final address in similar) ...[
          const SizedBox(height: 12),
          Text(
            l10n.sendRecipientSimilarAddress,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: colors.warning,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            address,
            textAlign: TextAlign.center,
            style: context.tibaneMono(color: colors.warning, fontSize: 14),
          ),
        ],
      ],
    );
  }
}
