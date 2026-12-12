@TestOn('mac-os')
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:libwallet/libwallet.dart';
import 'package:tibaneapp/services/solana_common.dart';
import 'package:tibaneapp/services/wallet/backup_bundle.dart';

const _password = 'interop-fixture-password';

Future<String> _browser(
  String root,
  String operation, [
  Map<String, dynamic>? input,
]) async {
  final node = await Process.start('node', [
    'test/helpers/mpc_backup_interop.mjs',
    root,
    operation,
  ]);
  final output = node.stdout.transform(utf8.decoder).join();
  final errors = node.stderr.transform(utf8.decoder).join();
  if (input != null) node.stdin.write(jsonEncode(input));
  await node.stdin.close();
  final status = await node.exitCode;
  final stdout = await output;
  final stderr = await errors;
  if (status != 0) fail('WASM fixture $operation failed: $stderr');
  return stdout;
}

void main() {
  final extensionRoot = Platform.environment['TIBANE_EXTENSION_ROOT'];

  test(
    'native and WASM restore the same MPC account and verify local signatures',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'backup-interop-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final binary = Directory('.dart_tool/hooks_runner/shared/libwallet/build')
          .listSync()
          .whereType<File>()
          .singleWhere((file) => file.path.endsWith('.dylib'));
      final native = LibwalletClient.initialize(
        directory.path,
        library: DynamicLibrary.open(binary.absolute.path),
      );
      addTearDown(native.dispose);
      await native.ready;

      final fixture =
          jsonDecode(await _browser(extensionRoot!, 'export'))
              as Map<String, dynamic>;
      final files = BackupBundle.decode(jsonEncode(fixture['files'])).files;
      await native.wallets.restore(files);
      final wallet = await native.wallets.get(fixture['walletId'] as String);
      final account = await native.accounts.get(fixture['accountId'] as String);
      expect(account.wallet, wallet.id);
      expect(account.address, fixture['address']);
      final keys = (fixture['keys'] as List).cast<Map<String, dynamic>>();
      final message = Uint8List.fromList(
        utf8.encode('Offline interop fixture'),
      );
      final result = await native.accounts.signMessage(
        account.id,
        mode: 'solana',
        message: message,
        keys: keys,
      );
      expect(
        await Ed25519().verify(
          message,
          signature: Signature(
            base58Decode(result.signature),
            publicKey: SimplePublicKey(
              base58Decode(account.address),
              type: KeyPairType.ed25519,
            ),
          ),
        ),
        isTrue,
      );

      final pair = await native.storeKeys.create();
      Wallet? created;
      await for (final event in native.wallets.create(
        name: 'Synthetic native MPC',
        curve: 'ed25519',
        keys: [
          KeyDescription.storeKey(pair.publicKey),
          KeyDescription.password(_password),
          KeyDescription.password('independent fixture password'),
        ],
      )) {
        if (event is Complete<Wallet>) created = event.value;
      }
      final source = created!;
      final sourceAccount = await native.accounts.create(
        wallet: source.id,
        type: 'solana',
        index: 0,
        name: 'Interop',
      );
      final nativeFiles = await native.wallets.backup(source.id);
      await _browser(extensionRoot, 'restore', {
        'files': nativeFiles.map((file) => file.toJson()).toList(),
        'walletId': source.id,
        'accountId': sourceAccount.id,
        'address': sourceAccount.address,
        'keys': [
          {
            'Id': source.keys.firstWhere((key) => key.isStoreKey).id,
            'Type': 'StoreKey',
            'Key': pair.privateKey,
          },
          {
            'Id': source.keys.firstWhere((key) => key.isPassword).id,
            'Type': 'Password',
            'Key': _password,
          },
        ],
      });
    },
    skip: extensionRoot == null ? 'Set TIBANE_EXTENSION_ROOT' : false,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
