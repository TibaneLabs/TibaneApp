import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:libwallet/libwallet.dart';
import 'package:provider/provider.dart';
import 'package:tibaneapp/l10n/gen/app_localizations.dart';
import 'package:tibaneapp/screens/wallet/widgets/sign_sheet.dart';
import 'package:tibaneapp/screens/wallet/inapp_unlock_screen.dart';
import 'package:tibaneapp/services/wallet/libwallet_backend.dart';
import 'package:tibaneapp/services/wallet_service.dart';
import 'package:tibaneapp/theme/tibane_theme.dart';
import 'package:tibaneapp/widgets/gradient_button.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tibaneapp/services/wallet/normal_wallet_biometrics.dart';

import 'helpers/normal_biometrics_fixtures.dart';

Wallet _wallet({
  String protocol = 'mnemonic',
  int threshold = 0,
  List<String> types = const ['Password'],
}) => Wallet(
  id: 'selected-fixture-wallet',
  name: 'Fixture',
  curve: 'ed25519',
  protocol: protocol,
  threshold: threshold,
  gen: 0,
  pubkey: 'public-fixture',
  chaincode: '',
  created: DateTime.utc(2026),
  modified: DateTime.utc(2026),
  keys: [
    for (final (index, type) in types.indexed)
      WalletKey(
        id: 'selected-$type-$index',
        wallet: 'selected-fixture-wallet',
        type: type,
        key: 'public-fixture',
        gen: 0,
      ),
  ],
);

class _Harness {
  List<SigningKey>? result;
  bool completed = false;
  int deviceReads = 0;
}

class _RecoveryBackend extends LibwalletBackend {
  String? recoveredWallet;

  @override
  String get walletId => 'selected-fixture-wallet';

  @override
  Future<bool> walletCanSignWithoutDeviceShare(String id) async {
    recoveredWallet = id;
    return false;
  }
}

class _RecoveryService extends WalletService {
  _RecoveryService(this.backend);
  final _RecoveryBackend backend;

  @override
  LibwalletBackend get libwallet => backend;
}

Future<(_Harness, AppLocalizations)> _open(
  WidgetTester tester, {
  String language = 'en',
  Size size = const Size(393, 852),
  double scale = 1,
  double keyboard = 0,
  Wallet? wallet,
  bool transactionReviewed = false,
  bool confirmationStyle = false,
  Future<String?> Function()? deviceRead,
  NormalWalletBiometrics? normalBiometrics,
  WalletService? service,
}) async {
  tester.view.physicalSize = size * 2;
  tester.view.devicePixelRatio = 2;
  tester.view.viewInsets = FakeViewPadding(bottom: keyboard * 2);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetViewInsets);
  final harness = _Harness();
  await tester.pumpWidget(
    MaterialApp(
      theme: TibaneTheme.darkTheme,
      locale: Locale(language),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(scale)),
        child: service == null
            ? child!
            : ChangeNotifierProvider<WalletService>.value(
                value: service,
                child: child!,
              ),
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              harness.result = await showSignSheet(
                context,
                wallet: wallet ?? _wallet(),
                readStoreKey: (_, _) async {
                  harness.deviceReads++;
                  return deviceRead == null
                      ? 'fixture-device-key'
                      : await deviceRead();
                },
                title: 'Fixture operation',
                actionLabel: 'Confirm fixture',
                transactionReviewed: transactionReviewed,
                confirmationStyle: confirmationStyle,
                normalBiometrics: normalBiometrics,
              );
              harness.completed = true;
            },
            child: const Text('Open authorization'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open authorization'));
  await tester.pumpAndSettle();
  return (
    harness,
    AppLocalizations.of(tester.element(find.byType(Scaffold).first)),
  );
}

Future<void> _enterAndConfirm(WidgetTester tester, String value) async {
  final input = find.byKey(const Key('wallet-password-input'));
  await tester.ensureVisible(input);
  await tester.enterText(input, value);
  await tester.pumpAndSettle();
  final ok = find.byKey(const Key('wallet-password-ok'));
  await tester.ensureVisible(ok);
  await tester.tap(ok);
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets(
    'claim confirmation uses one password prompt with Cancel and Confirm',
    (tester) async {
      final (harness, l10n) = await _open(tester, confirmationStyle: true);
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text('Fixture operation'), findsOneWidget);
      expect(find.text(l10n.actionConfirm), findsOneWidget);
      await tester.tap(find.text(l10n.actionCancel));
      await tester.pumpAndSettle();
      expect(harness.completed, isTrue);
      expect(harness.result, isNull);
    },
  );

  testWidgets(
    'seed signing uses biometric credential without a password or MPC modal',
    (tester) async {
      final wallet = _wallet();
      final vault = FakeNormalBiometricVault();
      final auth = NormalWalletBiometrics(vault: vault);
      await auth.enable({
        wallet: 'verified-fixture-password',
      }, normalBiometricPrompt);
      final (harness, _) = await _open(
        tester,
        wallet: wallet,
        normalBiometrics: auth,
      );
      expect(harness.completed, isTrue);
      expect(harness.result!.single.type, 'Password');
      expect(harness.result!.single.key, 'verified-fixture-password');
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(BottomSheet), findsNothing);
      expect(vault.reads, 2);
    },
  );

  testWidgets('cancelled seed biometrics allows explicit password fallback', (
    tester,
  ) async {
    final wallet = _wallet();
    final vault = FakeNormalBiometricVault();
    final auth = NormalWalletBiometrics(vault: vault);
    await auth.enable({wallet: 'fixture'}, normalBiometricPrompt);
    vault.cancelRead = true;
    final (harness, _) = await _open(
      tester,
      wallet: wallet,
      normalBiometrics: auth,
    );
    expect(harness.completed, isFalse);
    expect(find.byKey(const Key('wallet-password-input')), findsOneWidget);
    await _enterAndConfirm(tester, 'manual-fixture-password');
    expect(harness.result!.single.key, 'manual-fixture-password');
    expect(await auth.isEnabled(wallet), isTrue);
  });

  testWidgets(
    'cancelled private-key biometrics never reads the no-auth fallback',
    (tester) async {
      final wallet = _wallet(protocol: 'frost', types: ['StoreKey']);
      final vault = FakeNormalBiometricVault();
      final auth = NormalWalletBiometrics(vault: vault);
      await auth.enable({wallet: 'fixture'}, normalBiometricPrompt);
      vault.cancelRead = true;
      final (harness, _) = await _open(
        tester,
        wallet: wallet,
        normalBiometrics: auth,
        transactionReviewed: true,
      );
      expect(harness.completed, isTrue);
      expect(harness.result, isNull);
      expect(harness.deviceReads, 0);
      expect(find.byType(BottomSheet), findsNothing);
    },
  );

  testWidgets(
    'unavailable biometric secret falls back to password for restored seed wallet',
    (tester) async {
      final wallet = _wallet();
      final vault = FakeNormalBiometricVault();
      final auth = NormalWalletBiometrics(vault: vault);
      await auth.enable({wallet: 'fixture'}, normalBiometricPrompt);
      vault.values.clear();
      final (harness, _) = await _open(
        tester,
        wallet: wallet,
        normalBiometrics: auth,
      );
      expect(harness.completed, isFalse);
      await tester.tap(find.byKey(const Key('wallet-password-cancel')));
      await tester.pumpAndSettle();
      expect(harness.completed, isTrue);
      expect(harness.result, isNull);
    },
  );

  testWidgets(
    'reviewed private-key import reads the device key without a share modal',
    (tester) async {
      final (harness, _) = await _open(
        tester,
        wallet: _wallet(protocol: 'frost', types: ['StoreKey']),
        transactionReviewed: true,
      );
      expect(harness.completed, isTrue);
      expect(harness.deviceReads, 1);
      expect(harness.result!.single.id, 'selected-StoreKey-0');
      expect(harness.result!.single.key, 'fixture-device-key');
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
    },
  );

  testWidgets(
    'private-key import without a prior review keeps explicit authorization',
    (tester) async {
      final (harness, _) = await _open(
        tester,
        wallet: _wallet(protocol: 'frost', types: ['StoreKey']),
      );
      expect(harness.completed, isFalse);
      expect(harness.deviceReads, 0);
      expect(find.byType(BottomSheet), findsOneWidget);
    },
  );

  testWidgets('MPC keeps its share sheet even after review', (tester) async {
    final vault = FakeNormalBiometricVault();
    final (harness, _) = await _open(
      tester,
      normalBiometrics: NormalWalletBiometrics(vault: vault),
      wallet: _wallet(
        protocol: 'frost',
        threshold: 1,
        types: ['StoreKey', 'Password', 'RemoteKey'],
      ),
      transactionReviewed: true,
    );
    expect(harness.completed, isFalse);
    expect(harness.deviceReads, 0);
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(vault.reads, 0);
  });

  for (final throwsError in [false, true]) {
    testWidgets(
      'unavailable device key never authorizes a reviewed import (throws: $throwsError)',
      (tester) async {
        final (harness, _) = await _open(
          tester,
          wallet: _wallet(protocol: 'frost', types: ['StoreKey']),
          transactionReviewed: true,
          deviceRead: () async {
            if (throwsError) throw StateError('fixture read failed');
            return null;
          },
        );
        expect(harness.completed, isTrue);
        expect(harness.result, isNull);
        expect(harness.deviceReads, 1);
        expect(find.byType(BottomSheet), findsNothing);
        await tester.pump(const Duration(seconds: 4));
        await tester.pumpAndSettle();
      },
    );
  }
  for (final language in ['en', 'pt', 'fr', 'ja']) {
    for (final size in [const Size(320, 568), const Size(393, 852)]) {
      for (final scale in [1.0, 1.5]) {
        testWidgets(
          'seed opens only the password dialog without a logo: $language $size scale $scale',
          (tester) async {
            final (harness, l10n) = await _open(
              tester,
              language: language,
              size: size,
              scale: scale,
            );
            expect(find.byType(AlertDialog), findsOneWidget);
            expect(find.byType(BottomSheet), findsNothing);
            expect(find.byType(ListTile), findsNothing);
            expect(find.byType(GradientButton), findsNothing);
            expect(find.text('Fixture operation'), findsNothing);
            expect(find.byType(Image), findsNothing);
            final titleFinder = find.byKey(const Key('wallet-password-title'));
            final title = tester.widget<Text>(titleFinder);
            expect(title.data, l10n.signSheetPasswordTitle);
            expect(title.textAlign, TextAlign.center);
            final theme = Theme.of(tester.element(titleFinder));
            final base =
                theme.dialogTheme.titleTextStyle ??
                theme.textTheme.headlineSmall!;
            expect(
              title.style!.fontSize,
              closeTo((base.fontSize ?? 24) * 1.15, 0.001),
            );
            expect(title.style!.fontWeight, FontWeight.w500);
            expect(title.style!.fontVariations, isNull);
            expect(
              title.style!.fontFamily,
              GoogleFonts.dmSans(fontWeight: FontWeight.w500).fontFamily,
            );
            expect(
              title.style!.fontFamily,
              isNot(GoogleFonts.dmSans(fontWeight: FontWeight.w400).fontFamily),
            );
            final input = tester.widget<TextField>(
              find.byKey(const Key('wallet-password-input')),
            );
            expect(input.obscureText, isTrue);
            expect(input.autocorrect, isFalse);
            expect(input.enableSuggestions, isFalse);
            expect(input.enableIMEPersonalizedLearning, isFalse);
            expect(input.decoration!.labelText, isNull);
            expect(input.decoration!.hintText, isNull);
            final cancel = tester.widget<TextButton>(
              find.byKey(const Key('wallet-password-cancel')),
            );
            expect(
              cancel.style!.side?.resolve({}) ?? BorderSide.none,
              BorderSide.none,
            );
            expect(
              cancel.style!.foregroundColor!.resolve({}),
              TibaneColors.orange,
            );
            final ok = tester.widget<FilledButton>(
              find.byKey(const Key('wallet-password-ok')),
            );
            expect(ok.style!.backgroundColor!.resolve({}), TibaneColors.orange);
            expect(ok.onPressed, isNull);
            if (size.width == 393) {
              expect(
                tester.getSize(find.byType(AlertDialog)).width,
                greaterThan(320),
              );
            }
            expect(harness.completed, isFalse);
            await _enterAndConfirm(tester, '  fixture password  ');
            expect(harness.completed, isTrue);
            expect(harness.result, hasLength(1));
            expect(harness.result!.single.id, 'selected-Password-0');
            expect(harness.result!.single.key, '  fixture password  ');
            expect(harness.result!.single.type, 'Password');
            expect(harness.deviceReads, 0);
            expect(find.byType(AlertDialog), findsNothing);
            expect(find.byType(BottomSheet), findsNothing);
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  }

  for (final size in [const Size(320, 568), const Size(393, 852)]) {
    testWidgets(
      'password field and buttons remain usable above the keyboard: $size',
      (tester) async {
        final (harness, _) = await _open(
          tester,
          size: size,
          keyboard: 250,
          scale: 1.5,
        );
        await _enterAndConfirm(tester, 'fixture-password');
        expect(harness.completed, isTrue);
        expect(harness.result, hasLength(1));
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('cancel does not authorize and reopening starts empty', (
    tester,
  ) async {
    final (harness, _) = await _open(tester);
    await tester.enterText(
      find.byKey(const Key('wallet-password-input')),
      'fixture-password',
    );
    await tester.tap(find.byKey(const Key('wallet-password-cancel')));
    await tester.pumpAndSettle();
    expect(harness.completed, isTrue);
    expect(harness.result, isNull);
    await tester.tap(find.text('Open authorization'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('wallet-password-input')))
          .controller!
          .text,
      isEmpty,
    );
  });

  testWidgets('empty keyboard submission cannot authorize', (tester) async {
    final (harness, _) = await _open(tester);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(harness.completed, isFalse);
    await tester.enterText(
      find.byKey(const Key('wallet-password-input')),
      'fixture-password',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(harness.result!.single.key, 'fixture-password');
  });

  testWidgets(
    'leaving the foreground clears the field and cancels authorization',
    (tester) async {
      final (harness, _) = await _open(tester);
      final controller = tester
          .widget<TextField>(find.byKey(const Key('wallet-password-input')))
          .controller!;
      await tester.enterText(
        find.byKey(const Key('wallet-password-input')),
        'fixture-password',
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      expect(controller.text, isEmpty);
      await tester.pumpAndSettle();
      expect(harness.completed, isTrue);
      expect(harness.result, isNull);
      expect(find.text('Open authorization'), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    },
  );

  testWidgets(
    'MPC keeps its share sheet and uses the same styled password dialog',
    (tester) async {
      final (harness, _) = await _open(
        tester,
        wallet: _wallet(
          protocol: 'frost',
          threshold: 1,
          types: ['Password', 'StoreKey', 'RemoteKey'],
        ),
      );
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.byType(ListTile), findsNWidgets(2));
      await tester.tap(
        find.byKey(const ValueKey('sign-share-selected-Password-0')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsNothing);
      await _enterAndConfirm(tester, 'fixture-password');
      expect(harness.completed, isFalse);
      expect(
        tester.widget<GradientButton>(find.byType(GradientButton)).onPressed,
        isNull,
      );
      await tester.tap(
        find.byKey(const ValueKey('sign-share-selected-StoreKey-1')),
      );
      await tester.pumpAndSettle();
      expect(harness.deviceReads, 1);
      await tester.tap(find.text('Confirm fixture'));
      await tester.pumpAndSettle();
      expect(harness.result!.map((key) => key.type), ['Password', 'StoreKey']);
    },
  );

  testWidgets('two password MPC shares are not mistaken for an ordinary seed', (
    tester,
  ) async {
    final (harness, _) = await _open(
      tester,
      wallet: _wallet(
        protocol: 'dkls23',
        threshold: 1,
        types: ['Password', 'Password', 'RemoteKey'],
      ),
    );
    expect(find.byType(BottomSheet), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('sign-share-selected-Password-0')),
    );
    await tester.pumpAndSettle();
    await _enterAndConfirm(tester, 'fixture-password');
    await tester.tap(
      find.byKey(const ValueKey('sign-share-selected-Password-1')),
    );
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    await tester.tap(find.text('Confirm fixture'));
    await tester.pumpAndSettle();
    expect(harness.result, hasLength(2));
    expect(harness.result!.map((key) => key.id).toSet(), {
      'selected-Password-0',
      'selected-Password-1',
    });
  });

  for (final language in ['en', 'pt', 'fr', 'ja']) {
    for (final size in [const Size(320, 568), const Size(414, 896)]) {
      testWidgets('friendly MPC authorization fits $language at $size', (
        tester,
      ) async {
        final (harness, l10n) = await _open(
          tester,
          language: language,
          size: size,
          scale: 1.3,
          wallet: _wallet(
            protocol: 'frost',
            threshold: 1,
            types: ['StoreKey', 'RemoteKey', 'Password'],
          ),
        );
        final rows = tester
            .widgetList<ListTile>(find.byType(ListTile))
            .toList();
        expect(rows.map((row) => row.key), [
          const ValueKey('sign-share-selected-StoreKey-0'),
          const ValueKey('sign-share-selected-Password-2'),
        ]);
        expect(rows.first.onTap, isNotNull);
        expect(rows[1].onTap, isNotNull);
        expect(find.text(l10n.signSheetRecoveryTitle), findsNothing);
        expect(find.text(l10n.signSheetKeyRemote), findsNothing);
        expect(find.text(l10n.signSheetDeviceTitle), findsOneWidget);
        expect(find.text(l10n.signSheetKeyDevice), findsOneWidget);
        expect(find.text('StoreKey'), findsNothing);
        expect(find.text('RemoteKey'), findsNothing);
        expect(find.byIcon(Icons.lock), findsNothing);
        expect(find.byIcon(Icons.lock_open), findsNothing);
        expect(find.byIcon(Icons.lock_outline), findsNothing);
        expect(find.byIcon(Icons.radio_button_unchecked), findsNWidgets(2));
        expect(find.byIcon(Icons.check_circle), findsNothing);
        await tester.ensureVisible(find.text('Confirm fixture'));
        expect(find.text('Confirm fixture').hitTestable(), findsOneWidget);
        expect(
          tester.widget<GradientButton>(find.byType(GradientButton)).onPressed,
          isNull,
        );
        expect(harness.deviceReads, 0);
        expect(harness.completed, isFalse);
        expect(tester.takeException(), isNull);
        await tester.ensureVisible(find.text(l10n.actionCancel));
        await tester.tap(find.text(l10n.actionCancel));
        await tester.pumpAndSettle();
        expect(harness.completed, isTrue);
        expect(harness.result, isNull);
      });
    }
  }

  testWidgets('MPC checkboxes require device and password without recovery', (
    tester,
  ) async {
    final (harness, l10n) = await _open(
      tester,
      wallet: _wallet(
        protocol: 'frost',
        threshold: 1,
        types: ['StoreKey', 'RemoteKey', 'Password'],
      ),
    );
    expect(find.text(l10n.signSheetKeysUnlocked('0', '2')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('sign-share-selected-RemoteKey-1')),
      findsNothing,
    );
    expect(find.byIcon(Icons.radio_button_unchecked), findsNWidgets(2));
    expect(harness.deviceReads, 0);
    expect(find.byType(AlertDialog), findsNothing);
    await tester.tap(
      find.byKey(const ValueKey('sign-share-selected-StoreKey-0')),
    );
    await tester.pumpAndSettle();
    expect(harness.deviceReads, 1);
    expect(find.byIcon(Icons.check_circle), findsOneWidget);
    expect(find.byIcon(Icons.radio_button_unchecked), findsOneWidget);
    expect(
      tester.widget<Icon>(find.byIcon(Icons.check_circle)).color,
      TibaneColors.orange,
    );
    expect(find.text(l10n.signSheetKeysUnlocked('1', '2')), findsOneWidget);
    expect(
      tester.widget<GradientButton>(find.byType(GradientButton)).onPressed,
      isNull,
    );
    await tester.tap(
      find.byKey(const ValueKey('sign-share-selected-Password-2')),
    );
    await tester.pumpAndSettle();
    await _enterAndConfirm(tester, 'fixture-password');
    expect(find.byIcon(Icons.check_circle), findsNWidgets(2));
    expect(find.byIcon(Icons.radio_button_unchecked), findsNothing);
    expect(find.text(l10n.signSheetKeysUnlocked('2', '2')), findsOneWidget);
    await tester.tap(find.text('Confirm fixture'));
    await tester.pumpAndSettle();
    expect(harness.result!.map((key) => key.id), [
      'selected-StoreKey-0',
      'selected-Password-2',
    ]);
  });

  for (final language in ['en', 'pt', 'fr', 'ja']) {
    testWidgets('missing device key links to its recovery in $language', (
      tester,
    ) async {
      final backend = _RecoveryBackend();
      final service = _RecoveryService(backend);
      addTearDown(service.dispose);
      addTearDown(backend.dispose);
      final (harness, l10n) = await _open(
        tester,
        language: language,
        wallet: _wallet(
          protocol: 'frost',
          threshold: 1,
          types: ['StoreKey', 'RemoteKey', 'Password'],
        ),
        deviceRead: () async => null,
        service: service,
      );
      final recover = find.byKey(const Key('sign-recover-device'));
      expect(recover, findsNothing);
      await tester.tap(
        find.byKey(const ValueKey('sign-share-selected-StoreKey-0')),
      );
      await tester.pumpAndSettle();
      expect(find.text(l10n.signSheetDeviceKeyError), findsOneWidget);
      expect(recover, findsOneWidget);
      await tester.ensureVisible(recover);
      await tester.tap(recover);
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      for (var step = 0; step < 2; step++) {
        await tester.tap(find.byKey(const Key('mpc-key-operation-next')));
        await tester.pumpAndSettle();
      }
      expect(find.text(l10n.mpcActivationBackupWarningTitle), findsOneWidget);
      expect(find.byType(InAppUnlockScreen), findsNothing);
      expect(backend.recoveredWallet, isNull);
      await tester.ensureVisible(find.text(l10n.mpcBackupUnderstand));
      await tester.tap(find.text(l10n.mpcBackupUnderstand));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<InAppUnlockScreen>(find.byType(InAppUnlockScreen))
            .walletId,
        'selected-fixture-wallet',
      );
      expect(backend.recoveredWallet, 'selected-fixture-wallet');
      expect(
        tester
            .widget<InAppUnlockScreen>(find.byType(InAppUnlockScreen))
            .startActivation,
        isTrue,
      );
      expect(find.text(l10n.inappUnlockSetupTitle), findsOneWidget);
      expect(harness.result, isNull);
      Navigator.of(tester.element(find.byType(InAppUnlockScreen))).pop();
      await tester.pumpAndSettle();
      expect(harness.completed, isTrue);
      expect(harness.result, isNull);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('cancelling the device-error warning never starts recovery', (
    tester,
  ) async {
    final backend = _RecoveryBackend();
    final service = _RecoveryService(backend);
    addTearDown(service.dispose);
    addTearDown(backend.dispose);
    final (harness, l10n) = await _open(
      tester,
      wallet: _wallet(
        protocol: 'frost',
        threshold: 1,
        types: ['StoreKey', 'RemoteKey', 'Password'],
      ),
      deviceRead: () async => null,
      service: service,
    );
    await tester.tap(
      find.byKey(const ValueKey('sign-share-selected-StoreKey-0')),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('sign-recover-device')));
    await tester.tap(find.byKey(const Key('sign-recover-device')));
    await tester.pumpAndSettle();
    for (var step = 0; step < 2; step++) {
      await tester.tap(find.byKey(const Key('mpc-key-operation-next')));
      await tester.pumpAndSettle();
    }
    expect(find.text(l10n.mpcActivationBackupWarningTitle), findsOneWidget);
    await tester.ensureVisible(find.text(l10n.actionCancel));
    await tester.tap(find.text(l10n.actionCancel));
    await tester.pumpAndSettle();
    expect(backend.recoveredWallet, isNull);
    expect(find.byType(InAppUnlockScreen), findsNothing);
    expect(harness.completed, isTrue);
    expect(harness.result, isNull);
  });
}
