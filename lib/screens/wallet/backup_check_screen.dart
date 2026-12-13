import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../l10n/l10n.dart';
import '../../services/wallet/backup_check.dart';
import '../../services/wallet_service.dart';
import '../../theme/tibane_theme.dart';
import '../../widgets/tibane_card.dart';
import 'cloud_backup_screen.dart';

class BackupCheckScreen extends StatelessWidget {
  const BackupCheckScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final selection = context.select(
      (WalletService wallet) => (
        wallet.kind,
        wallet.kind == WalletKind.inapp ? wallet.libwallet.walletId : null,
        wallet.isConnected,
      ),
    );
    return _RecoveryCheck(key: ValueKey(selection));
  }
}

class _RecoveryCheck extends StatefulWidget {
  const _RecoveryCheck({super.key});

  @override
  State<_RecoveryCheck> createState() => _RecoveryCheckState();
}

class _RecoveryCheckState extends State<_RecoveryCheck> {
  late Future<BackupCheck> _result = checkWalletBackup(
    context.read<WalletService>(),
  );
  // Deliberately local. A checklist is never persisted as proof of recovery.
  final _checked = <int>{};

  void _refresh() {
    setState(() {
      _checked.clear();
      _result = checkWalletBackup(context.read<WalletService>());
    });
  }

  Future<void> _manage() async {
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const CloudBackupScreen()));
    if (mounted) _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      backgroundColor: context.tibaneColors.background,
      appBar: AppBar(
        title: Text(l10n.backupCheckTitle),
        actions: [
          IconButton(
            tooltip: l10n.actionRefresh,
            icon: const Icon(Icons.refresh),
            onPressed: _refresh,
          ),
        ],
      ),
      body: SafeArea(
        child: FutureBuilder<BackupCheck>(
          future: _result,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            return _body(
              context,
              snapshot.data ?? const BackupCheck(BackupCheckKind.unavailable),
            );
          },
        ),
      ),
    );
  }

  Widget _body(BuildContext context, BackupCheck check) {
    final l10n = context.l10n;
    final updated = check.updated?.toLocal();
    final name = context.read<WalletService>().walletName;
    final detail = switch (check.kind) {
      BackupCheckKind.matches => l10n.backupCheckMatchInfo,
      BackupCheckKind.differs ||
      BackupCheckKind.unreadable => l10n.backupCheckUpdate,
      BackupCheckKind.missing => l10n.backupCheckMissingInfo,
      BackupCheckKind.phrase => l10n.backupCheckPhraseInfo,
      BackupCheckKind.importedKey => l10n.backupCheckKeyInfo,
      BackupCheckKind.external => l10n.securityExternalWalletNotice,
      BackupCheckKind.unavailable => null,
    };
    final items = switch (check.kind) {
      BackupCheckKind.phrase => [
        l10n.backupCheckWords,
        l10n.backupCheckPassphrase,
        l10n.backupCheckOffDevice,
      ],
      BackupCheckKind.importedKey => [
        l10n.backupCheckKey,
        l10n.backupCheckOffDevice,
      ],
      BackupCheckKind.external ||
      BackupCheckKind.unavailable => const <String>[],
      _ => [
        l10n.backupCheckCurrentFile,
        l10n.backupCheckOffDevice,
        l10n.backupCheckPassword,
        if (check.hasRemote) l10n.backupCheckContact,
      ],
    };
    final theme = Theme.of(context).textTheme;
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        TibaneCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (name != null && name.isNotEmpty) ...[
                Text(name, style: theme.bodySmall),
                const SizedBox(height: 6),
              ],
              Text(check.label(l10n), style: theme.titleMedium),
              if (updated != null) ...[
                const SizedBox(height: 8),
                Text(
                  l10n.cloudBackupLastBackup(
                    MaterialLocalizations.of(context).formatMediumDate(updated),
                  ),
                ),
              ],
              if (detail != null) ...[
                const SizedBox(height: 8),
                Text(
                  detail,
                  style: TextStyle(color: context.tibaneColors.textMuted),
                ),
              ],
            ],
          ),
        ),
        if (items.isNotEmpty) ...[
          const SizedBox(height: 20),
          Text(l10n.backupCheckChecklist, style: theme.titleMedium),
          const SizedBox(height: 8),
          for (final (index, item) in items.indexed)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: _checked.contains(index),
              title: Text(item),
              onChanged: (value) => setState(() {
                if (value == true) {
                  _checked.add(index);
                } else {
                  _checked.remove(index);
                }
              }),
            ),
          if (_checked.length == items.length)
            Text(l10n.backupCheckDone, style: theme.bodyMedium),
        ],
        if (const {
          BackupCheckKind.matches,
          BackupCheckKind.differs,
          BackupCheckKind.missing,
          BackupCheckKind.unreadable,
        }.contains(check.kind)) ...[
          const SizedBox(height: 16),
          OutlinedButton(
            onPressed: _manage,
            child: Text(l10n.backupCheckManage),
          ),
        ],
      ],
    );
  }
}
