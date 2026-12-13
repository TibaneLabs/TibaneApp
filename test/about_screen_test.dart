import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:libwallet/libwallet.dart' as lw;
import 'package:provider/provider.dart';
import 'package:tibaneapp/l10n/gen/app_localizations.dart';
import 'package:tibaneapp/screens/about_screen.dart';
import 'package:tibaneapp/services/wallet/libwallet_backend.dart';
import 'package:tibaneapp/services/wallet_service.dart';
import 'package:tibaneapp/theme/tibane_theme.dart';

class _Client implements lw.LibwalletClient, lw.InfoApi {
  @override
  lw.InfoApi get info => this;

  @override
  Future<lw.VersionInfo> versionInfo() async => const lw.VersionInfo(
    version: lw.libwalletPackageVersion,
    gitTag: 'test-revision',
    dateTag: '20261205101010',
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Backend extends LibwalletBackend {
  _Backend({required this.available});
  final bool available;

  @override
  Future<lw.LibwalletClient> ensureClient() async {
    if (!available) throw StateError('native library unavailable');
    return _Client();
  }
}

class _Wallet extends WalletService {
  _Wallet(this.libwallet);

  @override
  final _Backend libwallet;
}

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  for (final available in [true, false]) {
    testWidgets('About displays app version; LibWallet available: $available', (
      tester,
    ) async {
      const channel = MethodChannel('net.tibane.tibaneapp/app_info');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'version');
        return '9.8.7';
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final backend = _Backend(available: available);
      addTearDown(backend.dispose);
      await tester.pumpWidget(
        ChangeNotifierProvider<WalletService>(
          create: (_) => _Wallet(backend),
          child: MaterialApp(
            theme: TibaneTheme.darkTheme,
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const Scaffold(body: AboutScreen()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('App version'), findsOneWidget);
      expect(find.text('9.8.7'), findsOneWidget);
      expect(find.text('LibWallet'), findsOneWidget);
      expect(
        find.text(available ? lw.libwalletPackageVersion : 'unavailable'),
        findsOneWidget,
      );
      expect(find.text('test-revision'), findsNothing);
      expect(find.text('20261205101010'), findsNothing);
      expect(
        find.text('native library unavailable', findRichText: true),
        findsNothing,
      );
      expect(find.text('Built on Solana'), findsNothing);
    });
  }
}
