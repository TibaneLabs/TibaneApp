import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/l10n.dart';
import '../services/wallet_service.dart';
import '../theme/tibane_theme.dart';
import '../widgets/tibane_app_bar.dart';
import '../widgets/tibane_card.dart';
import 'settings/connections_screen.dart';
import 'settings/preferences_screen.dart';
import 'settings/help_faq_screen.dart';
import 'settings/security_center_screen.dart';
import 'settings/security_privacy_screen.dart';
import 'settings/wallets_accounts_screen.dart';
import 'tools_screen.dart';
import 'wallet/activity_screen.dart';

/// Top-level Settings screen. Shows the drill-down categories and the
/// lock/disconnect tile.
///
/// Each category screen lives in `lib/screens/settings/` and owns its
/// own Scaffold + AppBar; this screen just routes into them.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final wallet = context.watch<WalletService>();
    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const ReclaimSolCard(key: Key('settings-reclaim-sol')),
          const SizedBox(height: 6),
          SettingsTile(
            key: const Key('settings-activity'),
            title: l10n.dashboardTabActivity,
            subtitle: l10n.settingsActivitySubtitle,
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => Scaffold(
                  backgroundColor: context.tibaneColors.background,
                  appBar: TibaneAppBar(
                    leading: BackButton(key: Key('activity-back')),
                  ),
                  body: ActivityScreen(),
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          SettingsTile(
            key: const Key('settings-tools'),
            title: l10n.homeToolsCardTitle,
            subtitle: l10n.settingsToolsSubtitle,
            onTap: () => Navigator.of(
              context,
            ).push(MaterialPageRoute(builder: (_) => const ToolsScreen())),
          ),
          const SizedBox(height: 20),
          _SectionLabel(
            l10n.settingsSection,
            key: const Key('settings-heading'),
          ),
          const SizedBox(height: 10),
          SettingsTile(
            icon: Icons.account_balance_wallet_outlined,
            title: l10n.settingsWalletsAccountsTitle,
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const WalletsAccountsScreen()),
            ),
          ),
          const SizedBox(height: 6),
          SettingsTile(
            key: const Key('settings-security-center'),
            icon: Icons.shield_outlined,
            title: l10n.securityCenterTitle,
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const SecurityCenterScreen()),
            ),
          ),
          const SizedBox(height: 6),
          SettingsTile(
            icon: Icons.lock_outline,
            title: l10n.settingsSecurityPrivacyTitle,
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const SecurityPrivacyScreen()),
            ),
          ),
          const SizedBox(height: 6),
          SettingsTile(
            icon: Icons.link,
            title: l10n.settingsConnectionsTitle,
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const ConnectionsScreen()),
            ),
          ),
          const SizedBox(height: 6),
          SettingsTile(
            icon: Icons.tune,
            title: l10n.settingsGeneralTitle,
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const PreferencesScreen()),
            ),
          ),
          const SizedBox(height: 6),
          SettingsTile(
            icon: Icons.help_outline,
            title: l10n.helpFaqTitle,
            onTap: () => Navigator.of(
              context,
            ).push(MaterialPageRoute(builder: (_) => const HelpFaqScreen())),
          ),

          // In-app wallets are lockless (no persistent unlock to lock), so the
          // tile applies only to external MWA wallets — "Disconnect".
          if (wallet.isConnected && wallet.kind != WalletKind.inapp) ...[
            const SizedBox(height: 24),
            SettingsTile(
              icon: Icons.logout_outlined,
              title: l10n.actionDisconnect,
              destructive: true,
              onTap: () => _confirmDisconnect(context, wallet),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _confirmDisconnect(
    BuildContext context,
    WalletService wallet,
  ) async {
    final l10n = context.l10n;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: context.tibaneColors.card,
        title: Text(l10n.settingsDisconnectDialogTitle),
        content: Text(
          l10n.settingsDisconnectDialogBody,
          style: TextStyle(color: context.tibaneColors.textMuted),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(l10n.actionCancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(
              l10n.actionDisconnect,
              style: TextStyle(color: context.tibaneColors.error),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    // External "Disconnect" tears down the MWA session (libwallet doesn't own
    // those keys). In-app wallets are lockless and stay on the device — there's
    // nothing to lock; switch away via the wallet switcher instead.
    await wallet.disconnect();
  }
}

class _SectionLabel extends StatelessWidget {
  final String text;

  const _SectionLabel(this.text, {super.key});

  @override
  Widget build(BuildContext context) {
    return Text(
      text.toUpperCase(),
      style: context.tibaneMono(
        fontSize: 11,
        color: context.tibaneColors.textDim,
      ),
    );
  }
}

/// Reusable row used by the top-level Settings screen and every
/// sub-screen under `lib/screens/settings/`. Public so the sub-screens
/// can import it from one place instead of duplicating the styling.
class SettingsTile extends StatelessWidget {
  final IconData? icon;
  final String title;
  final String? subtitle;
  final VoidCallback onTap;
  final bool destructive;

  const SettingsTile({
    super.key,
    this.icon,
    required this.title,
    required this.onTap,
    this.subtitle,
    this.destructive = false,
  });

  @override
  Widget build(BuildContext context) {
    final color = destructive
        ? context.tibaneColors.error
        : context.tibaneColors.text;
    return TibaneCard(
      onTap: onTap,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          if (icon != null) ...[
            Icon(icon, color: color, size: 24),
            const SizedBox(width: 14),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: color,
                    fontSize: 17.25 * 1.15,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: 2),
                  Text(subtitle!, style: cardSubtitleStyle(context)),
                ],
              ],
            ),
          ),
          if (icon != null)
            Icon(
              Icons.chevron_right,
              color: context.tibaneColors.textDim,
              size: 21.6,
            ),
        ],
      ),
    );
  }
}
