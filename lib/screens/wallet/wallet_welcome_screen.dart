import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../l10n/l10n.dart';
import '../../services/app_lock_controller.dart';
import '../../theme/tibane_theme.dart';
import '../settings/app_lock_settings_tile.dart';
import 'add_hardware_wallet_screen.dart';
import '../../widgets/cat_logo.dart';
import 'inapp_import_screen.dart';
import 'wallet_create_options_screen.dart';

class WalletWelcomeScreen extends StatelessWidget {
  const WalletWelcomeScreen({super.key, this.showBackButton = true});

  final bool showBackButton;

  Future<void> _open(BuildContext context, Widget screen) async {
    final done = await Navigator.of(
      context,
    ).push<bool>(MaterialPageRoute(builder: (_) => screen));
    if (showBackButton && done == true && context.mounted) {
      Navigator.of(context).pop(true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final lock = context.watch<AppLockController?>();
    final buttonStyle = FilledButton.styleFrom(
      backgroundColor: context.tibaneColors.orange,
      foregroundColor: TibaneColors.black,
      minimumSize: const Size.fromHeight(56),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
      shape: const StadiumBorder(),
      textStyle: Theme.of(context).textTheme.labelLarge?.copyWith(
        fontSize: 20.7,
        fontWeight: FontWeight.w600,
        letterSpacing: 0,
      ),
    );
    return Scaffold(
      backgroundColor: context.tibaneColors.background,
      appBar: showBackButton ? AppBar() : null,
      body: SafeArea(
        child: Align(
          alignment: const Alignment(0, -0.18),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 24, 24, 40),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(
                    key: Key('wallet-welcome-logo'),
                    height: 150,
                    child: Center(child: CatLogo(size: 118)),
                  ),
                  const SizedBox(height: 2.8),
                  const _WelcomeHeading(),
                  const SizedBox(height: 20),
                  FilledButton(
                    key: const Key('wallet-welcome-create'),
                    onPressed: () =>
                        _open(context, const WalletCreateOptionsScreen()),
                    style: buttonStyle,
                    child: Text(
                      l10n.inappCreateButton,
                      textAlign: TextAlign.center,
                    ),
                  ),
                  const SizedBox(height: 12),
                  FilledButton(
                    key: const Key('wallet-welcome-import'),
                    onPressed: () => _open(context, const InAppImportScreen()),
                    style: buttonStyle,
                    child: Text(
                      l10n.inappImportTitle,
                      textAlign: TextAlign.center,
                    ),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    key: const Key('wallet-welcome-hardware'),
                    onPressed: () =>
                        _open(context, const AddHardwareWalletScreen()),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: TibaneColors.orange,
                      side: const BorderSide(color: TibaneColors.orange),
                      minimumSize: const Size.fromHeight(52),
                      shape: const StadiumBorder(),
                    ),
                    icon: const Icon(Icons.usb),
                    label: Text(l10n.hwAddTitle, textAlign: TextAlign.center),
                  ),
                  if (!showBackButton &&
                      lock != null &&
                      lock.ready &&
                      !lock.enabled)
                    TextButton.icon(
                      key: const Key('welcome-app-lock'),
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) =>
                              AppLockSettingsScreen(controller: lock),
                        ),
                      ),
                      icon: const Icon(Icons.lock_outline, size: 18),
                      label: Text(
                        l10n.appLockRecommend,
                        textAlign: TextAlign.center,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _WelcomeHeading extends StatefulWidget {
  const _WelcomeHeading();

  @override
  State<_WelcomeHeading> createState() => _WelcomeHeadingState();
}

class _WelcomeHeadingState extends State<_WelcomeHeading> {
  static const _locales = AppLocalizations.supportedLocales;
  static const _interval = Duration(seconds: 1);
  static const _transition = Duration(milliseconds: 220);
  Locale? _appLocale;
  int _index = 0;
  Timer? _rotation;
  bool _reduceMotion = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final locale = Localizations.localeOf(context);
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    final canRotate = TickerMode.valuesOf(context).enabled && !_reduceMotion;
    if (_appLocale != locale || !canRotate) {
      _appLocale = locale;
      final index = _locales.indexWhere(
        (supported) => supported.languageCode == locale.languageCode,
      );
      _index = index < 0 ? 0 : index;
      _rotation?.cancel();
      _rotation = null;
    }
    if (canRotate) {
      _rotation ??= Timer.periodic(_interval, (_) {
        setState(() => _index = (_index + 1) % _locales.length);
      });
    }
  }

  @override
  void dispose() {
    _rotation?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const greetingSize = 39.6;
    final locale = _locales[_index];
    final style = TextStyle(
      color: context.tibaneColors.text,
      fontSize: greetingSize,
      height: 1.2,
      letterSpacing: 0,
      fontWeight: FontWeight.w700,
    );
    return Semantics(
      header: true,
      label: context.l10n.walletSetupGreeting,
      excludeSemantics: true,
      child: SizedBox(
        key: const Key('wallet-welcome-greeting'),
        width: double.infinity,
        height: MediaQuery.textScalerOf(context).scale(greetingSize) * 1.35,
        child: AnimatedSwitcher(
          duration: _reduceMotion ? Duration.zero : _transition,
          switchInCurve: Curves.easeOut,
          switchOutCurve: Curves.easeIn,
          transitionBuilder: (child, animation) => FadeTransition(
            opacity: animation,
            child: SlideTransition(
              position: Tween(
                begin: const Offset(0, 0.18),
                end: Offset.zero,
              ).animate(animation),
              child: child,
            ),
          ),
          child: SizedBox.expand(
            key: ValueKey(locale),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                lookupAppLocalizations(locale).walletSetupGreeting,
                locale: locale,
                maxLines: 1,
                style: style,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
