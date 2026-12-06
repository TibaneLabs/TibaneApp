import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tibaneapp/l10n/gen/app_localizations.dart';
import 'package:tibaneapp/screens/settings/preferences_screen.dart';
import 'package:tibaneapp/services/appearance_preferences.dart';
import 'package:tibaneapp/services/locale_controller.dart';
import 'package:tibaneapp/services/uk_compliance_service.dart';
import 'package:tibaneapp/theme/tibane_theme.dart';
import 'package:tibaneapp/widgets/tibane_card.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('dark is the default and the explicit mode persists', () async {
    final first = AppearancePreferences();
    addTearDown(first.dispose);
    await first.load();
    expect(first.mode, ThemeMode.dark);
    await first.setMode(ThemeMode.light);
    final second = AppearancePreferences();
    addTearDown(second.dispose);
    await second.load();
    expect(second.mode, ThemeMode.light);
    await second.setMode(ThemeMode.dark);
    final third = AppearancePreferences();
    addTearDown(third.dispose);
    await third.load();
    expect(third.mode, ThemeMode.dark);
  });

  test('light theme text and action colors contrast against the page', () {
    final palette = TibanePalette.light;
    final surface = palette.background.computeLuminance();
    for (final color in [
      palette.text,
      palette.textMuted,
      palette.textDim,
      palette.orange,
      palette.cyan,
      palette.error,
      palette.warning,
    ]) {
      expect(
        (surface + 0.05) / (color.computeLuminance() + 0.05),
        greaterThan(4.5),
      );
    }
    expect(
      TibaneTheme.systemOverlay(Brightness.light).statusBarIconBrightness,
      Brightness.dark,
    );
  });

  for (final locale in AppLocalizations.supportedLocales) {
    testWidgets(
      'Preferences switches theme without leaving its route in $locale',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final appearance = AppearancePreferences();
        final language = LocaleController();
        final compliance = UkComplianceService();
        addTearDown(appearance.dispose);
        addTearDown(language.dispose);
        addTearDown(compliance.dispose);
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: appearance),
              ChangeNotifierProvider.value(value: language),
              ChangeNotifierProvider.value(value: compliance),
            ],
            child: Consumer<AppearancePreferences>(
              builder: (_, settings, _) => MaterialApp(
                locale: locale,
                theme: TibaneTheme.lightTheme,
                darkTheme: TibaneTheme.darkTheme,
                themeMode: settings.mode,
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: Builder(
                  builder: (context) => Scaffold(
                    body: TextButton(
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => const PreferencesScreen(),
                        ),
                      ),
                      child: const Text('Open settings'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open settings'));
        await tester.pumpAndSettle();
        final preferences = find.byType(PreferencesScreen);
        final route = ModalRoute.of(tester.element(preferences));
        final l10n = AppLocalizations.of(tester.element(preferences));
        expect(find.text(l10n.settingsGeneralTitle), findsOneWidget);
        Color? pageColor() => tester
            .widget<Scaffold>(
              find.descendant(of: preferences, matching: find.byType(Scaffold)),
            )
            .backgroundColor;
        Color? cardColor() => tester
            .widget<Material>(
              find
                  .descendant(
                    of: find.byType(TibaneCard).first,
                    matching: find.byType(Material),
                  )
                  .first,
            )
            .color;
        expect(pageColor(), TibanePalette.dark.background);
        expect(cardColor(), TibanePalette.dark.card);
        SegmentedButton<ThemeMode> toggle() =>
            tester.widget<SegmentedButton<ThemeMode>>(
              find.byKey(const Key('appearance-mode')),
            );
        const selected = {WidgetState.selected};
        expect(toggle().selected, {ThemeMode.dark});
        expect(
          toggle().style?.backgroundColor?.resolve(selected),
          TibanePalette.dark.orange,
        );
        expect(
          toggle().style?.foregroundColor?.resolve(selected),
          TibaneColors.black,
        );
        await tester.tap(find.text(l10n.settingsAppearanceLight));
        await tester.pumpAndSettle();
        expect(pageColor(), TibanePalette.light.background);
        expect(cardColor(), TibanePalette.light.card);
        expect(toggle().selected, {ThemeMode.light});
        expect(
          toggle().style?.backgroundColor?.resolve(selected),
          TibanePalette.light.orange,
        );
        expect(ModalRoute.of(tester.element(preferences)), same(route));
        await tester.tap(find.text(l10n.settingsAppearanceDark));
        await tester.pumpAndSettle();
        expect(pageColor(), TibanePalette.dark.background);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
