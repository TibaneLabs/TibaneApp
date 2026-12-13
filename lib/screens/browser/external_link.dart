import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../theme/tibane_theme.dart';

enum ExternalLinkPolicy { navigate, ask, refuse }

/// What the embedded browser does with a navigation to [uri].
///
/// Web pages load in place. Anything else would leave the browser for
/// another app: only the top-level page may ask for that, and only for a
/// scheme another app handles. Schemes that reach local content or run code
/// (`file:`, `content:`, `javascript:`, `data:`, Android `intent:`) are
/// refused, as is any link from an embedded frame (ads, iframes) to another
/// app.
ExternalLinkPolicy externalLinkPolicy(Uri uri, {required bool mainFrame}) {
  final scheme = uri.scheme.toLowerCase();
  if (scheme == 'http' || scheme == 'https' || scheme == 'about') {
    return ExternalLinkPolicy.navigate;
  }
  const refused = {
    '',
    'file',
    'content',
    'javascript',
    'data',
    'blob',
    'intent',
    'android-app',
    'chrome',
  };
  if (!mainFrame || refused.contains(scheme)) return ExternalLinkPolicy.refuse;
  return ExternalLinkPolicy.ask;
}

/// What the prompt names as the destination: the scheme and host (or the
/// start of the path), never the whole link, which can carry a long or
/// misleading query.
String externalLinkLabel(Uri uri) {
  final rest = uri.host.isNotEmpty ? uri.host : uri.path;
  final short = rest.length > 48 ? '${rest.substring(0, 48)}…' : rest;
  return short.isEmpty ? '${uri.scheme}:' : '${uri.scheme}:$short';
}

Future<bool> confirmExternalLink(BuildContext context, Uri uri) async {
  final l10n = context.l10n;
  return await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(l10n.browserExternalTitle),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(l10n.browserExternalBody),
              const SizedBox(height: 12),
              Text(
                externalLinkLabel(uri),
                key: const Key('external-link-target'),
                style: ctx.tibaneMono(fontSize: 13),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(l10n.actionCancel),
            ),
            TextButton(
              key: const Key('external-link-open'),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(l10n.browserExternalOpen),
            ),
          ],
        ),
      ) ==
      true;
}
