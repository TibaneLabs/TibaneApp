import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../l10n/l10n.dart';

const _channel = MethodChannel('net.tibane.tibaneapp/recovery_privacy');

/// Keep capture protection active across overlapping recovery routes, including
/// their transition animations. No recovery data is sent to the screen shield.
mixin RecoveryPrivacy<T extends StatefulWidget> on State<T> {
  static int _routes = 0;
  bool _registered = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_registered || !(Platform.isAndroid || Platform.isIOS)) return;
    _registered = true;
    if (_routes++ == 0) {
      unawaited(_shield(context.l10n.recoveryCaptureShield));
    }
  }

  @override
  void dispose() {
    if (_registered && --_routes == 0) unawaited(_shield(null));
    super.dispose();
  }

  static Future<void> _shield(String? message) async {
    try {
      await _channel.invokeMethod<void>('shield', message);
    } on PlatformException {
      debugPrint('Recovery screen protection unavailable');
    } on MissingPluginException {
      debugPrint('Recovery screen protection unsupported');
    }
  }
}

/// Only ask for a decision here. The caller reads the value after checking
/// that the original reveal is still active.
Future<bool> confirmRecoveryCopy(BuildContext context) async {
  final l10n = context.l10n;
  return await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(l10n.recoveryCopyTitle),
          content: Text(l10n.recoveryCopyWarning),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(l10n.actionCancel),
            ),
            OutlinedButton(
              key: const Key('confirm-recovery-copy'),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(l10n.actionCopy),
            ),
          ],
        ),
      ) ==
      true;
}

Future<void> copyRecoveryValue(String value) async {
  if (Platform.isAndroid || Platform.isIOS) {
    await _channel.invokeMethod<void>('copy', value);
  } else {
    await Clipboard.setData(ClipboardData(text: value));
  }
}
