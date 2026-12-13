import 'package:flutter/material.dart';
import 'package:libwallet/libwallet.dart';

import '../../l10n/l10n.dart';
import '../../theme/tibane_theme.dart';

bool connectionBlocked(ConnectRequest request) =>
    request.originClassification == OriginClassification.phishing ||
    request.originWarnings.any((warning) => warning.isBlocking);

class ConnectionIdentity extends StatelessWidget {
  const ConnectionIdentity({super.key, required this.request, this.accountId});

  final ConnectRequest request;
  final String? accountId;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.tibaneColors;
    final wc = request.isWalletConnect;
    final peer = wc ? request.claimedPeer : null;
    final blocked = connectionBlocked(request);
    final reference = request.lookalikeOf;
    final recognized =
        !wc &&
        !blocked &&
        request.originTrusted &&
        request.originClassification == OriginClassification.trusted;
    // A revoked grant counts as new. No browsing history is required.
    final newGrant = accountId == null
        ? request.alreadyConnectedIds.isEmpty
        : !request.alreadyConnectedIds.contains(accountId);
    final (title, color) = switch (request.originClassification) {
      _ when blocked => (l10n.connectConsentBlocked, colors.error),
      _ when wc => (l10n.wcProposalConnectingTo, colors.warning),
      OriginClassification.lookalike => (
        reference == null
            ? l10n.connectConsentAddressWarning
            : l10n.connectConsentSimilar,
        colors.error,
      ),
      _ when recognized => (l10n.connectConsentKnown, colors.cyan),
      _ => (l10n.connectConsentUnknown, colors.warning),
    };
    final similar =
        !wc &&
        !blocked &&
        request.originClassification == OriginClassification.lookalike;
    final warnings = <String>{
      for (final warning in request.originWarnings)
        if (!(warning.code == 'lookalike' && similar && reference != null))
          _warningText(l10n, warning),
    };
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          _ConsentLine(
            blocked || similar
                ? Icons.warning_amber_rounded
                : Icons.info_outline,
            title,
            color: color,
          ),
          if (peer != null) ...[
            if (peer.name.isNotEmpty) Text(peer.name),
            if (peer.url.isNotEmpty) Text(peer.url),
          ],
          if (recognized && request.knownName?.isNotEmpty == true)
            Text(request.knownName!),
          if (similar && reference != null) ...[
            Text(reference.name),
            Text(reference.origin, style: context.tibaneMono()),
          ],
          if (!wc && request.originUnicode != request.origin) ...[
            const SizedBox(height: 8),
            Text(l10n.connectConsentUnicode),
            Text(request.originUnicode, style: context.tibaneMono()),
          ],
          for (final warning in warnings) ...[
            const SizedBox(height: 8),
            Text(warning, style: TextStyle(color: colors.warning)),
          ],
          if (newGrant && !wc && !blocked) ...[
            const SizedBox(height: 8),
            Text(l10n.connectConsentNew),
          ],
        ],
      ),
    );
  }

  String _warningText(AppLocalizations l10n, TxSignWarning warning) =>
      switch (warning.code) {
        'punycode' ||
        'mixed_script' ||
        'confusable_script' => l10n.connectConsentAddressWarning,
        'invalid_punycode' => l10n.connectConsentEncoding,
        'origin_userinfo' => l10n.connectConsentUserInfo,
        'trusted_host_other_origin' => l10n.connectConsentOtherOrigin,
        'ip_address' => l10n.connectConsentIp,
        'loopback_origin' => l10n.connectConsentLocal,
        'insecure_origin' => l10n.connectConsentHttp,
        _ => warning.message.isNotEmpty ? warning.message : warning.code,
      };
}

class ConnectionPermissions extends StatelessWidget {
  const ConnectionPermissions({
    super.key,
    this.disclosure,
    this.permissions = const [],
  });

  final ConnectDisclosure? disclosure;
  final List<String> permissions;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final signing = switch ((
      disclosure?.requestSignatures ?? true,
      disclosure?.requestTransactions ?? true,
    )) {
      (true, true) => l10n.connectConsentSignAndSend,
      (true, false) => l10n.connectConsentSign,
      (false, true) => l10n.connectConsentSend,
      (false, false) => null,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          l10n.connectConsentAccess,
          style: Theme.of(context).textTheme.titleSmall,
        ),
        if (disclosure?.accountRead ?? true) ...[
          const SizedBox(height: 8),
          _ConsentLine(Icons.visibility_outlined, l10n.connectConsentRead),
        ],
        if (signing != null) ...[
          const SizedBox(height: 8),
          _ConsentLine(Icons.draw_outlined, signing),
        ],
        if (permissions.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(l10n.connectConsentRequested),
          Text(permissions.join(', '), style: context.tibaneMono()),
        ],
      ],
    );
  }
}

class _ConsentLine extends StatelessWidget {
  const _ConsentLine(this.icon, this.text, {this.color});

  final IconData icon;
  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, color: color ?? context.tibaneColors.textMuted, size: 18),
        const SizedBox(width: 8),
        Expanded(
          child: Text(text, style: TextStyle(color: color, fontSize: 14)),
        ),
      ],
    );
  }
}
