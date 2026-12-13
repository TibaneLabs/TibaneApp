import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Where the device share's password-protected fallback copy lives.
///
/// The device share is this phone's key: it must never leave the device, so
/// its fallback copy must not ride along in iCloud / Google backups (a phone
/// backup plus the wallet password would otherwise sign without 2FA; see
/// libwallet docs/key-handling.md). On Android and iOS the copy is a file in
/// a directory both platforms leave out of backups. Elsewhere (tests,
/// desktop builds) it stays in SharedPreferences.
abstract class DeviceShareBlobStore {
  /// Whether the copy stays out of the platform's backups.
  bool get deviceOnly;

  Future<String?> read(String walletId);
  Future<void> write(String walletId, String blob);
  Future<void> delete(String walletId);

  static DeviceShareBlobStore platformDefault() =>
      Platform.isAndroid || Platform.isIOS
      ? DeviceOnlyFileBlobStore(_noBackupDir)
      : PrefsDeviceShareBlobStore();

  static const _channel = MethodChannel('net.tibane.tibaneapp/device_storage');

  static Future<Directory> _noBackupDir() async {
    final path = await _channel.invokeMethod<String>('noBackupDir');
    if (path == null || path.isEmpty) {
      throw StateError('Device-only storage is unavailable');
    }
    return Directory(path);
  }
}

/// SharedPreferences, which phone backups include. Tests and desktop only,
/// and the source the mobile store migrates from.
class PrefsDeviceShareBlobStore implements DeviceShareBlobStore {
  static String key(String walletId) => 'libw_device_share_blob_v1_$walletId';

  @override
  bool get deviceOnly => false;

  @override
  Future<String?> read(String walletId) async =>
      (await SharedPreferences.getInstance()).getString(key(walletId));

  @override
  Future<void> write(String walletId, String blob) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setString(key(walletId), blob)) {
      throw StateError('Could not save the device share');
    }
  }

  @override
  Future<void> delete(String walletId) async =>
      (await SharedPreferences.getInstance()).remove(key(walletId));
}

/// One file per wallet in a directory excluded from backups (Android
/// `noBackupFilesDir`; iOS Application Support/DeviceOnly, flagged
/// isExcludedFromBackup).
class DeviceOnlyFileBlobStore implements DeviceShareBlobStore {
  DeviceOnlyFileBlobStore(this._directory);

  final Future<Directory> Function() _directory;

  @override
  bool get deviceOnly => true;

  Future<File> _file(String walletId) async {
    final dir = await _directory();
    final name = base64Url.encode(utf8.encode(walletId)).replaceAll('=', '');
    return File('${dir.path}/device_share_$name.blob');
  }

  @override
  Future<String?> read(String walletId) async {
    final file = await _file(walletId);
    if (!await file.exists()) return null;
    return file.readAsString();
  }

  @override
  Future<void> write(String walletId, String blob) async {
    final file = await _file(walletId);
    await file.parent.create(recursive: true);
    // Write then rename, so a crash never leaves a truncated copy.
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(blob, flush: true);
    await temp.rename(file.path);
  }

  @override
  Future<void> delete(String walletId) async {
    final file = await _file(walletId);
    if (await file.exists()) await file.delete();
  }
}
