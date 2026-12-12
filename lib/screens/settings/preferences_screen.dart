import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../l10n/l10n.dart';
import '../../services/appearance_preferences.dart';
import '../../services/locale_controller.dart';
import '../../services/uk_compliance_service.dart';
import '../../theme/tibane_theme.dart';
import '../../widgets/tibane_card.dart';
import '../about_screen.dart';
import '../settings_screen.dart' show SettingsTile;
import 'browser_screen.dart';
import 'language_screen.dart';

/// Sub-screen reached from Settings → "Preferences". Catch-all for app-level
/// options that aren't tied to a specific wallet/security flow.
class PreferencesScreen extends StatelessWidget {
  const PreferencesScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final locale = context.watch<LocaleController>().locale;
    return Scaffold(
      backgroundColor: context.tibaneColors.background,
      appBar: AppBar(title: Text(l10n.settingsGeneralTitle)),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const _AppearanceTile(),
              const SizedBox(height: 6),
              const _UkComplianceTile(),
              const SizedBox(height: 6),
              SettingsTile(
                icon: Icons.translate,
                title: l10n.settingsLanguageTitle,
                subtitle: languageDisplayName(l10n, locale),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const LanguageScreen()),
                ),
              ),
              const SizedBox(height: 6),
              SettingsTile(
                icon: Icons.public,
                title: l10n.browserTitle,
                subtitle: l10n.settingsBrowserSubtitle,
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const BrowserScreen()),
                ),
              ),
              const SizedBox(height: 6),
              SettingsTile(
                icon: Icons.info_outline,
                title: l10n.generalAboutTitle,
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => Scaffold(
                      backgroundColor: context.tibaneColors.background,
                      appBar: AppBar(title: Text(l10n.generalAboutAppBarTitle)),
                      body: const SafeArea(child: AboutScreen()),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AppearanceTile extends StatelessWidget {
  const _AppearanceTile();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final appearance = context.watch<AppearancePreferences?>();
    return TibaneCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l10n.settingsAppearanceTitle,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 10),
          SegmentedButton<ThemeMode>(
            key: const Key('appearance-mode'),
            style: SegmentedButton.styleFrom(
              foregroundColor: context.tibaneColors.text,
              selectedBackgroundColor: context.tibaneColors.orange,
              selectedForegroundColor: TibaneColors.black,
            ),
            segments: [
              ButtonSegment(
                value: ThemeMode.dark,
                label: Text(l10n.settingsAppearanceDark),
                icon: const Icon(Icons.dark_mode_outlined, size: 18),
              ),
              ButtonSegment(
                value: ThemeMode.light,
                label: Text(l10n.settingsAppearanceLight),
                icon: const Icon(Icons.light_mode_outlined, size: 18),
              ),
            ],
            selected: {appearance?.mode ?? ThemeMode.dark},
            showSelectedIcon: false,
            onSelectionChanged: appearance == null
                ? null
                : (selection) => appearance.setMode(selection.single),
          ),
        ],
      ),
    );
  }
}

class _UkComplianceTile extends StatelessWidget {
  const _UkComplianceTile();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final uk = context.watch<UkComplianceService>();
    final country = uk.detectedCountryCode ?? 'unknown';
    final detected = country == 'GB' || country == 'GBR';
    final subtitle = detected
        ? l10n.generalUkComplianceDetected
        : (uk.isForced
              ? l10n.generalUkComplianceForced
              : l10n.generalUkComplianceRegion(country));
    return TibaneCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                uk.isUk ? Icons.shield_outlined : Icons.public,
                color: uk.isUk
                    ? context.tibaneColors.warning
                    : context.tibaneColors.textMuted,
                size: 20,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.generalUkComplianceTitle,
                      style: TextStyle(
                        color: context.tibaneColors.text,
                        fontSize: 15,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: context.tibaneMono(
                        fontSize: 11,
                        color: context.tibaneColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              if (!detected)
                Switch(
                  value: uk.isForced,
                  activeThumbColor: context.tibaneColors.orange,
                  onChanged: (v) => uk.setForceUk(v),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
