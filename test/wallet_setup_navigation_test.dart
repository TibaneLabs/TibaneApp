import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:libwallet/libwallet.dart';
import 'package:provider/provider.dart';
import 'package:tibaneapp/l10n/gen/app_localizations.dart';
import 'package:tibaneapp/screens/wallet/inapp_backup_restore_screen.dart';
import 'package:tibaneapp/screens/wallet/inapp_create_screen.dart';
import 'package:tibaneapp/screens/wallet/create_seed_wallet_screen.dart';
import 'package:tibaneapp/screens/wallet/inapp_import_mnemonic_screen.dart';
import 'package:tibaneapp/screens/wallet/inapp_import_private_key_screen.dart';
import 'package:tibaneapp/screens/wallet/inapp_import_screen.dart';
import 'package:tibaneapp/screens/wallet/mpc_wallet_intro_screen.dart';
import 'package:tibaneapp/screens/wallet/wallet_create_options_screen.dart';
import 'package:tibaneapp/screens/wallet/wallet_screen.dart';
import 'package:tibaneapp/screens/wallet/wallet_welcome_screen.dart';
import 'package:tibaneapp/screens/wallet/widgets/wallet_setup_method_card.dart';
import 'package:tibaneapp/services/wallet/libwallet_backend.dart';
import 'package:tibaneapp/services/wallet_service.dart';
import 'package:tibaneapp/theme/tibane_theme.dart';
import 'package:tibaneapp/widgets/cat_logo.dart';

class _Backend extends LibwalletBackend {
  int clientRequests = 0;
  @override
  bool get hasWallet => false;
  @override
  Future<LibwalletClient> ensureClient() async {
    clientRequests++;
    throw StateError('Navigation must not initialize a native wallet');
  }
}

class _Wallet extends WalletService {
  final backend = _Backend();
  @override
  LibwalletBackend get libwallet => backend;
  @override
  void dispose() {
    backend.dispose();
    super.dispose();
  }
}

class _Harness {
  final wallet = _Wallet();
  bool? result;
}

Future<_Harness> _pump(
  WidgetTester tester, {
  Locale locale = const Locale('en'),
  Size size = const Size(393, 852),
  double textScale = 1,
  bool walletTab = false,
  bool reduceMotion = false,
}) async {
  tester.view.physicalSize = size * 2;
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final harness = _Harness();
  addTearDown(harness.wallet.dispose);
  await tester.pumpWidget(
    ChangeNotifierProvider<WalletService>.value(
      value: harness.wallet,
      child: MaterialApp(
        locale: locale,
        theme: TibaneTheme.darkTheme,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
            disableAnimations: reduceMotion,
          ),
          child: child!,
        ),
        home: walletTab
            ? const WalletScreen()
            : Scaffold(
                body: Builder(
                  builder: (context) => TextButton(
                    onPressed: () async {
                      harness.result = await Navigator.of(context).push<bool>(
                        MaterialPageRoute(
                          builder: (_) => const WalletWelcomeScreen(),
                        ),
                      );
                    },
                    child: const Text('Open setup'),
                  ),
                ),
              ),
      ),
    ),
  );
  if (!walletTab) await tester.tap(find.text('Open setup'));
  await tester.pumpAndSettle();
  return harness;
}

Future<void> _tap(WidgetTester tester, String key) async {
  final target = find.byKey(Key(key));
  await _reveal(tester, target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _reveal(WidgetTester tester, Finder target) async {
  if (target.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      target,
      160,
      scrollable: find.byType(Scrollable).last,
    );
  } else {
    await tester.ensureVisible(target);
  }
  await tester.pumpAndSettle();
}

Future<void> _back(WidgetTester tester, Type screen, [bool? result]) async {
  Navigator.of(tester.element(find.byType(screen))).pop(result);
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/local_auth'),
          (call) async =>
              call.method == 'getAvailableBiometrics' ? <String>[] : false,
        );
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/local_auth'),
          null,
        );
  });

  for (final locale in AppLocalizations.supportedLocales) {
    for (final size in [const Size(320, 568), const Size(393, 852)]) {
      for (final scale in [1.0, 1.5]) {
        testWidgets('setup layout $locale $size scale $scale', (tester) async {
          final harness = await _pump(
            tester,
            locale: locale,
            size: size,
            textScale: scale,
          );
          final l10n = AppLocalizations.of(
            tester.element(find.byType(WalletWelcomeScreen)),
          );
          final greeting = find.byKey(const Key('wallet-welcome-greeting'));
          final text = find.text(l10n.walletSetupGreeting);
          expect(text, findsOneWidget);
          expect(tester.widget<Text>(text).style?.fontSize, 39.6);
          expect(find.text('Tibane'), findsNothing);
          expect(find.byType(Image), findsNothing);
          final logo = find.byKey(const Key('wallet-welcome-logo'));
          expect(
            find.descendant(of: logo, matching: find.byType(CatLogo)),
            findsOneWidget,
          );
          expect(
            tester.getTopLeft(greeting).dy - tester.getBottomLeft(logo).dy,
            closeTo(2.8, 0.001),
          );
          expect(
            tester
                    .getTopLeft(find.byKey(const Key('wallet-welcome-create')))
                    .dy -
                tester.getBottomLeft(greeting).dy,
            closeTo(20, 0.001),
          );
          for (final (key, label) in [
            ('wallet-welcome-create', l10n.actionCreate),
            ('wallet-welcome-import', l10n.actionImport),
          ]) {
            final target = find.byKey(Key(key));
            final button = tester.widget<FilledButton>(target);
            expect((button.child as Text).data, label);
            if (scale == 1) {
              expect(tester.getSize(target).height, 62);
            }
            expect(
              button.style!.textStyle!.resolve({})!.fontSize,
              closeTo(20.7 * 1.15, 0.001),
            );
          }
          if (size.height == 852 && scale == 1) {
            final content = tester.getRect(find.byType(SingleChildScrollView));
            final scaffold = tester.widget<Scaffold>(
              find.descendant(
                of: find.byType(WalletWelcomeScreen),
                matching: find.byType(Scaffold),
              ),
            );
            final body = tester.getRect(find.byWidget(scaffold.body!));
            expect(content.center.dy, lessThan(body.center.dy));
            expect(
              tester
                  .getBottomLeft(find.byKey(const Key('wallet-welcome-import')))
                  .dy,
              lessThanOrEqualTo(body.bottom),
            );
          }
          await _tap(tester, 'wallet-welcome-create');
          final seed = tester.widget<WalletSetupMethodCard>(
            find.byKey(const Key('wallet-create-seed-option')),
          );
          expect(seed.onTap, isNotNull);
          expect(seed.unavailableLabel, isNull);
          await _reveal(
            tester,
            find.byKey(const Key('wallet-create-mpc-option')),
          );
          expect(tester.takeException(), isNull);
          await _back(tester, WalletCreateOptionsScreen);
          await _tap(tester, 'wallet-welcome-import');
          for (final key in [
            'wallet-import-private-key-option',
            'wallet-import-backup-option',
            'wallet-import-seed-option',
          ]) {
            await _reveal(tester, find.byKey(Key(key)));
            expect(tester.takeException(), isNull);
          }
          expect(harness.wallet.backend.clientRequests, 0);
        });
      }
    }
  }

  testWidgets('the greeting rotates every second without moving the buttons', (
    tester,
  ) async {
    const startLocale = Locale('en');
    await _pump(
      tester,
      walletTab: true,
      locale: startLocale,
      size: const Size(320, 568),
      textScale: 1.5,
    );
    final greeting = find.byKey(const Key('wallet-welcome-greeting'));
    final create = find.byKey(const Key('wallet-welcome-create'));
    final originalGreetingBounds = tester.getRect(greeting);
    final originalCreate = tester.getRect(create);
    final locales = AppLocalizations.supportedLocales;
    expect(
      lookupAppLocalizations(const Locale('es')).walletSetupGreeting,
      'Bienvenido',
    );
    final start = locales.indexOf(startLocale);
    final originalGreeting = lookupAppLocalizations(
      startLocale,
    ).walletSetupGreeting;
    expect(find.text(originalGreeting), findsOneWidget);
    for (var step = 1; step <= locales.length; step++) {
      await tester.pump(Duration(milliseconds: step == 1 ? 1000 : 750));
      final incoming = lookupAppLocalizations(
        locales[(start + step) % locales.length],
      ).walletSetupGreeting;
      expect(find.text(incoming), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 250));
      expect(tester.getRect(greeting), originalGreetingBounds);
      expect(tester.getRect(create), originalCreate);
      expect(tester.takeException(), isNull);
    }
    expect(find.text(originalGreeting), findsOneWidget);
  });

  testWidgets('reduced motion keeps the greeting in the app language', (
    tester,
  ) async {
    const locale = Locale('pt');
    await _pump(tester, walletTab: true, locale: locale, reduceMotion: true);
    await tester.pump(const Duration(seconds: 3));
    expect(
      find.text(lookupAppLocalizations(locale).walletSetupGreeting),
      findsOneWidget,
    );
    expect(find.text('Bem vindo'), findsOneWidget);
    expect(find.text('Welcome'), findsNothing);
  });

  testWidgets('MPC opens its original form and back keeps the chooser', (
    tester,
  ) async {
    final harness = await _pump(tester);
    await _tap(tester, 'wallet-welcome-create');
    expect(
      find.descendant(
        of: find.byKey(const Key('wallet-create-mpc-option')),
        matching: find.text('Recommended for advanced users.'),
      ),
      findsOneWidget,
    );
    await _tap(tester, 'wallet-create-mpc-option');
    for (var step = 0; step < 4; step++) {
      await _tap(tester, 'mpc-intro-next');
    }
    expect(find.byType(InAppCreateScreen), findsOneWidget);
    expect(find.byWidgetPredicate((w) => w is SegmentedButton), findsOneWidget);
    expect(find.text('Send verification code'), findsOneWidget);
    expect(find.text('Import existing wallet'), findsNothing);
    expect(harness.wallet.backend.clientRequests, 0);
    await _back(tester, InAppCreateScreen);
    expect(find.byType(WalletCreateOptionsScreen), findsOneWidget);
    expect(harness.result, isNull);
    expect(tester.takeException(), isNull);
  });

  for (final locale in AppLocalizations.supportedLocales) {
    testWidgets('MPC intro steps and back navigation in $locale', (
      tester,
    ) async {
      final harness = await _pump(
        tester,
        locale: locale,
        size: const Size(320, 568),
        textScale: 1.5,
      );
      await _tap(tester, 'wallet-welcome-create');
      await _tap(tester, 'wallet-create-mpc-option');
      final l10n = AppLocalizations.of(
        tester.element(find.byType(MpcWalletIntroScreen)),
      );
      final titles = [
        l10n.mpcIntroSplitTitle,
        l10n.mpcIntroPhraseTitle,
        l10n.mpcIntroSecurityTitle,
        l10n.mpcIntroRestoreTitle,
      ];
      for (var step = 0; step < titles.length; step++) {
        expect(find.text(titles[step]), findsOneWidget);
        expect(find.byType(InAppCreateScreen), findsNothing);
        if (step > 0) {
          final (body, emphasis) = switch (step) {
            1 => (l10n.mpcIntroPhraseBody, l10n.mpcIntroPhraseEmphasis),
            2 => (l10n.mpcIntroSecurityBody, l10n.mpcIntroSecurityEmphasis),
            _ => (l10n.mpcIntroRestoreBody, l10n.mpcIntroRestoreEmphasis),
          };
          final text = tester.widget<Text>(find.text('$body\n\n$emphasis'));
          final paragraph = text.textSpan! as TextSpan;
          final bold = paragraph.children!.last as TextSpan;
          expect(bold.text, emphasis);
          expect(bold.style!.fontWeight, FontWeight.w700);
        }
        expect(tester.takeException(), isNull);
        if (step + 1 < titles.length) await _tap(tester, 'mpc-intro-next');
      }
      expect(harness.wallet.backend.clientRequests, 0);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text(l10n.mpcIntroSecurityTitle), findsOneWidget);
      for (var step = 0; step < 3; step++) {
        await _tap(tester, 'mpc-intro-back');
      }
      expect(find.byType(WalletCreateOptionsScreen), findsOneWidget);
    });
  }

  testWidgets(
    'seed creation opens without generation and preserves completion routing',
    (tester) async {
      final harness = await _pump(tester);
      await _tap(tester, 'wallet-welcome-create');
      await _tap(tester, 'wallet-create-seed-option');
      expect(find.byType(CreateSeedWalletScreen), findsOneWidget);
      expect(harness.wallet.backend.clientRequests, 0);
      await _back(tester, CreateSeedWalletScreen);
      expect(find.byType(WalletCreateOptionsScreen), findsOneWidget);
      await _tap(tester, 'wallet-create-seed-option');
      await _back(tester, CreateSeedWalletScreen, true);
      expect(harness.result, true);
      expect(find.text('Open setup'), findsOneWidget);
    },
  );

  testWidgets('MPC success returns through both menus to the caller', (
    tester,
  ) async {
    final harness = await _pump(tester);
    await _tap(tester, 'wallet-welcome-create');
    await _tap(tester, 'wallet-create-mpc-option');
    for (var step = 0; step < 4; step++) {
      await _tap(tester, 'mpc-intro-next');
    }
    await _back(tester, InAppCreateScreen, true);
    expect(find.text('Open setup'), findsOneWidget);
    expect(harness.result, true);
    expect(find.byType(WalletWelcomeScreen), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final (key, screen) in [
    ('wallet-import-private-key-option', InAppImportPrivateKeyScreen),
    ('wallet-import-backup-option', InAppBackupRestoreScreen),
    ('wallet-import-seed-option', InAppImportMnemonicScreen),
  ]) {
    testWidgets('$key preserves cancel and successful completion', (
      tester,
    ) async {
      final harness = await _pump(tester);
      await _tap(tester, 'wallet-welcome-import');
      await _tap(tester, key);
      expect(find.byType(screen), findsOneWidget);
      await _back(tester, screen);
      expect(find.byType(InAppImportScreen), findsOneWidget);
      expect(harness.result, isNull);
      await _tap(tester, key);
      await _back(tester, screen, true);
      expect(harness.result, true);
      expect(find.text('Open setup'), findsOneWidget);
      expect(harness.wallet.backend.clientRequests, 0);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('empty wallet tab opens welcome without an extra gate', (
    tester,
  ) async {
    await _pump(tester, walletTab: true);
    final welcome = tester.widget<WalletWelcomeScreen>(
      find.byType(WalletWelcomeScreen),
    );
    expect(welcome.showBackButton, false);
    expect(find.byType(BackButton), findsNothing);
    await _tap(tester, 'wallet-welcome-import');
    await _tap(tester, 'wallet-import-seed-option');
    await _back(tester, InAppImportMnemonicScreen, true);
    expect(find.byType(WalletScreen), findsOneWidget);
    expect(find.byType(WalletWelcomeScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
