import 'package:shared_preferences/shared_preferences.dart';

/// Remembers that a freshly created MPC wallet still owes its required first
/// backup, so quitting or killing the app on the backup screen doesn't skip
/// it: the app shows the backup screen again at the next start until the
/// backup is saved.
class InitialBackupPending {
  InitialBackupPending._();

  static const _key = 'mpc_initial_backup_pending_v1';

  /// The wallet whose first backup is still owed, if any.
  static Future<String?> walletId() async =>
      (await SharedPreferences.getInstance()).getString(_key);

  static Future<void> set(String walletId) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setString(_key, walletId)) {
      throw StateError('initial_backup_pending_not_saved');
    }
  }

  /// Clear the flag, only if it still names [walletId] (null: any wallet).
  static Future<void> clear([String? walletId]) async {
    final prefs = await SharedPreferences.getInstance();
    if (walletId == null || prefs.getString(_key) == walletId) {
      await prefs.remove(_key);
    }
  }
}
