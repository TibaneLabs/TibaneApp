import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../l10n/l10n.dart';
import '../services/wallet_service.dart';
import '../theme/tibane_theme.dart';
import '../widgets/cat_logo.dart';
import '../widgets/tibane_card.dart';
import '../utils/context_extensions.dart';

const _appInfoChannel = MethodChannel('net.tibane.tibaneapp/app_info');

class AboutScreen extends StatefulWidget {
  const AboutScreen({super.key});

  @override
  State<AboutScreen> createState() => _AboutScreenState();
}

class _AboutScreenState extends State<AboutScreen> {
  late final Future<String?> _appVersion;
  late final Future<String> _libwalletVersion;

  @override
  void initState() {
    super.initState();
    _appVersion = _appInfoChannel.invokeMethod<String>('version');
    _libwalletVersion = _loadLibwalletVersion();
  }

  Future<String> _loadLibwalletVersion() async {
    final client = await context.read<WalletService>().libwallet.ensureClient();
    return (await client.info.versionInfo()).version;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 16),
          // Hero
          Center(
            child: Column(
              children: [
                const CatLogo(size: 96, glow: true),
                const SizedBox(height: 20),
                ShaderMask(
                  shaderCallback: (bounds) =>
                      TibaneColors.brandGradient.createShader(bounds),
                  child: Text(
                    'Tibane Labs',
                    style: context.textTheme.headlineLarge?.copyWith(
                      color: Colors.white,
                      letterSpacing: -0.5,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  l10n.aboutHeroTagline,
                  style: context.tibaneSerif(
                    fontSize: 18,
                    color: context.tibaneColors.textMuted,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 32),

          // Story
          TibaneCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.aboutStoryTitle,
                  style: context.textTheme.titleMedium?.copyWith(
                    color: context.tibaneColors.text,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  l10n.aboutStoryParagraph1,
                  style: context.textTheme.bodyMedium?.copyWith(
                    color: context.tibaneColors.textMuted,
                    height: 1.7,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  l10n.aboutStoryParagraph2,
                  style: context.textTheme.bodyMedium?.copyWith(
                    color: context.tibaneColors.textMuted,
                    height: 1.7,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          // Links
          Text(
            l10n.aboutLinksSection,
            style: context.tibaneMono(
              fontSize: 10,
              color: context.tibaneColors.textDim,
            ),
          ),
          const SizedBox(height: 12),
          _LinkCard(
            icon: Icons.language,
            label: l10n.aboutLinkWebsite,
            url: 'https://tibane.net',
          ),
          const SizedBox(height: 8),
          _LinkCard(
            icon: Icons.chat,
            label: l10n.aboutLinkTwitter,
            url: 'https://x.com/TibaneLabs',
          ),
          const SizedBox(height: 32),

          // Diagnostics
          Text(
            l10n.aboutDiagnosticsSection,
            style: context.tibaneMono(
              fontSize: 10,
              color: context.tibaneColors.textDim,
            ),
          ),
          const SizedBox(height: 12),
          TibaneCard(
            padding: const EdgeInsets.all(14),
            child: Column(
              children: [
                _VersionInfoRow(
                  label: l10n.aboutAppVersion,
                  version: _appVersion,
                ),
                _VersionInfoRow(label: 'LibWallet', version: _libwalletVersion),
              ],
            ),
          ),
          const SizedBox(height: 32),

          Center(
            child: Text(
              l10n.aboutCopyright,
              style: context.tibaneMono(
                fontSize: 11,
                color: context.tibaneColors.textDim,
              ),
            ),
          ),
          const SizedBox(height: 20),
        ],
      ),
    );
  }
}

class _LinkCard extends StatelessWidget {
  final IconData icon;
  final String label;
  final String url;

  const _LinkCard({required this.icon, required this.label, required this.url});

  @override
  Widget build(BuildContext context) {
    return TibaneCard(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      onTap: () =>
          launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication),
      child: Row(
        children: [
          Icon(icon, size: 20, color: context.tibaneColors.orange),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                color: context.tibaneColors.text,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          Text(
            url.replaceAll('https://', ''),
            style: context.tibaneMono(
              fontSize: 11,
              color: context.tibaneColors.textDim,
            ),
          ),
          const SizedBox(width: 8),
          Icon(
            Icons.open_in_new,
            size: 14,
            color: context.tibaneColors.textDim,
          ),
        ],
      ),
    );
  }
}

class _VersionInfoRow extends StatelessWidget {
  final String label;
  final Future<String?> version;

  const _VersionInfoRow({required this.label, required this.version});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Text(
            label,
            style: context.tibaneMono(
              fontSize: 11,
              color: context.tibaneColors.textDim,
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: FutureBuilder<String?>(
            future: version,
            builder: (context, snapshot) {
              final l10n = context.l10n;
              final value = snapshot.data?.trim();
              return Text(
                snapshot.connectionState != ConnectionState.done
                    ? l10n.aboutDiagLoading
                    : value != null && value.isNotEmpty
                    ? value
                    : l10n.aboutDiagUnavailable,
                style: context.tibaneMono(
                  fontSize: 11,
                  color: context.tibaneColors.text,
                ),
              );
            },
          ),
        ),
      ],
    ),
  );
}
