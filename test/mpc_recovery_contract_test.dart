import 'package:flutter_test/flutter_test.dart';
import 'package:libwallet/libwallet.dart';
import 'package:libwallet/src/client/response.dart' show LibwalletResponse;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tibaneapp/services/wallet/libwallet_backend.dart';
import 'package:tibaneapp/services/wallet/wallet_group_store.dart';

const _password = 'synthetic-recovery-password';
const _timeout = 'reshare TSS rounds timed out after 120s';

class _Transport implements Transport {
  _Transport(this.curve);
  final String curve;
  String remote = 'crws-fixture:crwsv-original';
  bool contactChange = false;
  bool rejectCode = false;
  _Transport? linkedWallet;
  bool sharedDeviceKey = false;
  int generation = 0;
  int sessions = 0;
  final calls = <({String path, Map<String, dynamic>? params})>[];
  Map<String, dynamic>? ceremony;

  Wallet get wallet => Wallet(
    id: 'fixture-wallet',
    name: 'Synthetic recovery contract',
    curve: curve,
    protocol: curve == 'ed25519' ? 'frost' : 'dkls23',
    threshold: 1,
    gen: 0,
    pubkey: 'fixture-public',
    chaincode: '',
    created: DateTime.utc(2026),
    modified: DateTime.utc(2026),
    keys: [
      for (final type in ['StoreKey', 'RemoteKey', 'Password'])
        WalletKey(
          id: generation == 0 ? 'fixture-$type' : 'fixture-$type-$generation',
          wallet: 'fixture-wallet',
          type: type,
          key: type == 'RemoteKey' ? remote : 'fixture-$type-public',
          gen: 0,
        ),
    ],
  );

  @override
  Future<dynamic> request(
    String path,
    String verb, [
    Map<String, dynamic>? params,
  ]) async {
    calls.add((path: path, params: params));
    if (path == 'Wallet' && linkedWallet != null) {
      final linked = linkedWallet!.wallet.toJson();
      linked['Id'] = 'fixture-linked';
      linked['Keys'] = linkedWallet!.wallet.keys
          .map(
            (key) => {
              ...key.toJson(),
              'Id': 'linked-${key.type}',
              'Wallet': 'fixture-linked',
              if (key.isStoreKey && !sharedDeviceKey)
                'Key': 'linked-device-public',
            },
          )
          .toList();
      return [wallet.toJson(), linked];
    }
    if (path == 'Wallet/fixture-wallet') return wallet.toJson();
    if (path == 'Account') {
      return [
        {
          'Id': 'fixture-account',
          'Wallet': wallet.id,
          'Type': curve == 'ed25519' ? 'solana' : 'ethereum',
          'Address': curve == 'ed25519'
              ? '11111111111111111111111111111111'
              : '0x0000000000000000000000000000000000000001',
          'Created': DateTime.utc(2026).toIso8601String(),
          'Updated': DateTime.utc(2026).toIso8601String(),
        },
      ];
    }
    if (path.startsWith('Wallet/Key/fixture-StoreKey') && contactChange) {
      return {'Valid': params!['Key']['Key'] == 'synthetic-private'};
    }
    if (path == 'Wallet/Key/linked-StoreKey:verify' && sharedDeviceKey) {
      return {'Valid': params!['Key']['Key'] == 'synthetic-private'};
    }
    if (path == 'Wallet/Key/linked-Password:verify' && sharedDeviceKey) {
      return {'Valid': params!['Key']['Key'] == _password};
    }
    if (path.startsWith('Wallet/Key/fixture-Password') &&
        path.endsWith(':verify')) {
      return {
        'Id': 'fixture-Password',
        'Valid': params!['Key']['Key'] == _password,
        'Checked': 'unsealed',
        'Kdf': 'argon2id',
        'KdfUpgrade': false,
      };
    }
    if (path == 'RemoteKey:reshare') {
      expect(params, {'key': remote});
      sessions++;
      return {'session': 'fixture-session-$sessions', 'length': 6};
    }
    if (path == 'RemoteKey:new' && contactChange) {
      expect(params, {'number': 'test@example.test'});
      sessions++;
      return {'session': 'fixture-session-$sessions', 'length': 6};
    }
    if (path == 'RemoteKey:validate') {
      expect(params, {
        'session': 'fixture-session-$sessions',
        'code': '000000',
      });
      if (rejectCode) {
        throw const LibwalletException(code: '502', message: 'Invalid code');
      }
      return {'RemoteKey': 'crws-fixture:crwsv-validated-$sessions'};
    }
    if (path == 'Wallet/fixture-wallet:repairRemoteKey') {
      expect(params, {'Key': 'crws-fixture:crwsv-validated-$sessions'});
      remote = params!['Key'] as String;
      return wallet.toJson();
    }
    if (path == 'StoreKey:create') {
      return {'private': 'synthetic-private', 'public': 'synthetic-public'};
    }
    throw StateError('Unexpected fixture request: $path');
  }

  @override
  Stream<LibwalletResponse> send(
    String path,
    String verb, [
    Map<String, dynamic>? params,
  ]) async* {
    expect(path, 'Wallet/fixture-wallet:reshare');
    expect(verb, 'POST');
    ceremony = params;
    if (contactChange) {
      expect((params!['Old'] as List).map((key) => key['Type']), [
        'StoreKey',
        'Password',
      ]);
      remote =
          (params['New'] as List).singleWhere(
                (key) => key['Type'] == 'RemoteKey',
              )['Key']
              as String;
      generation++;
      yield LibwalletResponse(result: 'success', data: wallet.toJson());
      return;
    }
    // Stop at the native boundary: no real service, keys or ceremony run.
    throw const LibwalletException(code: '500', message: _timeout);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Client implements LibwalletClient {
  _Client(Transport transport)
    : wallets = WalletApi(transport),
      accounts = AccountApi(transport),
      walletKeys = WalletKeyApi(transport),
      remoteKeys = RemoteKeyApi(transport),
      storeKeys = StoreKeyApi(transport);
  @override
  final WalletApi wallets;
  @override
  final AccountApi accounts;
  @override
  final WalletKeyApi walletKeys;
  @override
  final RemoteKeyApi remoteKeys;
  @override
  final StoreKeyApi storeKeys;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _GroupedBackend extends LibwalletBackend {
  _GroupedBackend(Transport transport) : super(client: _Client(transport));
  final attemptedReads = <String>[];

  @override
  Future<String?> readStoreKeyPrivateForWallet(
    String walletId,
    WalletKey storeKey, {
    String? password,
  }) async {
    attemptedReads.add(walletId);
    return null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  for (final proceed in [false, true]) {
    test(
      'an unavailable linked wallet requires consent before any code (proceed: $proceed)',
      () async {
        final transport = _Transport('ed25519')
          ..contactChange = true
          ..linkedWallet = _Transport('secp256k1');
        final backend = _GroupedBackend(transport);
        addTearDown(backend.dispose);
        await WalletGroupStore.associate(['fixture-wallet', 'fixture-linked']);
        expect(await backend.loadWalletForRecovery('fixture-wallet'), isTrue);
        var prompted = false;
        final result = await backend.changeRecoveryContact(
          identifier: 'test@example.test',
          password: _password,
          devicePrivate: 'synthetic-private',
          expectedWalletId: 'fixture-wallet',
          confirmActiveOnly: () async {
            expect(transport.sessions, 0);
            prompted = true;
            return proceed;
          },
          requestCode: (_, step, steps) async {
            expect(prompted, isTrue);
            expect((step, steps), (1, 1));
            return '000000';
          },
        );
        expect(prompted, isTrue);
        expect(backend.attemptedReads, ['fixture-linked']);
        expect(transport.sessions, proceed ? 1 : 0);
        expect(result.changed, proceed ? {'fixture-wallet'} : isEmpty);
        expect(result.backupReady, proceed);
        if (proceed) {
          expect(result.backupIds, {'fixture-wallet', 'fixture-linked'});
        }
      },
    );
  }
  test(
    'matching device credential is verified separately for a linked wallet',
    () async {
      final transport = _Transport('ed25519')
        ..contactChange = true
        ..linkedWallet = _Transport('secp256k1')
        ..sharedDeviceKey = true;
      final backend = _GroupedBackend(transport);
      addTearDown(backend.dispose);
      await WalletGroupStore.associate(['fixture-wallet', 'fixture-linked']);
      expect(await backend.loadWalletForRecovery('fixture-wallet'), isTrue);
      await backend.changeRecoveryContact(
        identifier: 'test@example.test',
        password: _password,
        devicePrivate: 'synthetic-private',
        expectedWalletId: 'fixture-wallet',
        confirmActiveOnly: () async => throw StateError('Unexpected fallback'),
        requestCode: (_, step, steps) async {
          expect((step, steps), (1, 2));
          return null;
        },
      );
      expect(backend.attemptedReads, isEmpty);
      expect(transport.sessions, 1);
      expect(backend.error, isNull);
      expect(
        transport.calls.map((call) => call.path),
        contains('Wallet/Key/linked-StoreKey:verify'),
      );
    },
  );
  for (final reject in [false, true]) {
    test(
      'contact change uses the new destination; invalid code: $reject',
      () async {
        final transport = _Transport('ed25519')
          ..contactChange = true
          ..rejectCode = reject;
        final backend = LibwalletBackend(client: _Client(transport));
        addTearDown(backend.dispose);
        expect(await backend.loadWalletForRecovery('fixture-wallet'), isTrue);
        final result = await backend.changeRecoveryContact(
          identifier: 'test@example.test',
          password: _password,
          devicePrivate: 'synthetic-private',
          expectedWalletId: 'fixture-wallet',
          requestCode: (session, step, steps) async {
            expect((step, steps), (1, 1));
            return '000000';
          },
        );
        expect(
          transport.calls.any((call) => call.path == 'RemoteKey:reshare'),
          isFalse,
        );
        if (reject) {
          expect(result.changed, isEmpty);
          expect(result.backupReady, isFalse);
          expect(transport.ceremony, isNull);
          expect(backend.error, contains('Invalid code'));
        } else {
          expect(result.changed, {'fixture-wallet'});
          expect(result.backupReady, isTrue);
          expect(result.backupIds, {'fixture-wallet'});
          expect(backend.remoteKeyId, 'fixture-RemoteKey-1');
          expect(
            transport.calls.last.path,
            'Wallet/Key/fixture-Password-1:verify',
          );
        }
      },
    );
  }
  test('verifying the current contact does not change the committee', () async {
    final transport = _Transport('ed25519');
    final backend = LibwalletBackend(client: _Client(transport));
    addTearDown(backend.dispose);
    expect(await backend.loadWalletForRecovery('fixture-wallet'), isTrue);
    final session = await backend.startRemoteKeyReshare();
    final remoteBefore = backend.remoteKeyId;
    expect(
      await backend.completeRemoteKeyReshare(
        session: session!.session,
        code: '000000',
      ),
      isTrue,
    );
    expect(backend.remoteKeyId, remoteBefore);
    expect(transport.remote, 'crws-fixture:crwsv-original');
    expect(transport.ceremony, isNull);
    expect(transport.calls.last.path, 'RemoteKey:validate');
  });

  for (final curve in ['ed25519', 'secp256k1']) {
    for (final repair in [false, true]) {
      test(
        '$curve recovery follows official contract (repair: $repair)',
        () async {
          final transport = _Transport(curve);
          final backend = LibwalletBackend(client: _Client(transport));
          addTearDown(backend.dispose);
          expect(await backend.loadWalletForRecovery('fixture-wallet'), isTrue);
          if (repair) {
            final repairSession = await backend.startRemoteKeyReshare();
            expect(
              await backend.repairRemoteKeyVia2fa(
                sessionToken: repairSession!.session,
                code: '000000',
              ),
              isTrue,
            );
          }
          final session = await backend.startRemoteKeyReshare(
            password: _password,
          );
          expect(
            await backend.recoverDeviceShareVia2fa(
              sessionToken: session!.session,
              code: '000000',
              password: _password,
            ),
            isFalse,
          );
          expect(backend.error, contains(_timeout));
          expect(transport.sessions, repair ? 2 : 1);
          final freshRemote =
              'crws-fixture:crwsv-validated-${transport.sessions}';
          expect(transport.ceremony, {
            'Old': [
              {
                'Type': 'RemoteKey',
                'Key': freshRemote,
                'Id': 'fixture-RemoteKey',
              },
              {'Type': 'Password', 'Key': _password, 'Id': 'fixture-Password'},
            ],
            'New': [
              {'Type': 'StoreKey', 'Key': 'synthetic-public'},
              {'Type': 'RemoteKey', 'Key': freshRemote},
              {'Type': 'Password', 'Key': _password},
            ],
          });
          expect(
            transport.calls.where((call) => call.path == 'RemoteKey:validate'),
            hasLength(repair ? 2 : 1),
          );
        },
      );
    }
  }
}
