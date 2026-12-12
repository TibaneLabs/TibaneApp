import 'dart:io';
import '../../services/wallet/auto_backup_store.dart';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../l10n/l10n.dart';
import '../../services/wallet_service.dart';
import '../../theme/tibane_theme.dart';
import '../../widgets/tibane_card.dart';
import '../../utils/log.dart';
import '../../utils/wallet_error.dart';
import '../../utils/context_extensions.dart';

/// Cloud-backup hub. Writes an encrypted copy of the wallet to the app's
/// documents directory; the device-level "iCloud Backup" (iOS) or "Auto
/// Backup" (Android) feature uploads that file to the user's cloud as part
/// of the normal device backup. No extra entitlements or OAuth required.
class CloudBackupScreen extends StatefulWidget {
  const CloudBackupScreen({super.key});

  @override
  State<CloudBackupScreen> createState() => _CloudBackupScreenState();
}

class _CloudBackupScreenState extends State<CloudBackupScreen> {
  DateTime? _lastBackup;
  int? _backupBytes;
  bool _loading = true;
  bool _busy = false;
  String? _error;
  List<AutoBackupEntry> _backups = [];
  String? _selectedBackupId;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    if (mounted) setState(() => _loading = true);
    try {
      final wallet = context.read<WalletService>();
      final backups = await wallet.libwallet.listAutoBackups();
      final active =
          wallet.accountsService.walletGroups[wallet.libwallet.walletId] ??
          wallet.libwallet.walletId;
      final selected =
          backups
              .where((e) => e.id == (_selectedBackupId ?? active))
              .firstOrNull ??
          backups.firstOrNull;
      final last = selected?.updated;
      final body = selected?.bundle;
      if (!mounted) return;
      setState(() {
        _lastBackup = last;
        _backups = backups;
        _selectedBackupId = selected?.id;
        _backupBytes = body?.length;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = walletErrorMessageForContext(context, error);
      });
    }
  }

  Future<void> _backupNow() async {
    final l10n = context.l10n;
    final wallet = context.read<WalletService>();
    final pw = await _promptPassword(
      title: l10n.cloudBackupNowButton,
      message: l10n.cloudBackupNowMessage,
    );
    if (pw == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final ts = await wallet.libwallet.writeAutoBackup(pw);
    if (!mounted) return;
    if (ts == null) {
      logError(
        '[CloudBackup._backupNow] backup failed: ${wallet.libwallet.error}',
      );
    }
    setState(() {
      _busy = false;
      if (ts == null) {
        _error = walletErrorMessageForContext(
          context,
          wallet.libwallet.error ?? 'Backup failed',
        );
      }
    });
    await _refresh();
    if (!mounted) return;
    if (ts != null) {
      context.showSnackBar(
        SnackBar(content: Text(context.l10n.localBackupSaved)),
      );
    }
  }

  Future<void> _restore() async {
    final l10n = context.l10n;
    final wallet = context.read<WalletService>();
    final json = await wallet.libwallet.readAutoBackup(
      backupId: _selectedBackupId,
    );
    if (json == null) {
      if (!mounted) return;
      context.showSnackBar(
        SnackBar(content: Text(context.l10n.cloudBackupNoBackup)),
      );
      return;
    }
    if (!mounted) return;
    final pw = await _promptPassword(
      title: l10n.cloudBackupRestoreButton,
      message: l10n.cloudBackupRestoreMessage,
    );
    if (pw == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final ok = await wallet.libwallet.importFromBackup(
      backupJson: json,
      password: pw,
    );
    if (!mounted) return;
    if (!ok) {
      logError(
        '[CloudBackup._restore] restore failed: ${wallet.libwallet.error}',
      );
    }
    setState(() {
      _busy = false;
      if (!ok) {
        _error = walletErrorMessageForContext(
          context,
          wallet.libwallet.error ?? 'Restore failed',
        );
      }
    });
    if (ok) {
      await wallet.useLibwallet();
      if (!mounted) return;
      context.showSnackBar(
        SnackBar(content: Text(context.l10n.cloudBackupRestored)),
      );
    }
  }

  Future<void> _delete() async {
    final l10n = context.l10n;
    final wallet = context.read<WalletService>();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: context.tibaneColors.card,
        title: Text(l10n.cloudBackupDeleteTitle),
        content: Text(
          l10n.cloudBackupDeleteBody,
          style: TextStyle(color: context.tibaneColors.textMuted),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(l10n.actionCancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(
              l10n.actionDelete,
              style: TextStyle(color: context.tibaneColors.error),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await wallet.libwallet.clearAutoBackup(backupId: _selectedBackupId);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = walletErrorMessageForContext(context, error));
      return;
    }
    if (!mounted) return;
    await _refresh();
  }

  Future<String?> _promptPassword({
    required String title,
    required String message,
  }) {
    final ctrl = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) {
        final l10n = ctx.l10n;
        return AlertDialog(
          backgroundColor: context.tibaneColors.card,
          title: Text(title),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                message,
                style: TextStyle(color: context.tibaneColors.textMuted),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: ctrl,
                obscureText: true,
                autofocus: true,
                decoration: InputDecoration(labelText: l10n.labelPassword),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(l10n.actionCancel),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, ctrl.text),
              child: Text(
                l10n.actionOk,
                style: TextStyle(color: context.tibaneColors.orange),
              ),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final wallet = context.watch<WalletService>();
    final hasWallet = wallet.libwallet.hasWallet;
    final hasBackup = _lastBackup != null;
    // Platform labels are proper nouns — not translated.
    final platformLabel = Platform.isIOS
        ? 'iCloud Backup'
        : 'Google Auto Backup';

    return Scaffold(
      backgroundColor: context.tibaneColors.background,
      appBar: AppBar(title: Text(l10n.cloudBackupTitle)),
      body: SafeArea(
        child: _loading
            ? Center(
                child: CircularProgressIndicator(
                  color: context.tibaneColors.orange,
                ),
              )
            : ListView(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 96),
                children: [
                  TibaneCard(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              Icons.cloud_outlined,
                              color: context.tibaneColors.orange,
                              size: 22,
                            ),
                            const SizedBox(width: 10),
                            Text(
                              platformLabel,
                              style: TextStyle(
                                color: context.tibaneColors.text,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          Platform.isIOS
                              ? l10n.cloudBackupHintIos
                              : l10n.cloudBackupHintAndroid,
                          style: context.tibaneMono(
                            fontSize: 11,
                            color: context.tibaneColors.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  TibaneCard(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          l10n.cloudBackupStatusLabel,
                          style: context.tibaneMono(
                            fontSize: 10,
                            color: context.tibaneColors.textDim,
                          ),
                        ),
                        const SizedBox(height: 6),
                        if (_backups.isNotEmpty)
                          DropdownButtonFormField<String>(
                            key: ValueKey(_selectedBackupId),
                            initialValue: _selectedBackupId,
                            isExpanded: true,
                            items: [
                              for (final backup in _backups)
                                DropdownMenuItem(
                                  value: backup.id,
                                  child: Text(
                                    backup.name,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                            ],
                            onChanged: _busy
                                ? null
                                : (id) {
                                    setState(() => _selectedBackupId = id);
                                    _refresh();
                                  },
                          ),
                        Text(
                          hasBackup
                              ? l10n.cloudBackupLastBackup(
                                  _formatTime(_lastBackup!),
                                )
                              : l10n.cloudBackupNone,
                          style: TextStyle(color: context.tibaneColors.text),
                        ),
                        if (_backupBytes != null) ...[
                          const SizedBox(height: 2),
                          Text(
                            l10n.cloudBackupSize(_formatBytes(_backupBytes!)),
                            style: context.tibaneMono(
                              fontSize: 11,
                              color: context.tibaneColors.textMuted,
                            ),
                          ),
                        ],
                        if (_error != null) ...[
                          const SizedBox(height: 8),
                          Text(
                            _error!,
                            style: TextStyle(color: context.tibaneColors.error),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    onPressed: !hasWallet || _busy ? null : _backupNow,
                    icon: const Icon(Icons.cloud_upload_outlined),
                    label: Text(
                      _busy ? l10n.commonWorking : l10n.cloudBackupNowButton,
                    ),
                    style: FilledButton.styleFrom(
                      backgroundColor: context.tibaneColors.orange,
                      foregroundColor: TibaneColors.black,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                  ),
                  if (!hasWallet)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        l10n.cloudBackupUnlockFirst,
                        style: TextStyle(color: context.tibaneColors.textMuted),
                      ),
                    ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: !hasBackup || _busy ? null : _restore,
                    icon: const Icon(Icons.cloud_download_outlined),
                    label: Text(l10n.cloudBackupRestoreButton),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextButton.icon(
                    onPressed: !hasBackup || _busy ? null : _delete,
                    icon: Icon(
                      Icons.delete_outline,
                      color: context.tibaneColors.error,
                    ),
                    label: Text(
                      l10n.cloudBackupDeleteButton,
                      style: TextStyle(color: context.tibaneColors.error),
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  String _formatTime(DateTime t) {
    final l10n = context.l10n;
    final now = DateTime.now();
    final diff = now.difference(t);
    if (diff.inMinutes < 1) return l10n.cloudBackupTimeJustNow;
    if (diff.inMinutes < 60) return l10n.cloudBackupTimeMinutes(diff.inMinutes);
    if (diff.inHours < 24) return l10n.cloudBackupTimeHours(diff.inHours);
    if (diff.inDays < 7) return l10n.cloudBackupTimeDays(diff.inDays);
    return '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';
  }

  static String _formatBytes(int n) {
    if (n < 1024) return '$n B';
    if (n < 1024 * 1024) return '${(n / 1024).toStringAsFixed(1)} KB';
    return '${(n / 1024 / 1024).toStringAsFixed(1)} MB';
  }
}
