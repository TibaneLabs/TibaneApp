import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../theme/tibane_theme.dart';
import '../../widgets/gradient_button.dart';

Future<bool?> showMpcRemovalIntro(BuildContext context, String walletName) =>
    Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => MpcRemovalIntroScreen(walletName: walletName),
      ),
    );

class MpcRemovalIntroScreen extends StatefulWidget {
  const MpcRemovalIntroScreen({super.key, required this.walletName});

  final String walletName;

  @override
  State<MpcRemovalIntroScreen> createState() => _MpcRemovalIntroScreenState();
}

class _MpcRemovalIntroScreenState extends State<MpcRemovalIntroScreen> {
  int _step = 0;
  bool _agreed = false;

  void _back() {
    FocusScope.of(context).unfocus();
    if (_step == 0) {
      Navigator.of(context).pop(false);
    } else {
      setState(() {
        _step--;
        _agreed = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.tibaneColors;
    final finalStep = _step == 2;
    final steps = [
      (
        Icons.phonelink_erase_outlined,
        l10n.mpcRemoveDeviceTitle,
        l10n.mpcRemoveDeviceBody,
      ),
      (
        Icons.cloud_download_outlined,
        l10n.mpcRemoveBackupTitle,
        l10n.mpcRemoveBackupBody,
      ),
      (
        Icons.warning_amber_outlined,
        l10n.mpcRemoveConfirmTitle,
        l10n.mpcRemoveConfirmBody,
      ),
    ];
    final (icon, title, body) = steps[_step];
    final phrase = l10n.walletDetailsRemoveConfirmPhrase;
    return PopScope<bool>(
      canPop: _step == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Scaffold(
        backgroundColor: colors.background,
        appBar: AppBar(title: Text(l10n.mpcRemoveDeviceTitle)),
        body: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
                child: Semantics(
                  label: l10n.mpcIntroProgress(_step + 1, steps.length),
                  child: Row(
                    children: [
                      for (var i = 0; i < steps.length; i++) ...[
                        if (i != 0) const SizedBox(width: 6),
                        Expanded(
                          child: Container(
                            height: 4,
                            decoration: BoxDecoration(
                              color: i <= _step ? colors.orange : colors.border,
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  key: ValueKey(_step),
                  padding: const EdgeInsets.fromLTRB(24, 22, 24, 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Icon(
                        icon,
                        color: finalStep ? colors.error : colors.orange,
                        size: 48,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        title,
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.headlineSmall
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      if (_step == 0 &&
                          widget.walletName.trim().isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text(widget.walletName, textAlign: TextAlign.center),
                      ],
                      const SizedBox(height: 10),
                      Text(
                        body,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: colors.textMuted,
                          fontSize: 16,
                          height: 1.4,
                        ),
                      ),
                      if (finalStep) ...[
                        const SizedBox(height: 16),
                        Text(
                          l10n.walletDetailsRemoveConfirmInstruction(phrase),
                        ),
                        const SizedBox(height: 8),
                        TextField(
                          key: const Key('mpc-removal-phrase'),
                          autocorrect: false,
                          enableSuggestions: false,
                          textInputAction: TextInputAction.done,
                          decoration: InputDecoration(
                            hintText: l10n.walletDetailsRemoveConfirmHint(
                              phrase,
                            ),
                          ),
                          onChanged: (value) =>
                              setState(() => _agreed = value.trim() == phrase),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 4, 24, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (finalStep)
                      FilledButton(
                        key: const Key('mpc-removal-confirm'),
                        style: FilledButton.styleFrom(
                          backgroundColor: colors.error,
                          foregroundColor: Theme.of(
                            context,
                          ).colorScheme.onError,
                          minimumSize: const Size.fromHeight(48),
                        ),
                        onPressed: _agreed
                            ? () {
                                FocusScope.of(context).unfocus();
                                Navigator.of(context).pop(true);
                              }
                            : null,
                        child: Text(l10n.actionRemove),
                      )
                    else
                      GradientButton(
                        key: const Key('mpc-removal-next'),
                        label: l10n.actionNext,
                        expanded: true,
                        onPressed: () => setState(() => _step++),
                      ),
                    const SizedBox(height: 4),
                    TextButton(
                      key: const Key('mpc-removal-back'),
                      onPressed: _back,
                      child: Text(l10n.actionBack),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
