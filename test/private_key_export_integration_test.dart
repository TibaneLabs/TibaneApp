@TestOn('mac-os')
library;

import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:libwallet/libwallet.dart';
import 'package:tibaneapp/services/wallet/solana_private_key.dart';
import 'package:tibaneapp/services/wallet/libwallet_backend.dart';
import 'package:tibaneapp/services/wallet/unified_account.dart';

class _Backend extends LibwalletBackend {
  _Backend(this.client);
  final LibwalletClient client;
  @override
  Future<LibwalletClient> ensureClient() async => client;
}

const _seed =
    '9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60';
const _phrase =
    'abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about';
const _password = 'public-fixture-password';

DynamicLibrary _nativeLibrary() {
  final build = Directory(
    '${Directory.current.path}/.dart_tool/hooks_runner/shared/libwallet/build',
  );
  final native = build.listSync().whereType<File>().singleWhere(
    (file) => file.path.endsWith('-v$libwalletPackageVersion.dylib'),
  );
  return DynamicLibrary.open(native.path);
}

void main() {
  for (final (chain, curve, format) in [
    ('solana', 'ed25519', 'keypair'),
    ('ethereum', 'secp256k1', 'hex'),
  ]) {
    test(
      'official $chain seed export round-trips default and derived accounts',
      () async {
        final dir = await Directory.systemTemp.createTemp(
          'tibane-seed-export-',
        );
        final library = _nativeLibrary();
        final source = LibwalletClient.initialize(
          '${dir.path}/source',
          library: library,
        );
        final destination = LibwalletClient.initialize(
          '${dir.path}/destination',
          library: library,
        );
        final backend = _Backend(source);
        addTearDown(() async {
          backend.dispose();
          source.dispose();
          destination.dispose();
          await dir.delete(recursive: true);
        });
        await source.ready;
        await destination.ready;
        expect(await source.info.version(), libwalletPackageVersion);
        final passwordKey = KeyDescription.password(_password);
        final wallet = await source.wallets.importMnemonic(
          mnemonic: _phrase,
          passphrase: 'public-export-passphrase',
          curve: curve,
          name: 'Public seed',
          keys: [passwordKey],
        );
        Future<Account> derive(int index) => source.accounts.create(
          wallet: wallet.id,
          type: chain,
          name: 'Account $index',
          index: index,
          keys: [passwordKey.toJson()],
        );
        final primary = await derive(0);
        final derived = await derive(2);
        await source.accounts.setCurrent(primary.id);
        for (final account in [primary, derived]) {
          final selected = UnifiedAccount(
            backend: AccountBackend.inapp,
            chain: chain,
            address: account.address,
            label: account.name,
            walletId: wallet.id,
            accountId: account.id,
            isMainWalletContext: account.index == 0,
          );
          final exported = await backend.exportSeedAccountPrivateKey(
            selected: selected,
            password: _password,
          );
          expect(exported.format, format);
          expect(exported.path, account.path);
          final solana = chain == 'solana'
              ? await normalizeSolanaPrivateKey(exported.privateKey)
              : null;
          final imported = await destination.wallets.importPrivateKey(
            privateKey:
                solana?.seedHex ??
                normalizeEthereumPrivateKey(exported.privateKey).privateKeyHex,
            format: solana == null ? null : 'seed',
            curve: curve,
            name: 'Reimport',
            keys: [passwordKey],
          );
          final restored = await destination.accounts.create(
            wallet: imported.id,
            type: chain,
            name: 'Reimport',
            index: 0,
          );
          expect(restored.address, account.address);
          expect((await source.accounts.getCurrent()).id, primary.id);
        }
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );
  }

  test(
    'official export and mixed-key promotion preserve imported Solana identity',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'tibane-public-export-',
      );
      final client = LibwalletClient.initialize(
        directory.path,
        library: _nativeLibrary(),
      );
      addTearDown(() async {
        client.dispose();
        await directory.delete(recursive: true);
      });
      await client.ready;
      final store = await client.storeKeys.create();
      final wallet = await client.wallets.importPrivateKey(
        privateKey: _seed,
        curve: 'ed25519',
        format: 'seed',
        name: 'Public RFC8032 fixture',
        keys: [KeyDescription.storeKey(store.publicKey)],
      );
      final account = await client.accounts.create(
        wallet: wallet.id,
        type: 'solana',
        index: 0,
        name: 'Public fixture',
      );
      final old = KeyDescription(
        type: 'StoreKey',
        key: store.privateKey,
        id: wallet.keys.single.id,
      );
      final other = await client.accounts.createView(
        type: 'solana',
        name: 'Other public address',
        address: 'HSYatVptUXtn4f5JeDBzRhceG5LoMnsL4CizfFjxS83y',
      );
      await client.accounts.setCurrent(other.id);
      final backend = _Backend(client);
      addTearDown(backend.dispose);
      final exported = await backend.exportImportedPrivateKey(
        accountId: account.id,
        keys: [old],
      );
      expect((await client.accounts.getCurrent()).id, other.id);
      expect(exported.format, 'keypair');
      expect(
        (await normalizeSolanaPrivateKey(exported.privateKey!)).address,
        account.address,
      );
      final stores = [
        await client.storeKeys.create(),
        await client.storeKeys.create(),
      ];
      await client.wallets.promote(
        wallet.id,
        oldKeys: [old],
        newKeys: [
          for (final s in stores) KeyDescription.storeKey(s.publicKey),
          KeyDescription.password(_password),
        ],
        threshold: 1,
      );
      final promoted = await client.wallets.get(wallet.id);
      expect(promoted.pubkey, wallet.pubkey);
      expect((await client.accounts.get(account.id)).address, account.address);
      await expectLater(
        client.wallets.exportSecret(wallet.id, keys: [old]),
        throwsA(isA<LibwalletException>()),
      );
      await expectLater(
        backend.exportImportedPrivateKey(accountId: account.id, keys: [old]),
        throwsStateError,
      );
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
