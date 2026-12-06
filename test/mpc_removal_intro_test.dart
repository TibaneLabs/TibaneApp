import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:tibaneapp/l10n/gen/app_localizations.dart';
import 'package:tibaneapp/screens/wallet/mpc_removal_intro_screen.dart';
import 'package:tibaneapp/theme/tibane_theme.dart';

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);
  for (final locale in AppLocalizations.supportedLocales) {
    testWidgets(
      'MPC removal keeps actions visible and requires consent: $locale',
      (tester) async {
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        var confirmed = 0;
        await tester.pumpWidget(
          MaterialApp(
            theme: TibaneTheme.darkTheme,
            locale: locale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  if (await showMpcRemovalIntro(context, 'Test wallet') ==
                      true) {
                    confirmed++;
                  }
                },
                child: const Text('Open'),
              ),
            ),
          ),
        );
        final next = find.byKey(const Key('mpc-removal-next'));
        final back = find.byKey(const Key('mpc-removal-back'));
        final confirm = find.byKey(const Key('mpc-removal-confirm'));
        final phrase = find.byKey(const Key('mpc-removal-phrase'));
        Future<void> tap(Finder f) async {
          expect(f.hitTestable(), findsOneWidget);
          await tester.tap(f);
          await tester.pumpAndSettle();
        }

        await tap(find.text('Open'));
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.text('Test wallet'), findsOneWidget);
        expect(back.hitTestable(), findsOneWidget);
        await tap(next);
        expect(back.hitTestable(), findsOneWidget);
        await tap(back);
        await tap(back);
        expect(confirmed, 0);
        await tap(find.text('Open'));
        await tap(next);
        await tap(next);
        expect(back.hitTestable(), findsOneWidget);
        expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
        final l10n = AppLocalizations.of(tester.element(phrase));
        await tester.ensureVisible(phrase);
        await tester.enterText(phrase, l10n.walletDetailsRemoveConfirmPhrase);
        await tester.pumpAndSettle();
        await tap(back);
        await tap(next);
        expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
        await tester.ensureVisible(phrase);
        await tester.enterText(phrase, l10n.walletDetailsRemoveConfirmPhrase);
        await tester.pumpAndSettle();
        await tap(confirm);
        expect(confirmed, 1);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
