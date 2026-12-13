import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:phone_form_field/phone_form_field.dart';
import 'package:provider/provider.dart';

import 'constants/solana_constants.dart';
import 'l10n/fallback_localizations_delegate.dart';
import 'l10n/l10n.dart';
import 'screens/browser/dapp_browser_screen.dart';
import 'screens/clawdwallet/pairing_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/swap_screen.dart';
import 'screens/wallet/biometric_migration_screen.dart';
import 'screens/wallet/post_create_backup_screen.dart';
import 'screens/wallet/wallet_screen.dart';
import 'screens/wallet/widgets/hardware_status.dart';
import 'services/balances_store.dart';
import 'services/app_lock_controller.dart';
import 'services/appearance_preferences.dart';
import 'services/browser_preferences.dart';
import 'services/locale_controller.dart';
import 'services/token_icon_cache.dart';
import 'services/token_meta_store.dart';
import 'services/uk_compliance_service.dart';
import 'services/wallet/biometric_migration_reminder.dart';
import 'services/wallet/initial_backup_pending.dart';
import 'utils/log.dart' show silenceDebugLogsInRelease;
import 'services/wallet_service.dart';
import 'theme/tibane_theme.dart';
import 'widgets/cat_logo.dart';
import 'widgets/app_lock_gate.dart';
import 'widgets/tibane_app_bar.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  silenceDebugLogsInRelease();

  SystemChrome.setSystemUIOverlayStyle(
    TibaneTheme.systemOverlay(Brightness.dark),
  );

  // Lock to portrait only
  SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);

  runApp(const TibaneApp());
}

/// Root navigator key — used by the deep-link listener to push the
/// pairing screen without needing a `BuildContext`.
final GlobalKey<NavigatorState> rootNavigatorKey = GlobalKey<NavigatorState>();

/// Pick the app UI locale for a device locale, given the locales we ship.
///
/// Used as `MaterialApp.localeResolutionCallback` when no explicit language is
/// chosen. Prefers an exact language+country match, then a language-only match
/// (so `fr_CA`→`fr`, `ja_JP`→`ja`, and any Portuguese `pt_BR`/`pt_PT`→`pt`),
/// and falls back to English for anything we don't ship. Pure, for unit testing.
Locale resolveAppLocale(Locale? deviceLocale, Iterable<Locale> supported) {
  const fallback = Locale('en');
  if (deviceLocale == null) return fallback;
  for (final l in supported) {
    if (l.languageCode == deviceLocale.languageCode &&
        l.countryCode == deviceLocale.countryCode) {
      return l;
    }
  }
  for (final l in supported) {
    if (l.languageCode == deviceLocale.languageCode) return l;
  }
  return fallback;
}

/// Whether the startup gate (D16) can reveal the app instead of the loading
/// splash. Pending until the biometric-migration check resolves; then reveal
/// immediately when migration is needed (its screen comes next), otherwise wait
/// for the first wallet-data snapshot. Pure, for unit testing.
@visibleForTesting
bool startupGateReady({
  required bool? needsMigration,
  required bool walletDataReady,
}) {
  if (needsMigration == null) return false;
  if (needsMigration) return true;
  return walletDataReady;
}

/// What a system back-press does from the shell (D-nav-3). With per-tab
/// Navigators, back pops the active tab's stack when it has one; at a tab root
/// there's nothing to pop, so the app closes — matching the pre-migration
/// behaviour where back on a root tab exited. Pure, for unit testing.
enum ShellBackAction { popTab, exitApp }

enum ShellTab { wallet, browser, settings }

@visibleForTesting
ShellBackAction shellBackAction({required bool activeTabCanPop}) =>
    activeTabCanPop ? ShellBackAction.popTab : ShellBackAction.exitApp;

@visibleForTesting
bool bottomTabTapPopsToRoot(int index) =>
    index == ShellTab.wallet.index || index == ShellTab.settings.index;

/// Lazy-build + pause state for the Browse tab, given whether it was already
/// built (`wasVisited`) and the active tab index. The heavy webview is built
/// only once the tab is first opened (`visited`), then stays alive but paused
/// (`active` false) whenever another tab is showing. Pure, for unit testing.
@visibleForTesting
({bool visited, bool active}) browserTabState({
  required bool wasVisited,
  required int activeIndex,
}) {
  final active = activeIndex == ShellTab.browser.index;
  return (visited: wasVisited || active, active: active);
}

class TibaneApp extends StatelessWidget {
  const TibaneApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider(
          lazy: false,
          create: (_) => AppLockController()..load(),
        ),
        // App language: null = System default (follow device). Drives
        // MaterialApp.locale; the Settings → Preferences switcher writes to it.
        ChangeNotifierProvider(create: (_) => LocaleController()..load()),
        ChangeNotifierProvider(create: (_) => AppearancePreferences()..load()),
        ChangeNotifierProvider(
          create: (_) {
            final wallet = WalletService();
            // Hardware wallets: CatCard pairing, Ledger picker, air-gapped QR
            // requests and device prompts, reachable from any screen.
            installHardwareWalletUi(wallet, rootNavigatorKey);
            unawaited(wallet.tryRestore());
            return wallet;
          },
        ),
        // Centralized holdings + tx store; reads WalletService (listed first so
        // it's resolvable here). See BALANCES_STORE_MIGRATION.md.
        if (!kIsWeb) Provider(create: (_) => TokenIconCache()),
        ChangeNotifierProvider(
          create: (ctx) => BalancesStore(
            ctx.read<WalletService>(),
            tokenIcons: ctx.read<TokenIconCache?>(),
          )..init(),
        ),
        ChangeNotifierProvider(create: (_) => BrowserPreferences()..load()),
        ChangeNotifierProvider(create: (_) => UkComplianceService()..init()),
        // Single source of truth for token logos/metadata; TokenIcon resolves
        // any missing logo through it (Helius backfill). See
        // TOKEN_METADATA_REGISTRY.md.
        ChangeNotifierProvider(create: (_) => TokenMetaStore()),
      ],
      child: Consumer2<LocaleController, AppearancePreferences>(
        builder: (context, localeController, appearance, _) => MaterialApp(
          onGenerateTitle: (ctx) => ctx.l10n.appTitle,
          debugShowCheckedModeBanner: false,
          theme: TibaneTheme.lightTheme,
          darkTheme: TibaneTheme.darkTheme,
          themeMode: appearance.mode,
          themeAnimationDuration: Duration.zero,
          navigatorKey: rootNavigatorKey,
          builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
            value: TibaneTheme.systemOverlay(Theme.of(context).brightness),
            child: AppLockGate(
              controller: context.read<AppLockController>(),
              child: child ?? const SizedBox.shrink(),
            ),
          ),
          // null = follow the device (resolved by localeResolutionCallback);
          // non-null = the user's explicit choice.
          locale: localeController.locale,
          // AppLocalizations powers our translated strings; the Global*
          // delegates localize Material/Cupertino widgets; PhoneFieldLocalization
          // powers the phone_form_field country picker + validator messages.
          // phone_form_field ships fr/pt but not ja, so its delegates are wrapped
          // to fall back to English for any locale they lack — otherwise Flutter
          // logs a debug "locale not supported by all delegates" warning and the
          // picker has no strings for Japanese.
          localizationsDelegates: [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
            for (final d in PhoneFieldLocalization.delegates)
              FallbackLocalizationsDelegate(d, const Locale('en')),
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          localeResolutionCallback: (deviceLocale, supportedLocales) =>
              resolveAppLocale(deviceLocale, supportedLocales),
          home: const TibaneShell(),
        ),
      ),
    );
  }
}

/// Main app shell with bottom navigation
class TibaneShell extends StatefulWidget {
  /// Tab to show on first build. 0=wallet/swap, 1=browse, 2=settings.
  final int initialIndex;

  /// When non-null, forces the Seeker / non-Seeker layout instead of probing
  /// MWA. `false` selects the Wallet tab; `true` selects the Swap tab.
  final bool? forceSeeker;

  const TibaneShell({super.key, this.initialIndex = 0, this.forceSeeker})
    : assert(initialIndex >= 0 && initialIndex < 3);

  @override
  State<TibaneShell> createState() => TibaneShellState();
}

class TibaneShellState extends State<TibaneShell> with WidgetsBindingObserver {
  late int _currentIndex = widget.initialIndex;

  /// One [Navigator] per bottom-nav tab, so pushes stay inside the active tab
  /// and the [BottomNavigationBar] remains visible on pushed screens (Swap,
  /// token/staking detail, settings sub-screens). See NAVIGATION_MIGRATION.md.
  final List<GlobalKey<NavigatorState>> _navKeys = List.generate(
    ShellTab.values.length,
    (_) => GlobalKey<NavigatorState>(),
  );

  /// The active tab index, exposed to the lazily-built Browse tab so its
  /// webview pauses/resumes (via [DAppBrowserScreen.active]) as tabs change.
  /// The tab's Navigator root is built once, so it can't read [_currentIndex]
  /// directly — it listens to this instead. See [_BrowserTab].
  late final ValueNotifier<int> _activeTab = ValueNotifier<int>(
    widget.initialIndex,
  );

  /// Null while checking; true shows the optional biometric migration prompt.
  bool? _needsMigration;

  /// Startup splash backstop (D16): reveal even if the wallet snapshot never
  /// lands (e.g. RPC down), so the app never hangs on the splash.
  bool _splashTimedOut = false;
  Timer? _splashTimeout;

  final AppLinks _appLinks = AppLinks();
  StreamSubscription<Uri>? _linkSub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _splashTimeout = Timer(const Duration(seconds: 8), () {
      if (mounted) setState(() => _splashTimedOut = true);
    });
    _initDeepLinks();
    _checkBiometricMigration();
    _checkInitialBackup();
  }

  /// A new MPC wallet whose required first backup was never saved (the app
  /// was closed on the backup screen) gets that screen again.
  String? _pendingBackupWalletId;

  Future<void> _checkInitialBackup() async {
    try {
      final id = await InitialBackupPending.walletId();
      if (id == null || !mounted) return;
      final client = await context
          .read<WalletService>()
          .libwallet
          .ensureClient();
      final exists = (await client.wallets.list()).any((w) => w.id == id);
      if (!exists) {
        await InitialBackupPending.clear(id);
        return;
      }
      if (mounted) setState(() => _pendingBackupWalletId = id);
    } catch (e) {
      debugPrint('Initial backup check failed: $e');
    }
  }

  Future<void> _checkBiometricMigration() async {
    var need = false;
    try {
      if (await BiometricMigrationReminder.isDue() && mounted) {
        need = await context
            .read<WalletService>()
            .libwallet
            .needsBiometricMigration();
      }
    } catch (e) {
      debugPrint('Biometric migration prompt check failed: $e');
    }
    if (!mounted) return;
    setState(() => _needsMigration = need);
  }

  // Report foreground/background to libwallet so its pollers pause off-screen
  // and resume-poll immediately on foreground (Gap 4). libwallet defaults to
  // active, so we only need the transitions — no initial report. `inactive`
  // is transient (iOS app-switcher / notification shade), so we skip it to
  // avoid thrashing the poller.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final status = switch (state) {
      AppLifecycleState.resumed => 'foreground',
      AppLifecycleState.paused ||
      AppLifecycleState.detached ||
      AppLifecycleState.hidden => 'background',
      AppLifecycleState.inactive => null,
    };
    if (status != null) {
      unawaited(context.read<WalletService>().reportLifecycle(status));
    }
  }

  Future<void> _initDeepLinks() async {
    // Cold start: app launched FROM the URL.
    final initial = await _appLinks.getInitialLink();
    if (initial != null) _handleIncomingUri(initial);

    // Warm: app already running, new intent arrives (singleTop).
    _linkSub = _appLinks.uriLinkStream.listen(
      _handleIncomingUri,
      onError: (e) => debugPrint('deep link stream error: $e'),
    );
  }

  void _handleIncomingUri(Uri uri) {
    // Only act on the pairing scheme we registered; anything else is a
    // stray intent and should be ignored.
    final pairingScheme = appFlavor == 'dev' ? 'tibane-dev' : 'tibane';
    if (uri.scheme != pairingScheme || uri.host != 'pair') return;
    final nav = rootNavigatorKey.currentState;
    if (nav == null) return;
    nav.push(
      MaterialPageRoute(
        builder: (_) =>
            PairingScreen(url: uri.replace(scheme: 'tibane').toString()),
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _linkSub?.cancel();
    _splashTimeout?.cancel();
    _activeTab.dispose();
    super.dispose();
  }

  /// Switch the active bottom-nav tab. Public for screenshot orchestration.
  void navigateTo(int index) => _navigateTo(index);

  void _navigateTo(int index) {
    if (index < 0 || index >= _navKeys.length) return;
    // Wallet/Swap and Settings act like familiar bottom tabs: tapping
    // them returns that tab to its root. Browse keeps its current page/state.
    if (bottomTabTapPopsToRoot(index)) {
      _navKeys[index].currentState?.popUntil((r) => r.isFirst);
    }
    setState(() => _currentIndex = index);
    _activeTab.value = index;
  }

  @override
  Widget build(BuildContext context) {
    // Startup loading gate (D16): hold a branded splash until the migration
    // check resolves AND the first wallet-data snapshot lands (or there's no
    // wallet, or the timeout fires). WalletService is the single libwallet
    // listener and owns `dataReady`; the shell just reads it here.
    final wallet = context.watch<WalletService>();
    if (!startupGateReady(
      needsMigration: _needsMigration,
      walletDataReady: wallet.dataReady || _splashTimedOut,
    )) {
      return const _StartupSplash();
    }

    final pendingBackup = _pendingBackupWalletId;
    if (pendingBackup != null) {
      return PostCreateBackupScreen(
        walletId: pendingBackup,
        onDone: () => setState(() => _pendingBackupWalletId = null),
      );
    }
    if (_needsMigration == true) {
      return BiometricMigrationScreen(
        onDone: () => setState(() => _needsMigration = false),
        onSkip: (dontShowAgain) =>
            BiometricMigrationReminder.defer(dontShowAgain: dontShowAgain),
      );
    }
    // The app's mode follows the CURRENT ACCOUNT's backend: an MWA / Seed Vault
    // account shows the swap-first (external) layout; an in-app MPC account (or
    // no account yet) shows the Wallet dashboard. So switching accounts switches
    // the whole mode. forceSeeker overrides for the screenshot harness; UK users
    // never get the Swap tab.
    final isUk = context.watch<UkComplianceService>().isUk;
    final showSwap =
        (widget.forceSeeker ?? (wallet.currentAccount?.isMwa ?? false)) &&
        !isUk;
    return PopScope(
      // The tab Navigators sit below the root navigator, so a system back must
      // be routed to the active tab's Navigator first; only when it has nothing
      // to pop do we let the app close (matching the pre-migration behaviour
      // where back on a root tab exited).
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        final nav = _navKeys[_currentIndex].currentState;
        switch (shellBackAction(activeTabCanPop: nav?.canPop() ?? false)) {
          case ShellBackAction.popTab:
            unawaited(nav!.maybePop());
          case ShellBackAction.exitApp:
            SystemNavigator.pop();
        }
      },
      child: Scaffold(
        backgroundColor: context.tibaneColors.background,
        body: IndexedStack(
          index: _currentIndex,
          children: [
            // Tab 0 follows the current account's mode: Swap for an MWA account,
            // the Wallet dashboard for an in-app MPC account (or no account).
            // The selection lives in [_WalletOrSwapTab] so this Navigator's
            // root stays stable when the account (and thus the mode) changes.
            _TabNavigator(
              navKey: _navKeys[ShellTab.wallet.index],
              rootBuilder: (_) => Scaffold(
                appBar: TibaneAppBar(onOpenWallet: _openWalletTab),
                body: _WalletOrSwapTab(forceSeeker: widget.forceSeeker),
              ),
            ),
            // Browse: built (and its heavy webview spun up) only after its first
            // visit, and paused while another tab is active — see [_BrowserTab].
            _TabNavigator(
              navKey: _navKeys[ShellTab.browser.index],
              rootBuilder: (_) => Scaffold(
                appBar: TibaneAppBar(onOpenWallet: _openWalletTab),
                body: _BrowserTab(activeTab: _activeTab),
              ),
            ),
            _TabNavigator(
              navKey: _navKeys[ShellTab.settings.index],
              rootBuilder: (_) => Scaffold(
                appBar: TibaneAppBar(onOpenWallet: _openWalletTab),
                body: const SettingsScreen(),
              ),
            ),
          ],
        ),
        // Keep this slot mounted while the keyboard covers it. Removing it
        // changes the form's height again on the last keyboard-dismiss frame.
        bottomNavigationBar: _bottomNav(showSwap),
      ),
    );
  }

  void _openWalletTab() => _navigateTo(ShellTab.wallet.index);

  Widget _bottomNav(bool showSwap) {
    final l10n = context.l10n;
    final media = MediaQuery.of(context);
    return MediaQuery(
      // BottomNavigationBar normally loses the home-indicator padding while
      // typing. Retain it so its height is constant as the keyboard closes.
      data: media.copyWith(
        padding: media.padding.copyWith(bottom: media.viewPadding.bottom),
      ),
      child: Container(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: context.tibaneColors.border)),
        ),
        child: BottomNavigationBar(
          type: BottomNavigationBarType.fixed,
          currentIndex: _currentIndex,
          onTap: _navigateTo,
          items: [
            BottomNavigationBarItem(
              icon: Icon(
                showSwap
                    ? Icons.swap_horiz_outlined
                    : Icons.account_balance_wallet_outlined,
              ),
              activeIcon: Icon(
                showSwap ? Icons.swap_horiz : Icons.account_balance_wallet,
              ),
              label: showSwap
                  ? l10n.bottomNavSwapLabel
                  : l10n.bottomNavWalletLabel,
            ),
            BottomNavigationBarItem(
              icon: const Icon(Icons.travel_explore_outlined),
              activeIcon: const Icon(Icons.travel_explore),
              label: l10n.bottomNavBrowseLabel,
            ),
            BottomNavigationBarItem(
              icon: const Icon(Icons.settings_outlined),
              activeIcon: const Icon(Icons.settings),
              label: l10n.bottomNavSettingsLabel,
            ),
          ],
        ),
      ),
    );
  }
}

/// Branded startup loading screen (D16) shown until wallet data is ready, so
/// the user never sees the cold-start `0`-balance flash before the snapshot
/// lands. See `startupGateReady` + `WalletService.dataReady`.
class _StartupSplash extends StatelessWidget {
  const _StartupSplash();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.tibaneColors.background,
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CatLogo(size: 84, glow: true),
            const SizedBox(height: 24),
            Text(
              'Tibane Labs',
              style: context.tibaneMono(
                fontSize: 13,
                color: context.tibaneColors.textMuted,
              ),
            ),
            const SizedBox(height: 28),
            SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: context.tibaneColors.orange,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Wraps a single bottom-nav tab in its own [Navigator] so pushes stay inside
/// the tab and the shell's [BottomNavigationBar] stays visible. The tab's root
/// screen is [rootBuilder]; detail screens push on top of it within this
/// Navigator. Kept alive across tab switches by the shell's [IndexedStack].
class _TabNavigator extends StatelessWidget {
  final GlobalKey<NavigatorState> navKey;
  final WidgetBuilder rootBuilder;

  const _TabNavigator({required this.navKey, required this.rootBuilder});

  @override
  Widget build(BuildContext context) {
    return Navigator(
      key: navKey,
      onGenerateRoute: (settings) =>
          MaterialPageRoute(builder: rootBuilder, settings: settings),
    );
  }
}

/// Tab-0 root. Renders Swap for an MWA / Seed Vault account (and not in the UK)
/// or the Wallet dashboard otherwise, watching the providers itself so the tab
/// Navigator's root stays stable when the account switches. Mirrors the shell's
/// `showSwap` logic; [forceSeeker] overrides it for the screenshot harness.
class _WalletOrSwapTab extends StatelessWidget {
  final bool? forceSeeker;

  const _WalletOrSwapTab({this.forceSeeker});

  @override
  Widget build(BuildContext context) {
    final wallet = context.watch<WalletService>();
    final isUk = context.watch<UkComplianceService>().isUk;
    final showSwap =
        (forceSeeker ?? (wallet.currentAccount?.isMwa ?? false)) && !isUk;
    return showSwap
        ? const SwapScreen(initialInputMint: wsolMint)
        : const WalletScreen();
  }
}

/// Browse root. Builds the heavy dApp browser lazily (only after the tab's first
/// visit) and forwards an `active` flag so the webview pauses while another tab
/// is showing. Reads tab changes from [activeTab] because this Navigator root
/// is built once and can't watch the shell's `_currentIndex` directly.
class _BrowserTab extends StatefulWidget {
  final ValueListenable<int> activeTab;

  const _BrowserTab({required this.activeTab});

  @override
  State<_BrowserTab> createState() => _BrowserTabState();
}

class _BrowserTabState extends State<_BrowserTab> {
  late ({bool visited, bool active}) _state;

  @override
  void initState() {
    super.initState();
    _state = browserTabState(
      wasVisited: false,
      activeIndex: widget.activeTab.value,
    );
    widget.activeTab.addListener(_onTab);
  }

  void _onTab() {
    final next = browserTabState(
      wasVisited: _state.visited,
      activeIndex: widget.activeTab.value,
    );
    if (next != _state) setState(() => _state = next);
  }

  @override
  void dispose() {
    widget.activeTab.removeListener(_onTab);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_state.visited) return const SizedBox.shrink();
    return DAppBrowserScreen(active: _state.active);
  }
}
