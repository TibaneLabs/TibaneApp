import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../services/wallet/initial_backup_pending.dart';
import '../../theme/tibane_theme.dart';
import '../../widgets/gradient_button.dart';
import 'inapp_export_screen.dart';

const String _backupIllustrationAsset = 'assets/backupimg.png';
const double _backupIllustrationAspectRatio = 960 / 639;
const Color _backupScreenBackground = Color(0xFF06050A);

class PostCreateBackupScreen extends StatelessWidget {
  const PostCreateBackupScreen({
    super.key,
    required this.walletId,
    required this.onDone,
  });

  final String walletId;
  final VoidCallback onDone;

  Future<void> _openManualBackup(BuildContext context) async {
    final completed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => InAppExportScreen(initialBackupWalletId: walletId),
      ),
    );
    if (completed != true) return;
    await InitialBackupPending.clear(walletId);
    if (context.mounted) onDone();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;

    return PopScope(
      canPop: false,
      child: _BackupNoticeScreen(
        title: l10n.postCreateBackupTitle,
        body: l10n.postCreateBackupBody,
        primaryLabel: l10n.postCreateBackupButton,
        onPrimary: () => _openManualBackup(context),
      ),
    );
  }
}

class MpcActivationWarningScreen extends StatelessWidget {
  const MpcActivationWarningScreen({super.key, this.body});

  final String? body;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return _BackupNoticeScreen(
      title: l10n.mpcActivationBackupWarningTitle,
      body: body ?? l10n.mpcActivationBackupWarningBody,
      acknowledgement: l10n.mpcBackupAcknowledgement,
      primaryLabel: l10n.mpcBackupUnderstand,
      secondaryLabel: l10n.actionCancel,
      onPrimary: () => Navigator.of(context).pop(true),
      onSecondary: () => Navigator.of(context).pop(false),
      filledSecondary: true,
    );
  }
}

class _BackupNoticeScreen extends StatelessWidget {
  const _BackupNoticeScreen({
    required this.title,
    required this.body,
    this.acknowledgement,
    required this.primaryLabel,
    this.secondaryLabel,
    required this.onPrimary,
    this.onSecondary,
    this.filledSecondary = false,
  });

  final String title;
  final String body;
  final String? acknowledgement;
  final String primaryLabel;
  final String? secondaryLabel;
  final VoidCallback onPrimary;
  final VoidCallback? onSecondary;
  final bool filledSecondary;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Theme.of(context).brightness == Brightness.dark
          ? _backupScreenBackground
          : context.tibaneColors.background,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final compactHeight = constraints.maxHeight < 720;
            final horizontalPadding = constraints.maxWidth < 360 ? 24.0 : 32.0;
            final paragraphs = body.split('\n\n');
            return Padding(
              padding: EdgeInsets.fromLTRB(
                horizontalPadding,
                0,
                horizontalPadding,
                compactHeight ? 12 : 20,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Flexible(
                    child: SingleChildScrollView(
                      padding: EdgeInsets.only(top: compactHeight ? 6 : 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _BackupIllustrationSlot(
                            maxWidth: math.max(
                              0,
                              constraints.maxWidth - 2 * horizontalPadding,
                            ),
                            availableHeight: constraints.maxHeight,
                            compactHeight: compactHeight,
                          ),
                          SizedBox(height: compactHeight ? 14 : 20),
                          Text(
                            title,
                            style: Theme.of(context).textTheme.headlineMedium
                                ?.copyWith(
                                  color: context.tibaneColors.text,
                                  fontSize: compactHeight ? 29 : 32,
                                  height: 1.1,
                                  letterSpacing: 0,
                                  fontWeight: FontWeight.w800,
                                ),
                          ),
                          SizedBox(height: compactHeight ? 12 : 16),
                          for (var i = 0; i < paragraphs.length; i++) ...[
                            if (i > 0) const SizedBox(height: 10),
                            Text(
                              paragraphs[i],
                              style: TextStyle(
                                color: context.tibaneColors.textMuted,
                                fontSize: compactHeight ? 15.75 : 17.1,
                                height: 1.45,
                                letterSpacing: 0,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  SizedBox(height: compactHeight ? 14 : 18),
                  if (acknowledgement case final text?) ...[
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: constraints.maxHeight * 0.45,
                      ),
                      child: SingleChildScrollView(
                        primary: false,
                        child: Text(
                          text,
                          style: TextStyle(
                            color: context.tibaneColors.text,
                            fontSize: compactHeight ? 15 : 17.1,
                            fontWeight: FontWeight.w700,
                            height: 1.35,
                          ),
                        ),
                      ),
                    ),
                    SizedBox(height: compactHeight ? 12 : 16),
                  ],
                  GradientButton(
                    label: primaryLabel,
                    expanded: true,
                    onPressed: onPrimary,
                  ),
                  if (secondaryLabel case final label?) ...[
                    const SizedBox(height: 8),
                    TextButton(
                      onPressed: onSecondary,
                      style: filledSecondary
                          ? TextButton.styleFrom(
                              backgroundColor: context.tibaneColors.surface,
                              minimumSize: const Size.fromHeight(48),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
                            )
                          : null,
                      child: Text(
                        label,
                        style: TextStyle(
                          color: context.tibaneColors.textMuted,
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 0,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _BackupIllustrationSlot extends StatelessWidget {
  const _BackupIllustrationSlot({
    required this.maxWidth,
    required this.availableHeight,
    required this.compactHeight,
  });

  final double maxWidth;
  final double availableHeight;
  final bool compactHeight;

  @override
  Widget build(BuildContext context) {
    final maxImageWidth = compactHeight ? 270.0 : 310.0;
    final imageWidth = maxWidth.clamp(0.0, maxImageWidth).toDouble();
    final naturalHeight = imageWidth / _backupIllustrationAspectRatio;
    final maxImageHeight = availableHeight * 0.25;
    final imageHeight = math.min(naturalHeight, maxImageHeight);

    return Center(
      child: SizedBox(
        width: imageWidth,
        height: imageHeight,
        child: Image.asset(_backupIllustrationAsset, fit: BoxFit.contain),
      ),
    );
  }
}
