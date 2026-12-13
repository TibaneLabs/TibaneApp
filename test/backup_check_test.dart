import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:libwallet/libwallet.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tibaneapp/l10n/l10n.dart';
import 'package:tibaneapp/screens/wallet/backup_check_screen.dart';
import 'package:tibaneapp/services/wallet/auto_backup_store.dart';
import 'package:tibaneapp/services/wallet/backup_bundle.dart';
import 'package:tibaneapp/services/wallet/backup_check.dart';
import 'package:tibaneapp/services/wallet/libwallet_backend.dart';
import 'package:tibaneapp/services/wallet/wallet_export_format.dart';
import 'package:tibaneapp/services/wallet/wallet_group_store.dart';
import 'package:tibaneapp/services/wallet_service.dart';
import 'package:tibaneapp/theme/tibane_theme.dart';

import 'helpers/normal_biometrics_fixtures.dart';

Wallet _mpc(String id) => normalBiometricWallet(
  id: id,
  protocol: 'frost',
  threshold: 1,
  types: ['Password', 'RemoteKey', 'StoreKey'],
);

WalletBackupEntry _file(String id) =>
    WalletBackupEntry(filename: '$id.dat', data: 'sealed-$id');

AutoBackupEntry _copy(String id, String body) => AutoBackupEntry(
  id: id,
  name: 'Wallet',
  updated: DateTime.utc(2026, 10),
  bundle: body,
);

class _Client implements LibwalletClient, WalletApi {
  _Client(this.values);
  final List<Wallet> values;
  final reads = <String>[];
  bool sharedFile = false;

  @override
  WalletApi get wallets => this;
  @override
  Future<List<Wallet>> list() async => values;
  @override
  Future<List<WalletBackupEntry>> backup(String walletId) async {
    reads.add(walletId);
    return [_file(walletId), if (sharedFile) _file('shared')];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Backend extends LibwalletBackend {
  _Backend(this.fixture) : super(client: fixture);
  final _Client fixture;
  String selected = 'a';
  List<AutoBackupEntry> copies = [];
  @override
  String get walletId => selected;
  @override
  Future<List<AutoBackupEntry>> listAutoBackups() async => copies;
}

class _Service extends ChangeNotifier implements WalletService {
  _Service(List<Wallet> wallets) : libwallet = _Backend(_Client(wallets));
  @override
  final _Backend libwallet;
  @override
  WalletKind kind = WalletKind.inapp;
  @override
  bool get isConnected => true;
  @override
  String get walletName => 'Fixture wallet';

  void select(String wallet) {
    libwallet.selected = wallet;
    notifyListeners();
  }

  @override
  void dispose() {
    libwallet.dispose();
    super.dispose();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('checks exactly the active group including its manifest', () async {
    final service = _Service([_mpc('a'), _mpc('b'), _mpc('other')]);
    addTearDown(service.dispose);
    await WalletGroupStore.associate(['a', 'b']);
    service.select('b');
    final backend = service.libwallet;
    final manifest = {
      'filename': walletGroupManifest,
      'data': jsonEncode({'b': 'a', 'a': 'a'}),
    };
    backend.copies = [
      _copy('other', 'unrelated'),
      _copy('a', jsonEncode([_file('b'), _file('a'), manifest])),
    ];
    final check = await checkWalletBackup(service);
    expect(check.kind, BackupCheckKind.matches);
    expect(check.hasRemote, isTrue);
    expect(check.updated, backend.copies.last.updated);
    expect(backend.fixture.reads, ['a', 'b']);

    backend.fixture.sharedFile = true;
    backend.copies = [
      _copy(
        'a',
        jsonEncode([_file('a'), _file('b'), _file('shared'), manifest]),
      ),
    ];
    expect((await checkWalletBackup(service)).kind, BackupCheckKind.matches);
    backend.fixture.sharedFile = false;

    for (final files in [
      [_file('a'), manifest],
      [_file('a'), _file('b')],
      [_file('a'), _file('b'), _file('other'), manifest],
      [
        _file('a'),
        {'filename': 'b.dat', 'data': 'older'},
        manifest,
      ],
    ]) {
      backend.copies = [_copy('a', jsonEncode(files))];
      expect((await checkWalletBackup(service)).kind, BackupCheckKind.differs);
    }
  });

  test(
    'distinguishes missing and unreadable copies without another wallet fallback',
    () async {
      final service = _Service([_mpc('a'), _mpc('b')]);
      addTearDown(service.dispose);
      service.libwallet.copies = [
        _copy('b', jsonEncode([_file('b')])),
      ];
      expect((await checkWalletBackup(service)).kind, BackupCheckKind.missing);
      service.libwallet.copies = [_copy('a', 'incomplete')];
      expect(
        (await checkWalletBackup(service)).kind,
        BackupCheckKind.unreadable,
      );
      expect(service.libwallet.fixture.reads, isEmpty);
    },
  );

  test(
    'honors wallet type, backup import provenance and wallet switches',
    () async {
      final service = _Service([
        normalBiometricWallet(id: 'a'),
        normalBiometricWallet(id: 'b', protocol: 'import', types: ['StoreKey']),
      ]);
      addTearDown(service.dispose);
      expect((await checkWalletBackup(service)).kind, BackupCheckKind.phrase);
      await WalletExportPolicy.recordBackupImports(['a']);
      expect((await checkWalletBackup(service)).kind, BackupCheckKind.missing);
      final pending = checkWalletBackup(service);
      service.select('b');
      expect((await pending).kind, BackupCheckKind.unavailable);
      expect(
        (await checkWalletBackup(service)).kind,
        BackupCheckKind.importedKey,
      );
      service.kind = WalletKind.mwa;
      expect((await checkWalletBackup(service)).kind, BackupCheckKind.external);
      expect(service.libwallet.fixture.reads, isEmpty);
    },
  );

  for (final locale in AppLocalizations.supportedLocales) {
    testWidgets('checklist stays private and scoped to the wallet in $locale', (
      tester,
    ) async {
      final service = _Service([_mpc('a'), normalBiometricWallet(id: 'b')]);
      addTearDown(service.dispose);
      service.libwallet.copies = [
        _copy('a', jsonEncode([_file('a')])),
      ];
      tester.view.physicalSize = const Size(640, 1136);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ChangeNotifierProvider<WalletService>.value(
          value: service,
          child: MaterialApp(
            locale: locale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: TibaneTheme.darkTheme,
            home: const BackupCheckScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final l10n = tester.element(find.byType(Scaffold)).l10n;
      expect(find.text(l10n.backupCheckMatches), findsOneWidget);
      expect(find.text(l10n.backupCheckMatchInfo), findsOneWidget);
      expect(find.byType(EditableText), findsNothing);
      expect(find.textContaining('sealed-a'), findsNothing);
      for (final item in [
        l10n.backupCheckCurrentFile,
        l10n.backupCheckOffDevice,
        l10n.backupCheckPassword,
        l10n.backupCheckContact,
      ]) {
        await tester.scrollUntilVisible(find.text(item), 120);
        await tester.pumpAndSettle();
        await tester.tap(find.text(item));
        await tester.pumpAndSettle();
      }
      await tester.scrollUntilVisible(find.text(l10n.backupCheckDone), 120);
      expect(find.text(l10n.backupCheckDone), findsOneWidget);
      service.select('b');
      await tester.pumpAndSettle();
      expect(find.text(l10n.backupCheckPhrase), findsOneWidget);
      expect(find.text(l10n.backupCheckDone), findsNothing);
      expect(find.text(l10n.backupCheckContact), findsNothing);
      expect(
        tester
            .widgetList<Checkbox>(find.byType(Checkbox))
            .every((check) => check.value == false),
        isTrue,
      );
    });
  }
}
