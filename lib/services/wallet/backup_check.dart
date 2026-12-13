import 'package:flutter/foundation.dart' show mapEquals;
import 'package:libwallet/libwallet.dart' show WalletApi;

import '../../l10n/l10n.dart';
import '../wallet_service.dart';
import 'backup_bundle.dart';
import 'signing.dart';
import 'wallet_export_format.dart';
import 'wallet_group_store.dart';

enum BackupCheckKind {
  matches,
  differs,
  missing,
  unreadable,
  phrase,
  importedKey,
  external,
  unavailable,
}

/// No account addresses, encrypted entries or recovery material reach the UI.
class BackupCheck {
  const BackupCheck(this.kind, {this.updated, this.hasRemote = false});

  final BackupCheckKind kind;
  final DateTime? updated;
  final bool hasRemote;

  String label(AppLocalizations l10n) => switch (kind) {
    BackupCheckKind.matches => l10n.backupCheckMatches,
    BackupCheckKind.differs => l10n.backupCheckDiffers,
    BackupCheckKind.missing => l10n.backupCheckMissing,
    BackupCheckKind.unreadable => l10n.backupCheckUnreadable,
    BackupCheckKind.phrase => l10n.backupCheckPhrase,
    BackupCheckKind.importedKey => l10n.backupCheckImportedKey,
    BackupCheckKind.external => l10n.backupCheckExternal,
    BackupCheckKind.unavailable => l10n.backupCheckUnavailable,
  };
}

/// Compares the local copy of this wallet group with libwallet's current
/// sealed files. No decryption, restore, network request or state change.
/// Even a match says nothing about a password, recovery contact or cloud sync.
Future<BackupCheck> checkWalletBackup(WalletService wallet) async {
  const unavailable = BackupCheck(BackupCheckKind.unavailable);
  if (wallet.kind != WalletKind.inapp) {
    return wallet.isConnected
        ? const BackupCheck(BackupCheckKind.external)
        : unavailable;
  }
  final backend = wallet.libwallet;
  final id = backend.walletId;
  if (id == null) return unavailable;
  bool current() => wallet.kind == WalletKind.inapp && backend.walletId == id;
  try {
    final client = await backend.ensureClient();
    final wallets = await client.wallets.list();
    final active = wallets.where((w) => w.id == id).firstOrNull;
    if (!current() || active == null) return unavailable;
    if (isSingleDeviceKeyWallet(active)) {
      return const BackupCheck(BackupCheckKind.importedKey);
    }
    if (!active.keys.any((key) => key.isPassword)) return unavailable;
    final groups = await WalletGroupStore.read();
    final group = groups[id] ?? id;
    final targets = wallets
        .where(
          (w) =>
              (w.id == id || groups[w.id] == group) &&
              w.keys.any((key) => key.isPassword),
        )
        .toList();
    final imports = await WalletExportPolicy.backupImports();
    if (!current()) return unavailable;
    if (targets.every(
      (w) =>
          WalletExportPolicy.formatFor(w, backupImports: imports) ==
          WalletExportFormat.recoveryPhrase,
    )) {
      return const BackupCheck(BackupCheckKind.phrase);
    }
    final remote = targets.any((w) => w.keys.any((key) => key.isRemoteKey));
    try {
      final entries = await backend.listAutoBackups();
      if (!current()) return unavailable;
      final copy = entries.where((e) => e.id == group).firstOrNull;
      if (copy == null) {
        return BackupCheck(BackupCheckKind.missing, hasRemote: remote);
      }
      final same = await _matches(
        client.wallets,
        BackupBundle.decode(copy.bundle),
        targets.map((w) => w.id).toSet(),
        groups,
      );
      if (!current()) return unavailable;
      return BackupCheck(
        same ? BackupCheckKind.matches : BackupCheckKind.differs,
        updated: copy.updated,
        hasRemote: remote,
      );
    } on FormatException {
      if (current()) {
        return BackupCheck(BackupCheckKind.unreadable, hasRemote: remote);
      }
    }
  } catch (_) {
    // Native and file errors can include backup content. Keep errors private.
  }
  return unavailable;
}

Future<bool> _matches(
  WalletApi api,
  BackupBundle stored,
  Set<String> ids,
  Map<String, String> groups,
) async {
  // Match the export manifest exactly, independently of JSON ordering.
  final expected = {
    for (final id in ids)
      if (ids.contains(groups[id])) id: groups[id]!,
  };
  if (!mapEquals(stored.groups, expected)) return false;
  final files = {
    for (final file in stored.files) file['filename']!: file['data']!,
  };
  final seen = <String>{};
  for (final id in ids) {
    final current = await api.backup(id);
    if (current.isEmpty) return false;
    for (final entry in current) {
      if (entry.data.isEmpty || files[entry.filename] != entry.data) {
        return false;
      }
      // exportBackupJson stores identical files shared by group members once.
      seen.add(entry.filename);
    }
  }
  return files.length == seen.length;
}
