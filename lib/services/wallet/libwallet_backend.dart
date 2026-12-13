import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:libwallet/libwallet.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../constants/solana_constants.dart';
import '../../utils/wallet_error.dart';
import '../relay_service.dart' show tibaneApi;
import '../solana_common.dart';
import 'account_key_export.dart';
import 'biometric.dart';
import 'backup_bundle.dart';
import 'bitcoin_native_balance.dart';
import 'auto_backup_store.dart';
import 'creation.dart';
import 'migration.dart';
import 'mnemonic_import_failure.dart';
import 'mpc_recovery_checks.dart';
import 'password_rotation.dart';
import 'secure_keystore.dart';
import 'normal_wallet_biometrics.dart';
import 'send_transaction.dart';
import 'token_allowances.dart';
import 'wallet_group_store.dart';
import 'logical_wallet.dart';
import 'wallet_export_format.dart';
import 'web3_request_coordinator.dart';
import 'signing.dart'
    show
        buildManagementReshareCommittee,
        effectiveManagementCreds,
        managementCredsFrom,
        canSignWithoutDeviceShare;
import 'unified_account.dart' show UnifiedAccount, isUsableAccount;
import 'wallet_backend.dart';

/// Minimal token result shape returned by
/// [LibwalletBackend.searchCuratedTokens] — symbol/name/mint/image/
/// decimals, suitable for rendering in a list or passing to a swap selector.
class TokenSearchResult {
  final String mint;
  final String? name;
  final String? symbol;
  final String? imageUrl;
  final int? decimals;
  final bool verified;

  const TokenSearchResult({
    required this.mint,
    this.name,
    this.symbol,
    this.imageUrl,
    this.decimals,
    this.verified = false,
  });
}

/// Outcome of [LibwalletBackend.switchWallet]. The UI branches on this to
/// prompt for a password, route into 2FA recovery, or surface an error.
enum SwitchResult { ok, needsPassword, wrongPassword, needsRecovery, error }

/// Thrown when a `wallets.reshare` ceremony stalls past the fleet timeout. Its
/// [toString] is the bare user-facing [message] (no "Exception:"/"Bad state:"
/// prefix), so callers that format `'<op> failed: $e'` read cleanly.
class ReshareStalledException implements Exception {
  ReshareStalledException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Pure routing decision for a wallet switch — extracted so it can be
/// unit-tested without a libwallet client. See
/// [LibwalletBackend.planWalletSwitch].
enum SwitchPlan { alreadyActive, needsRecovery, needsPassword, proceed }

/// What must happen before the device-transfer SEND side can release a
/// wallet's StoreKey share. See [LibwalletBackend.deviceTransferSendRoute].
enum DeviceTransferSendRoute {
  /// Target isn't the active wallet — switch to it (which also unlocks) first.
  switchFirst,

  /// Target is active but locked — unlock it to load the StoreKey share.
  unlockFirst,

  /// Target is active and unlocked — open the export session now.
  exportDirectly,
}

/// Routing for tapping an account: it may already be current, live on the
/// active wallet (just `setCurrent`), or belong to a different wallet (switch
/// that wallet first). See [LibwalletBackend.accountSwitchRoute].
enum AccountSwitchRoute { alreadyCurrent, sameWallet, crossWallet }

class ImportedWalletAccount {
  final Wallet wallet;
  final Account account;

  const ImportedWalletAccount({required this.wallet, required this.account});
}

class TransactionHistoryPage {
  const TransactionHistoryPage(this.items, this.before, this.hasMore);
  final List<Transaction> items;
  final String? before;
  final bool hasMore;
}

class PrivateKeySecureStorageException implements Exception {
  const PrivateKeySecureStorageException();
}

class PartialBroadcastException implements Exception {
  PartialBroadcastException(this.submitted, this.cause);
  final List<String> submitted;
  final Object cause;
  @override
  String toString() => 'batch_partial_broadcast';
}

class PrivateKeyAccountExistsException implements Exception {
  const PrivateKeyAccountExistsException(this.account);

  final Account account;

  @override
  String toString() => 'private_key_account_exists';
}

class PrivateKeyAddressMismatchException implements Exception {
  const PrivateKeyAddressMismatchException({
    required this.expected,
    required this.actual,
  });

  final String expected;
  final String actual;
}

/// In-app MPC wallet backend. 2-of-3 TSS: device share + remote email share + password.
///
/// Signing uses libwallet 0.3.5's direct `Account:sign*` endpoints with the
/// cached StoreKey + Password shares — no pending-request ceremony.
/// Outcome of [LibwalletBackend.planDefaultAccounts]: which default account
/// types each wallet still needs, and which wallets already have all of theirs.
class DefaultAccountPlan {
  final Map<String, List<String>> toCreate;
  final Set<String> ensured;
  const DefaultAccountPlan({required this.toCreate, required this.ensured});
}

/// Result of [LibwalletBackend.ensureDefaultAccountsForWallets]: the resolved
/// account list plus the wallet ids now known to have all their default
/// accounts (for the caller to persist, so the backfill runs at most once).
class EnsureDefaultsResult {
  final List<Account> accounts;
  final Set<String> ensuredWalletIds;
  const EnsureDefaultsResult({
    required this.accounts,
    required this.ensuredWalletIds,
  });
}

class LibwalletBackend extends ChangeNotifier implements WalletBackend {
  LibwalletBackend({
    LibwalletClient? client,
    NormalWalletBiometrics? normalBiometrics,
    BitcoinNativeBalance? bitcoinNativeBalance,
  }) : _client = client,
       _bitcoinNativeBalance = bitcoinNativeBalance ?? BitcoinNativeBalance(),
       normalWalletBiometrics = normalBiometrics ?? NormalWalletBiometrics();

  final NormalWalletBiometrics normalWalletBiometrics;
  final BitcoinNativeBalance _bitcoinNativeBalance;

  @override
  String get id => 'inapp';

  static const _prefsWalletId = 'libw_wallet_id';
  static const _prefsAccountId = 'libw_account_id';
  static const _prefsAddress = 'libw_address';
  static const _prefsStorePub = 'libw_store_pub';
  static const _prefsStorePriv = 'libw_store_priv';
  static const _prefsStoreKeyId = 'libw_store_kid';
  static const _prefsRemoteKeyId = 'libw_remote_kid';
  static const _prefsPasswordKeyId = 'libw_pass_kid';
  static const _prefsName = 'libw_name';
  static const _prefsNetworkPicked = 'libw_network_picked';
  static const _prefsAtonlineMigrated = 'libw_atonline_migrated_v1';
  // Legacy 'libw_biometric_enabled' pref + its keystore cache were removed in
  // Phase 3b; SecureKeystore.purgeLegacyBiometricPassword clears the orphans.

  final SecureKeystore _keystore = SecureKeystore();
  final Expando<String> _signingContexts = Expando();
  String get signingContext => '$accountId:${currentNetwork?.id}';
  void registerSigningAuthorization(List<SigningKey> keys, String context) {
    if (context != signingContext) throw StateError('wallet_operation_changed');
    _signingContexts[keys] = context;
    final password = managementCredsFrom(keys).password;
    if (password != null) unawaited(upgradePasswordKdfInBackground(password));
  }

  void _checkSigningAuthorization(List<SigningKey> keys) {
    final authorized = _signingContexts[keys];
    if (authorized != null && authorized != signingContext) {
      throw StateError('wallet_operation_changed');
    }
  }

  LibwalletClient? _client;
  bool _infoRegistered = false;
  StreamSubscription<BalancesChangedEvent>? _balanceSub;
  StreamSubscription<LogEvent>? _logSub;

  /// Increments each time libwallet's background poller reports a balance
  /// change. `WalletService` listens and triggers `refreshBalances()`.
  final ValueNotifier<int> balanceTick = ValueNotifier(0);

  String? _publicKey;
  String? _walletName;
  String? _walletId;
  String? _accountId;

  // Key material cached after create / unlock. Cleared on lock().
  String? _storeKeyPriv;
  String? _storeKeyId;
  String? _remoteKeyId;
  String? _passwordKeyId;
  String? _password;

  // Device-transfer receive scratch state. A wallet received from another
  // device lands in libwallet's local store and its StoreKey share is held
  // here until the user enters the wallet password (activateAfterTransfer).
  // Kept SEPARATE from the active-wallet fields above so receiving never
  // clobbers the currently-active wallet (multi-wallet: add, don't replace).
  // Only the bits activate needs are stashed — switchWallet re-derives the
  // rest from client.wallets.get() when the wallet is made active.
  String? _pendingWalletId;
  String? _pendingName;
  String? _pendingPasswordKeyId;
  String? _pendingStoreKeyPriv;
  String? _pendingStoreKeyPub; // the transferred StoreKey's public — keys the
  // biometric entry so an imported wallet gets the same custody as a created one

  bool _connecting = false;
  String? _error;

  @override
  String? get publicKey => _publicKey;

  @override
  String? get walletName => _walletName;

  @override
  bool get isConnected => _publicKey != null;

  @override
  bool get isConnecting => _connecting;

  @override
  String? get error => _error;

  /// True when a wallet exists on this device.
  bool get hasWallet => _walletId != null;

  /// True while a device-transfer has been received but not yet activated
  /// (awaiting the wallet password). Unique to the post-import/pre-activate
  /// window — the active-wallet fields are untouched during this time.
  bool get hasPendingTransfer => _pendingWalletId != null;

  /// Display name of the wallet received via device transfer, if any.
  String? get pendingTransferName => _pendingName;

  /// True when the local SecureKeystore (or its password-encrypted
  /// fallback blob) holds the device-share private. False after a
  /// cross-device backup import, or any time the device share has
  /// gone missing — used by the unlock screen to route between the
  /// normal password prompt and the 2FA recovery flow.
  Future<bool> hasLocalDeviceShare([String? walletId]) async {
    final id = walletId ?? _walletId;
    if (id == null) return false;
    return _keystore.hasDeviceShare(id);
  }

  /// Wallet handle on the libwallet backend; null until a wallet exists.
  String? get walletId => _walletId;

  /// IDs of the three TSS key shares (null until the wallet has been
  /// created and persisted). Exposed so the wallet-details screen can
  /// render each share with its protection mechanism.
  String? get storeKeyId => _storeKeyId;

  String? get remoteKeyId => _remoteKeyId;

  String? get passwordKeyId => _passwordKeyId;

  /// Chain accounts a freshly-created wallet should expose by default.
  ///
  /// The Bitcoin account is a technical backing row for all Bitcoin-family
  /// network contexts. It stays hidden from the user-facing account list.
  @visibleForTesting
  static List<String> defaultAccountTypesForCurve(String curve) {
    switch (curve) {
      case 'ed25519':
        return const ['solana'];
      case 'secp256k1':
        return const ['ethereum', 'bitcoin'];
      default:
        return const [];
    }
  }

  @visibleForTesting
  static List<String> defaultAccountTypesForWallet(
    Wallet wallet, {
    bool accountOnly = false,
  }) {
    if (wallet.curve == 'secp256k1' &&
        (accountOnly ||
            (wallet.keys.length == 1 && !isNormalMnemonicWallet(wallet)))) {
      return const ['ethereum'];
    }
    return defaultAccountTypesForCurve(wallet.curve);
  }

  static String _defaultAccountNameForType(String type) {
    switch (type) {
      case 'solana':
        return 'Solana';
      case 'ethereum':
        return 'Ethereum';
      case 'bitcoin':
        return 'Bitcoin';
      default:
        return type.isEmpty
            ? 'Account'
            : type[0].toUpperCase() + type.substring(1);
    }
  }

  Network? _currentNetwork;
  bool _networkLoading = false;

  /// The libwallet current-network record, fetched lazily on first
  /// [ensureClient] call after a connection.
  Network? get currentNetwork => _currentNetwork;

  /// Refresh [currentNetwork] from libwallet. Notifies listeners on change.
  Future<Network?> refreshCurrentNetwork() async {
    if (_networkLoading) return _currentNetwork;
    _networkLoading = true;
    try {
      final client = await _getClient();
      final net = await client.networks.getCurrent();
      if (_currentNetwork?.id != net.id) {
        _currentNetwork = net;
        notifyListeners();
      } else {
        _currentNetwork = net;
      }
      return net;
    } catch (e) {
      debugPrint('refreshCurrentNetwork failed: $e');
      return _currentNetwork;
    } finally {
      _networkLoading = false;
    }
  }

  /// Set the current network by its libwallet id. Notifies listeners on
  /// success so dependent UI can refresh. Records that the user has made
  /// a deliberate choice so we don't auto-override it later.
  /// All networks libwallet knows about (for the network picker, incl. the
  /// compatible-network prompt on a cross-chain account switch).
  Future<List<Network>> listNetworks() async {
    final client = await _getClient();
    return client.networks.list();
  }

  Future<bool> setCurrentNetwork(String networkId) async {
    try {
      final client = await _getClient();
      await client.networks.setCurrent(networkId);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_prefsNetworkPicked, true);
      await refreshCurrentNetwork();
      final accountId = _accountId;
      if (accountId != null) {
        final account = await client.accounts.get(accountId);
        _publicKey = await _addressForCurrentNetwork(client, account);
        await prefs.setString(_prefsAddress, _publicKey!);
      }
      // Force a balance refresh tick downstream.
      balanceTick.value++;
      notifyListeners();
      return true;
    } catch (e) {
      _error = 'Switch network failed: $e';
      debugPrint(_error);
      notifyListeners();
      return false;
    }
  }

  Future<String> _addressForCurrentNetwork(
    LibwalletClient client,
    Account account,
  ) async {
    final network = _currentNetwork;
    if (account.type != 'bitcoin' || network?.type != NetworkType.bitcoin) {
      return account.address;
    }
    // Account.Address can be Bitcoin-shaped even while Litecoin/BCH/DOGE is
    // selected. Resolve the same explicit network used by the account sidebar.
    final result = await client.accounts.addressFormats(
      account.id,
      network: network!.id,
    );
    if (result.formats.isEmpty) {
      throw StateError('No address available for the selected network');
    }
    final format = result.formats.firstWhere(
      (format) => format.isDefault,
      orElse: () => result.formats.first,
    );
    if (format.address.isEmpty) {
      throw StateError('No address available for the selected network');
    }
    return format.address;
  }

  /// Pick the most reasonable default network for a Tibane install: Solana
  /// mainnet if available, otherwise leave the current selection. Called
  /// once after the first wallet create / restore so a new install lands
  /// on Solana instead of libwallet's default (Ethereum). Skipped after
  /// the user has explicitly picked a network via [setCurrentNetwork].
  Future<void> ensureSolanaDefault({bool force = false}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!force && prefs.getBool(_prefsNetworkPicked) == true) {
        // User has chosen explicitly before — never override.
        await refreshCurrentNetwork();
        return;
      }
      final client = await _getClient();
      final current = await client.networks.getCurrent();
      _currentNetwork = current;
      if (current.type == NetworkType.solana && !current.testNet) {
        if (force) {
          await prefs.remove(_prefsNetworkPicked);
        }
        notifyListeners();
        return;
      }
      final all = await client.networks.list();
      Network? pick;
      for (final n in all) {
        if (n.type == NetworkType.solana && !n.testNet) {
          pick = n;
          break;
        }
      }
      if (pick == null) {
        notifyListeners();
        return;
      }
      await client.networks.setCurrent(pick.id);
      _currentNetwork = pick;
      if (force) {
        await prefs.remove(_prefsNetworkPicked);
      }
      notifyListeners();
    } catch (e) {
      debugPrint('ensureSolanaDefault failed: $e');
    }
  }

  /// Defensive: make sure libwallet's Token table tracks the given mint on
  /// the active Solana network. Returns true when a row was newly added so
  /// the caller can re-fetch the asset list. No-op when the token is
  /// already tracked or the active network isn't Solana mainnet.
  ///
  /// Pass [name]/[symbol]/[decimals] when the caller already has them
  /// cached (swap output, deep-link payload, etc.). When any are missing,
  /// libwallet's on-chain `tokens.discover` probe fills them in. Used to
  /// surface freshly-acquired tokens in the dashboard immediately rather
  /// than waiting on the next Helius DAS auto-discovery cycle.
  Future<bool> ensureTokenTracked({
    required String mint,
    String? name,
    String? symbol,
    int? decimals,
    String? type,
  }) async {
    try {
      final client = await _getClient();
      final net = _currentNetwork ?? await client.networks.getCurrent();
      _currentNetwork = net;
      // Track on mainnet only (Solana SPL + EVM ERC-20).
      if (net.testNet) {
        debugPrint('[track] $mint: skip, testnet network=${net.id}');
        return false;
      }
      final existing = await client.tokens.list();
      final entry = existing
          .where((t) => t.address == mint && t.network == net.id)
          .firstOrNull;
      if (entry != null) {
        if (net.type == NetworkType.solana &&
            _isSolanaTokenType(type) &&
            entry.type != type) {
          await client.tokens.update(entry.id, type: type);
          return true;
        }
        debugPrint('[track] $mint: already in tokens table');
        return false;
      }
      final chainKey = '${net.type.name}.${net.chainId}';

      var resolvedName = name ?? '';
      var resolvedSymbol = symbol ?? '';
      var resolvedDecimals = decimals ?? -1;
      var resolvedType = type ?? (net.type == NetworkType.evm ? 'erc20' : '');
      debugPrint(
        '[track] $mint: incoming name="$resolvedName" symbol="$resolvedSymbol" '
        'decimals=$resolvedDecimals type=$resolvedType net=${net.type.name}',
      );
      // Always discover on non-Solana so we get the authoritative token type
      // (erc20/…) + verify metadata; on Solana only when something's missing.
      if (resolvedSymbol.isEmpty ||
          resolvedDecimals < 0 ||
          resolvedType.isEmpty ||
          net.type != NetworkType.solana) {
        try {
          final d = await client.tokens.discover(
            network: chainKey,
            address: mint,
          );
          debugPrint(
            '[track] $mint: discover → name="${d.name}" symbol="${d.symbol}" '
            'decimals=${d.decimals} type="${d.type}"',
          );
          if (resolvedName.isEmpty) resolvedName = d.name;
          if (resolvedSymbol.isEmpty) resolvedSymbol = d.symbol;
          if (resolvedDecimals < 0) resolvedDecimals = d.decimals;
          if (d.type.isNotEmpty) resolvedType = d.type;
        } catch (e) {
          debugPrint('[track] $mint: discover failed: $e');
        }
      }
      if (resolvedDecimals < 0 ||
          (net.type == NetworkType.solana &&
              !_isSolanaTokenType(resolvedType))) {
        debugPrint('[track] $mint: bail, token metadata unresolved');
        return false;
      }
      await client.tokens.create(
        name: resolvedName.isNotEmpty
            ? resolvedName
            : (resolvedSymbol.isNotEmpty ? resolvedSymbol : mint),
        symbol: resolvedSymbol.isNotEmpty ? resolvedSymbol : 'UNK',
        address: mint,
        decimals: resolvedDecimals,
        // tokens.create wants the network UUID, not the "<type>.<chainId>"
        // string that tokens.discover accepts — passing chainKey here
        // returns "invalid UUID length" 500s.
        network: net.id,
        type: resolvedType,
      );
      debugPrint(
        '[track] $mint: created on network ${net.id} '
        'symbol="$resolvedSymbol" decimals=$resolvedDecimals '
        'type=$resolvedType',
      );
      return true;
    } catch (e) {
      debugPrint('[track] $mint: ensureTokenTracked failed: $e');
      return false;
    }
  }

  static bool _isSolanaTokenType(String? type) =>
      type == 'spl-token' || type == 'spl-token-2022';

  /// Backwards-compatible shim for the hard-coded ChiefPussy path used
  /// during refreshBalances. Same contract as [ensureTokenTracked].
  Future<bool> ensureChiefPussyTracked() => ensureTokenTracked(
    mint: chiefPussyMint,
    name: 'Tibane Thecat',
    symbol: 'ChiefPussy',
    decimals: 6,
  );

  // Coalesces concurrent first-time initializations. Without this, several
  // callers racing through _getClient at startup (refreshBalances,
  // refreshCurrentNetwork, the dApp browser bootstrap, history subscribe, …)
  // each pass the `_client == null` check during the `await` below and each
  // call LibwalletClient.initialize — spawning a *separate* Go engine, each
  // with its own 60 s balance poller that never stops. The orphaned pollers
  // then hammer RPC N× forever. Sharing one in-flight future guarantees a
  // single engine.
  Future<LibwalletClient>? _clientInit;

  final List<void Function(LibwalletClient)> _clientReadyHooks = [];

  /// Run [hook] with the libwallet client as soon as it exists (now, when it
  /// already does). Used to attach event relays — hardware-wallet bridges —
  /// that must be in place before any signing call reaches the device.
  void onClientReady(void Function(LibwalletClient client) hook) {
    final existing = _client;
    if (existing != null) {
      hook(existing);
    } else {
      _clientReadyHooks.add(hook);
    }
  }

  Future<LibwalletClient> _getClient() {
    final existing = _client;
    if (existing != null) return Future.value(existing);
    return _clientInit ??= _initClient();
  }

  Future<LibwalletClient> _initClient() async {
    try {
      final docs = await getApplicationDocumentsDirectory();
      final dir = Directory('${docs.path}/libwallet');
      if (!dir.existsSync()) dir.createSync(recursive: true);

      final client = LibwalletClient.initialize(dir.path);
      await client.info.ping();
      await _registerWalletInfo(client);
      _balanceSub ??= client.balanceChanges.listen((_) {
        balanceTick.value++;
      });
      // On Flutter+iOS the Go runtime's stderr is dropped, so libwallet's
      // internal logs only surface via this stream. Pipe them to
      // debugPrint so backfill / RPC / poller activity is visible when
      // diagnosing "empty tx list" type issues.
      _logSub ??= client.logs.listen((e) {
        debugPrint('[libwallet:${e.level}] ${e.message}');
      });
      _client = client;
      for (final hook in List.of(_clientReadyHooks)) {
        try {
          hook(client);
        } catch (e) {
          debugPrint('libwallet client hook failed: $e');
        }
      }
      _clientReadyHooks.clear();
      return client;
    } catch (e) {
      // Let a later call retry a failed initialization instead of caching
      // the failure for the lifetime of the process.
      _clientInit = null;
      rethrow;
    }
  }

  Future<void> _registerWalletInfo(LibwalletClient client) async {
    if (_infoRegistered) return;
    try {
      await client.info.setWalletInfo(
        clientId: tibaneApi.appId,
        name: 'Tibane',
        logLevel: kDebugMode ? 'debug' : '',
      );
      _infoRegistered = true;
    } catch (e) {
      debugPrint('setWalletInfo failed: $e');
    }
  }

  /// Access the underlying libwallet client, initializing it on first use.
  /// Exposed so components like the in-app browser can subscribe to
  /// `pendingRequests` / `jsEvents` and issue Web3 bridge calls.
  Future<LibwalletClient> ensureClient() => _getClient();

  /// String identifier of the current account (stable across launches);
  /// null before a wallet is created.
  String? get accountId => _accountId;

  @override
  Future<void> tryRestore() async {
    final prefs = await SharedPreferences.getInstance();
    _walletId = prefs.getString(_prefsWalletId);
    _accountId = prefs.getString(_prefsAccountId);
    _publicKey = prefs.getString(_prefsAddress);
    _walletName = prefs.getString(_prefsName) ?? 'In-app wallet';
    _storeKeyId = prefs.getString(_prefsStoreKeyId);
    _remoteKeyId = prefs.getString(_prefsRemoteKeyId);
    _passwordKeyId = prefs.getString(_prefsPasswordKeyId);
    // One-shot, idempotent: move any legacy single-slot device share to the
    // active wallet's per-wallet keys before anything reads it.
    await _keystore.migrateToPerWalletV2(_walletId);
    // The device share never leaves this phone: move fallback copies written
    // by older builds out of SharedPreferences, which phone backups include.
    try {
      await _keystore.moveFallbackCopiesOutOfBackups();
    } catch (e) {
      debugPrint('[keystore] device-only migration deferred: $e');
    }
    // One-shot: purge the removed legacy biometric password-cache (Phase 3b).
    await _keystore.purgeLegacyBiometricPassword();
    if (hasWallet) notifyListeners();
  }

  /// Start the remote-share verification. [identifier] is either an email
  /// address (verification sent via mail) or an international-format phone
  /// number like `+14045551234` (verification sent via SMS); the backend
  /// disambiguates on whether it contains an `@`.
  ///
  /// Returns a session descriptor whose `length` tells you how many digits
  /// the verification code will have.
  Future<RemoteKeySession> startVerification(String identifier) async {
    final client = await _getClient();
    final isEmail = identifier.contains('@');
    final session = await client.remoteKeys.create(
      number: isEmail ? null : identifier,
      email: isEmail ? identifier : null,
    );
    debugPrint('remoteKey verification started: length=${session.length}');
    return session;
  }

  /// Backwards-compatible alias retained while older call sites migrate.
  @Deprecated(
    'use startVerification(identifier) which also handles phone numbers',
  )
  Future<RemoteKeySession> startEmailVerification(String email) =>
      startVerification(email);

  /// Complete the verification step. Returns the `remoteKey` identifier to
  /// pass to [create].
  Future<String> verifyEmailCode({
    required String session,
    required String code,
  }) async {
    final client = await _getClient();
    final validation = await client.remoteKeys.validate(
      session: session,
      code: code,
    );
    return validation.remoteKey;
  }

  /// Create one or two fresh 2-of-3 wallets using a previously-verified
  /// remote key. Pass `['ed25519']` for Solana, `['secp256k1']` for
  /// EVM/Bitcoin, or both for a multi-curve setup driven by libwallet's
  /// `Wallet:multiCreate` (single keygen ceremony, no second 2FA code).
  ///
  /// The active wallet/account set on this backend is the first curve in
  /// the list — `ed25519` is preferred when present so Solana flows light
  /// up immediately. All created wallets are visible in
  /// `client.wallets.list()` regardless.
  Stream<double> create({
    required String name,
    required String password,
    required String remoteKey,
    List<String> curves = const ['ed25519'],
  }) async* {
    if (curves.isEmpty) {
      throw ArgumentError('curves must not be empty');
    }
    if (_connecting || _multichainMnemonicInProgress) {
      throw StateError('wallet_busy');
    }
    final elapsed = Stopwatch()..start();
    var stage = 'initializing';
    void trace(String next) {
      stage = next;
      debugPrint(
        '[mpc-create] stage=$stage elapsed=${elapsed.elapsed.inSeconds}s',
      );
    }

    trace(stage);
    final heartbeat = Timer.periodic(const Duration(seconds: 30), (_) {
      debugPrint(
        '[mpc-create] waiting stage=$stage elapsed=${elapsed.elapsed.inSeconds}s',
      );
    });
    _connecting = true;
    _error = null;
    notifyListeners();

    try {
      final client = await ensureClient();

      // Keep the standard device/password/remote committee on every device.
      // Missing biometrics changes custody, never the number of password shares.
      trace('checking_device_security');
      final mode = creationModeFor(
        hasBiometric: await Biometric.hasBiometric(),
        forceUnsafe: kForceUnsafeCreation,
      );
      if (mode == CreationMode.deviceStorage &&
          !await _keystore.isSecureStorageUsable()) {
        throw StateError('mpc_device_storage_unavailable');
      }
      final storePair = await client.storeKeys.create();
      if (mode == CreationMode.biometric) {
        await Biometric.setSecuredKey(
          storePair.privateKey,
          storePair.publicKey,
        );
      }
      final keys = [
        KeyDescription.storeKey(storePair.publicKey),
        KeyDescription.remoteKey(remoteKey),
        KeyDescription.password(password),
      ];

      trace('generating_${curves.length > 1 ? 'both_curves' : curves.single}');
      final Map<String, Wallet> createdByCurve;
      if (curves.length > 1) {
        Map<String, Wallet>? both;
        await for (final ev in client.wallets.multiCreate(
          name: name,
          keys: keys,
        )) {
          switch (ev) {
            case Progress(:final fraction):
              debugPrint(
                '[mpc-create] native progress=$fraction elapsed=${elapsed.elapsed.inSeconds}s',
              );
              yield fraction;
            case Complete(:final value):
              both = value;
          }
        }
        if (both == null) {
          throw StateError('multiCreate finished without a result');
        }
        createdByCurve = both;
      } else {
        Wallet? single;
        await for (final ev in client.wallets.create(
          name: name,
          curve: curves.first,
          keys: keys,
        )) {
          switch (ev) {
            case Progress(:final fraction):
              yield fraction;
            case Complete(:final value):
              single = value;
          }
        }
        if (single == null) {
          throw StateError('Wallet creation finished without a result');
        }
        createdByCurve = {curves.first: single};
      }

      trace('creating_accounts');
      await WalletGroupStore.associate(createdByCurve.values.map((w) => w.id));
      // Derive default chain accounts per wallet. libwallet 0.5 requires a
      // bitcoin-typed backing account for Bitcoin-family address derivation;
      // the UI still presents those as network contexts, not another account.
      Account? activeAccount;
      Wallet? activeWallet;
      for (final entry in createdByCurve.entries) {
        final w = entry.value;
        // multiCreate yields separate wallets: each needs a local custody
        // record, not just the curve made active at the end.
        await _keystore.writeDeviceShare(
          walletId: w.id,
          value: storePair.privateKey,
          password: password,
          osKeystoreCopy: mode == CreationMode.deviceStorage,
        );
        await verifyMpcLocalShares(
          client: client,
          wallet: w,
          devicePrivate: storePair.privateKey,
          password: password,
        );
        final types = defaultAccountTypesForCurve(entry.key);
        final createdAccounts = <Account>[];
        for (final type in types) {
          Account acct;
          try {
            acct = await _createDefaultAccount(
              client,
              wallet: w,
              type: type,
              existing: createdAccounts,
            );
          } catch (e) {
            rethrow;
          }
          createdAccounts.add(acct);
          if (type == 'solana' || activeAccount == null) {
            activeWallet = w;
            activeAccount = acct;
          }
        }
      }

      // accounts.create() makes each newly-created row current. Restore the
      // user-facing default after creating hidden backing rows.
      final wallet = activeWallet!;
      final account = activeAccount!;
      await client.accounts.setCurrent(account.id);
      final walletKeyIds = _extractKeyIdsByType(wallet);
      _walletId = wallet.id;
      _accountId = account.id;
      _publicKey = account.address;
      _walletName = name;
      _storeKeyPriv = storePair.privateKey;
      _storeKeyId = walletKeyIds['StoreKey'];
      _remoteKeyId = walletKeyIds['RemoteKey'];
      _passwordKeyId = walletKeyIds['Password'];
      _password = password;

      trace('saving_wallet');
      await _persist(
        storeKeyPublic: storePair.publicKey,
        osKeystoreCopy: mode == CreationMode.deviceStorage,
      );
      trace('selecting_network');
      await ensureSolanaDefault(force: true);
      trace('complete');
      notifyListeners();
    } catch (e) {
      debugPrint(
        '[mpc-create] failed stage=$stage elapsed=${elapsed.elapsed.inSeconds}s type=${e.runtimeType}',
      );
      _error = 'Wallet creation failed: $e';
      debugPrint(_error);
      rethrow;
    } finally {
      heartbeat.cancel();
      elapsed.stop();
      _connecting = false;
      notifyListeners();
    }
  }

  // ------------------------------------------------------------------
  // Biometric migration of existing wallets (Atonline-parity Phase 3 / D7).
  // Moves each StoreKey private from the no-auth keystore to biometric_storage,
  // verify-before-delete, KEEPING the password blob (D8). Idempotent.
  // ------------------------------------------------------------------

  /// Whether the eager one-time biometric-migration screen should be shown:
  /// the device can custody behind biometric, the one-shot flag isn't set, and
  /// at least one StoreKey wallet still has a no-auth keystore copy.
  Future<bool> needsBiometricMigration() async {
    final prefs = await SharedPreferences.getInstance();
    final alreadyMigrated = prefs.getBool(_prefsAtonlineMigrated) == true;
    final biometric = await Biometric.hasBiometric();
    if (alreadyMigrated || !biometric) return false;
    var hasWalletToMigrate = false;
    try {
      final client = await _getClient();
      for (final w in await client.wallets.list()) {
        final action = migrationActionForWallet(
          hasStoreKey: w.keys.any((k) => k.type == 'StoreKey'),
          hasNoAuthCopy: await _keystore.hasNoAuthKeystoreCopy(w.id),
        );
        if (action == MigrationAction.migrate) {
          hasWalletToMigrate = true;
          break;
        }
      }
    } catch (e) {
      debugPrint('needsBiometricMigration: $e');
      return false;
    }
    return shouldMigrate(
      alreadyMigrated: alreadyMigrated,
      hasWalletToMigrate: hasWalletToMigrate,
      biometricAvailable: biometric,
    );
  }

  /// Migrate every in-app wallet's StoreKey private from the no-auth keystore
  /// to biometric storage — verify-before-delete, keeping the password blob
  /// (D8). Per-wallet idempotent (a migrated wallet has no no-auth copy left).
  /// Sets the one-shot flag only when EVERY wallet is handled without failure;
  /// any failure leaves the old copy in place to retry. Returns true on full
  /// success.
  Future<bool> migrateToBiometricV1() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(_prefsAtonlineMigrated) == true) return true;
    if (!await Biometric.hasBiometric()) return false;
    final client = await _getClient();
    var allOk = true;
    for (final w in await client.wallets.list()) {
      final storeKeys = w.keys.where((k) => k.type == 'StoreKey');
      final storeKey = storeKeys.isEmpty ? null : storeKeys.first;
      final action = migrationActionForWallet(
        hasStoreKey: storeKey != null,
        hasNoAuthCopy: await _keystore.hasNoAuthKeystoreCopy(w.id),
      );
      if (action == MigrationAction.skip) continue;
      try {
        // 1. Read the no-auth share (no password needed).
        final priv = await _keystore.readDeviceShare(
          walletId: w.id,
          password: null,
        );
        if (priv == null) {
          allOk = false; // raced away since the probe — retry next launch
          continue;
        }
        // 2. Enroll behind biometric (prompt) + 3. verify-read (prompt).
        await Biometric.setSecuredKey(priv, storeKey!.key);
        final back = await Biometric.askSecuredKey(storeKey.key);
        if (back != priv) {
          allOk = false; // verify failed — keep the no-auth copy
          continue;
        }
        // 4. Verified — drop the no-auth copy, KEEP the blob (D8).
        await _keystore.deleteNoAuthKeystoreCopy(w.id);
      } catch (e) {
        debugPrint('migrateToBiometricV1(${w.id}): $e');
        allOk = false; // biometric cancel / error — retry next launch
      }
    }
    if (allOk) await prefs.setBool(_prefsAtonlineMigrated, true);
    notifyListeners();
    return allOk;
  }

  bool _mnemonicImportInProgress = false;
  bool _multichainMnemonicInProgress = false;

  /// Generate only in the native library; never persist or log recovery words.
  Future<String> generateRecoveryPhrase({int words = 12}) async {
    final client = await ensureClient();
    final phrase = await client.wallets
        .generateMnemonic(words: words)
        .timeout(const Duration(seconds: 30));
    if (phrase.trim().split(RegExp(r'\s+')).length != words ||
        !await client.wallets.validateMnemonic(phrase)) {
      throw StateError('Invalid generated recovery phrase');
    }
    return phrase;
  }

  /// Keep imported recovery phrases as single-key wallets. The password
  /// encrypts their local secret; no remote share or MPC ceremony is created.
  Future<Wallet> importMnemonicWallet({
    required String mnemonic,
    required String passphrase,
    required String curve,
    required String name,
    required String password,
  }) {
    if (_multichainMnemonicInProgress) throw StateError('wallet_busy');
    return _importSingleMnemonicWallet(
      mnemonic: mnemonic,
      passphrase: passphrase,
      curve: curve,
      name: name,
      password: password,
    );
  }

  /// Both curves share the same recovery words, never an MPC committee.
  Future<LogicalWallet> importMultichainMnemonicWallet({
    required String mnemonic,
    String passphrase = '',
    required String name,
    required String password,
  }) async {
    if (_multichainMnemonicInProgress ||
        _mnemonicImportInProgress ||
        _connecting ||
        _privateKeyImportInProgress) {
      throw StateError('wallet_busy');
    }
    _multichainMnemonicInProgress = true;
    final context = signingContext;
    final owned = <Wallet>[];
    var stage = MnemonicImportStage.prepare;
    MnemonicImportNetwork? network;
    try {
      final client = await ensureClient();
      try {
        for (final curve in ['ed25519', 'secp256k1']) {
          if (context != signingContext) {
            throw StateError('wallet_operation_changed');
          }
          await _importSingleMnemonicWallet(
            mnemonic: mnemonic,
            passphrase: passphrase,
            curve: curve,
            name: name,
            password: password,
            onCreated: owned.add,
            onStep: (step, accountNetwork) {
              stage = step;
              network =
                  accountNetwork ??
                  (curve == 'ed25519'
                      ? MnemonicImportNetwork.solana
                      : MnemonicImportNetwork.ethereumBitcoin);
            },
            notify: false,
          );
        }
        if (context != signingContext) {
          throw StateError('wallet_operation_changed');
        }
        stage = MnemonicImportStage.groupWallets;
        network = null;
        await WalletGroupStore.associate(owned.map((wallet) => wallet.id));
        return LogicalWallet(owned);
      } catch (_) {
        var incomplete = false;
        // Every id comes directly from our own import, never from a global diff.
        for (final wallet in owned.reversed) {
          try {
            final accounts = (await client.accounts.list()).where(
              (account) => account.wallet == wallet.id,
            );
            for (final account in accounts) {
              await client.accounts.delete(account.id);
            }
            await client.wallets.get(wallet.id);
            await client.wallets.delete(wallet.id);
          } on LibwalletException catch (error) {
            if (error.code != '404') incomplete = true;
          } catch (_) {
            incomplete = true;
          }
        }
        try {
          await WalletGroupStore.forget(owned.map((wallet) => wallet.id));
        } catch (_) {
          incomplete = true;
        }
        if (incomplete) throw StateError('mnemonic_rollback_incomplete');
        rethrow;
      }
    } on PrivateKeyAccountExistsException {
      rethrow;
    } catch (error) {
      throw MnemonicImportFailure.from(error, stage: stage, network: network);
    } finally {
      _multichainMnemonicInProgress = false;
      notifyListeners();
    }
  }

  Future<Wallet> _importSingleMnemonicWallet({
    required String mnemonic,
    required String passphrase,
    required String curve,
    required String name,
    required String password,
    void Function(Wallet)? onCreated,
    void Function(MnemonicImportStage, MnemonicImportNetwork?)? onStep,
    bool notify = true,
  }) async {
    if (_mnemonicImportInProgress) {
      throw StateError('wallet_busy');
    }
    final types = switch (curve) {
      'ed25519' => const ['solana'],
      'secp256k1' => const ['ethereum', 'bitcoin'],
      _ => throw ArgumentError.value(curve, 'curve'),
    };
    final sourceContext = signingContext;
    onStep?.call(MnemonicImportStage.prepare, null);
    final client = await ensureClient();
    Wallet? imported;
    final createdAccounts = <Account>[];
    var complete = false;
    Account? previousAccount;
    final existing = {for (final w in await client.wallets.list()) w.id: w};
    if (_mnemonicImportInProgress) throw StateError('wallet_busy');
    if (sourceContext != signingContext) {
      throw StateError('wallet_operation_changed');
    }
    _mnemonicImportInProgress = true;
    try {
      try {
        previousAccount = await client.accounts.getCurrent();
      } on LibwalletException catch (error) {
        if (error.code != '404') rethrow;
      }
      final existingAccounts = (await client.accounts.list())
          .where(
            (account) => isUsableAccount(account, existing[account.wallet]),
          )
          .toList();
      final unlock = [KeyDescription.password(password)];
      onStep?.call(MnemonicImportStage.saveWallet, null);
      imported = await client.wallets.importMnemonic(
        mnemonic: mnemonic,
        passphrase: passphrase,
        curve: curve,
        name: name,
        keys: unlock,
      );
      if (existing.containsKey(imported.id)) {
        throw StateError('Mnemonic import returned an existing wallet');
      }
      onCreated?.call(imported);
      if (imported.protocol != 'mnemonic' ||
          imported.threshold != 0 ||
          imported.keys.length != 1 ||
          !imported.keys.single.isPassword) {
        throw StateError('Unexpected mnemonic wallet model');
      }
      for (final type in types) {
        onStep?.call(MnemonicImportStage.createAccount, switch (type) {
          'solana' => MnemonicImportNetwork.solana,
          'ethereum' => MnemonicImportNetwork.ethereum,
          _ => MnemonicImportNetwork.bitcoin,
        });
        final account = await client.accounts.create(
          wallet: imported.id,
          name: _defaultAccountNameForType(type),
          type: type,
          index: 0,
          keys: unlock.map((key) => key.toJson()).toList(),
        );
        if (account.wallet != imported.id ||
            account.type != type ||
            account.index != 0 ||
            account.path.isEmpty ||
            !isUsableAccount(account, imported)) {
          throw StateError('Invalid imported mnemonic account');
        }
        createdAccounts.add(account);
        final duplicate = existingAccounts
            .where(
              (other) =>
                  other.type == type &&
                  (type == 'ethereum'
                      ? other.address.toLowerCase() ==
                            account.address.toLowerCase()
                      : other.address == account.address),
            )
            .firstOrNull;
        if (duplicate != null) {
          throw PrivateKeyAccountExistsException(duplicate);
        }
      }
      if (sourceContext != signingContext) {
        throw StateError('wallet_operation_changed');
      }
      if (previousAccount != null) {
        onStep?.call(MnemonicImportStage.restoreSelection, null);
        await client.accounts.setCurrent(previousAccount.id);
        previousAccount = null;
      }
      complete = true;
      return imported;
    } finally {
      try {
        if (!complete &&
            imported != null &&
            !existing.containsKey(imported.id)) {
          for (final account in createdAccounts) {
            final current = await client.accounts.get(account.id);
            if (current.wallet != imported.id) {
              throw StateError('mnemonic_import_cleanup_failed');
            }
            await client.accounts.delete(account.id);
          }
          await client.wallets.delete(imported.id);
        }
      } finally {
        _mnemonicImportInProgress = false;
        if (previousAccount != null && sourceContext == signingContext) {
          await client.accounts.setCurrent(previousAccount.id);
        }
        if (notify) notifyListeners();
      }
    }
  }

  bool _privateKeyImportInProgress = false;

  /// Import a raw private key as a device-protected 1-of-1 wallet.
  ///
  /// This deliberately does not create a Password/RemoteKey committee. The
  /// imported share is wrapped by a StoreKey whose private half lives only in
  /// the platform's secure storage. It remains a single-key account.
  Future<ImportedWalletAccount> importPrivateKey({
    required String privateKey,
    required String curve,
    required String accountType,
    required String walletName,
    required String accountName,
    String? expectedAddress,
    String? format,
  }) async {
    if (_privateKeyImportInProgress || _multichainMnemonicInProgress) {
      throw StateError('private_key_import_in_progress');
    }
    _privateKeyImportInProgress = true;
    try {
      return await _importUniquePrivateKey(
        privateKey: privateKey,
        curve: curve,
        accountType: accountType,
        walletName: walletName,
        accountName: accountName,
        expectedAddress: expectedAddress,
        format: format,
      );
    } finally {
      _privateKeyImportInProgress = false;
    }
  }

  Future<ImportedWalletAccount> _importUniquePrivateKey({
    required String privateKey,
    required String curve,
    required String accountType,
    required String walletName,
    required String accountName,
    String? expectedAddress,
    String? format,
  }) async {
    final client = await ensureClient();
    final existingWallets = {
      for (final wallet in await client.wallets.list()) wallet.id: wallet,
    };
    final existingAccounts = (await client.accounts.list())
        .where((a) => isUsableAccount(a, existingWallets[a.wallet]))
        .toList();
    bool sameAddress(Account account, String address) =>
        account.type == accountType &&
        (accountType == 'ethereum'
            ? account.address.toLowerCase() == address.toLowerCase()
            : account.address == address);
    if (expectedAddress != null) {
      final existing = existingAccounts
          .where((a) => sameAddress(a, expectedAddress))
          .firstOrNull;
      if (existing != null) throw PrivateKeyAccountExistsException(existing);
    }
    final existingWalletIds = existingWallets.keys.toSet();
    Account? previousAccount;
    try {
      previousAccount = await client.accounts.getCurrent();
    } on LibwalletException catch (error) {
      if (error.code != '404') rethrow;
    }
    final previousNetworkId = currentNetwork?.id;
    Wallet? imported;
    Account? createdAccount;
    var wroteShare = false;
    try {
      final storePair = await client.storeKeys.create();
      imported = await client.wallets.importPrivateKey(
        privateKey: privateKey,
        curve: curve,
        name: walletName,
        keys: [KeyDescription.storeKey(storePair.publicKey)],
        format: format,
      );
      // Compare SDK-derived public keys before creating an account or storing
      // its share. This also handles differently encoded Ethereum inputs.
      final existing = existingAccounts
          .where(
            (account) =>
                account.type == accountType &&
                imported!.pubkey.isNotEmpty &&
                account.pubkey == imported.pubkey,
          )
          .firstOrNull;
      if (existing != null) throw PrivateKeyAccountExistsException(existing);
      // A future SDK may deduplicate internally. Never mutate/delete a wallet
      // that was already present before this attempt.
      if (existingWalletIds.contains(imported.id)) {
        throw StateError('private_key_import_reused_wallet');
      }
      final account = await client.accounts.create(
        name: accountName,
        wallet: imported.id,
        type: accountType,
        index: 0,
      );
      if (account.wallet != imported.id) {
        throw StateError('private_key_import_account_ownership_changed');
      }
      createdAccount = account;
      if (expectedAddress != null && account.address != expectedAddress) {
        throw PrivateKeyAddressMismatchException(
          expected: expectedAddress,
          actual: account.address,
        );
      }
      final currentWallets = {
        for (final wallet in await client.wallets.list()) wallet.id: wallet,
      };
      final duplicate = (await client.accounts.list())
          .where(
            (other) =>
                other.id != account.id &&
                isUsableAccount(other, currentWallets[other.wallet]) &&
                sameAddress(other, account.address),
          )
          .firstOrNull;
      if (duplicate != null) throw PrivateKeyAccountExistsException(duplicate);
      await client.accounts.setCurrent(account.id);

      final keyIds = _extractKeyIdsByType(imported);
      wroteShare = true;
      await _keystore.writeDeviceShareWithoutPassword(
        walletId: imported.id,
        value: storePair.privateKey,
      );
      _walletId = imported.id;
      _accountId = account.id;
      _publicKey = account.address;
      _walletName = walletName;
      _storeKeyPriv = null;
      _storeKeyId = keyIds['StoreKey'];
      _remoteKeyId = null;
      _passwordKeyId = null;
      _password = null;
      await _persist(storeKeyPublic: storePair.publicKey);
      if (accountType == 'solana') {
        await ensureSolanaDefault(force: true);
      }
      notifyListeners();
      return ImportedWalletAccount(wallet: imported, account: account);
    } catch (error) {
      if (imported != null && !existingWalletIds.contains(imported.id)) {
        try {
          // Wallet deletion does not reliably remove its account rows. Delete
          // only the row created by this attempt, with ownership rechecked.
          if (createdAccount != null) {
            final current = await client.accounts.get(createdAccount.id);
            if (current.wallet != imported.id) {
              throw StateError('private_key_import_account_ownership_changed');
            }
            await client.accounts.delete(createdAccount.id);
          }
          await client.wallets.delete(imported.id);
        } catch (cleanupError) {
          debugPrint('importPrivateKey cleanup failed: $cleanupError');
          throw StateError('private_key_import_cleanup_failed');
        }
        if (wroteShare) {
          try {
            await _keystore.deleteDeviceShare(imported.id);
          } catch (_) {}
        }
      }
      if (imported != null && previousAccount != null) {
        if (previousNetworkId != null) {
          await client.networks.setCurrent(previousNetworkId);
        }
        await client.accounts.setCurrent(previousAccount.id);
      }
      if (error is StateError &&
          (error.message == 'Secure device storage is unavailable' ||
              error.message == 'Could not verify secure device storage')) {
        throw const PrivateKeySecureStorageException();
      }
      rethrow;
    }
  }

  /// Reveal just the selected seed account's key through the native library.
  /// Never exports the mnemonic or changes the active wallet or account.
  Future<AccountPrivateKey> exportSeedAccountPrivateKey({
    required UnifiedAccount selected,
    required String password,
  }) async {
    final id = selected.accountId;
    if (id == null || password.isEmpty) {
      throw StateError('private_key_export_unavailable');
    }
    final client = await ensureClient();
    final account = await client.accounts.get(id);
    final wallet = await client.wallets.get(account.wallet);
    if (accountKeyExportKind(selected, account, wallet) !=
        AccountKeyExportKind.seed) {
      throw StateError('private_key_export_unavailable');
    }
    final key = wallet.keys.single;
    final exported = await client.accounts.exportPrivateKey(
      id,
      keys: [KeyDescription(type: key.type, id: key.id, key: password)],
    );
    if (exported.curve != wallet.curve ||
        exported.format != (account.type == 'solana' ? 'keypair' : 'hex') ||
        exported.privateKey.isEmpty ||
        exported.path != account.path ||
        !sameAccountKeyAddress(
          selected.chain,
          exported.address,
          account.address,
        )) {
      throw StateError('private_key_export_unavailable');
    }
    final current = await client.wallets.get(wallet.id);
    final currentAccount = await client.accounts.get(id);
    if (accountKeyExportKind(selected, currentAccount, current) !=
            AccountKeyExportKind.seed ||
        current.pubkey != wallet.pubkey ||
        current.gen != wallet.gen ||
        current.keys.single.id != key.id ||
        current.keys.single.key != key.key ||
        currentAccount.path != account.path ||
        currentAccount.pubkey != account.pubkey) {
      throw StateError('private_key_export_unavailable');
    }
    // After the identity checks above: a re-seal changes the share's `key`.
    unawaited(upgradePasswordKdfInBackground(password, forWalletId: wallet.id));
    return exported;
  }

  /// Reveal only the selected imported root key; never changes active state.
  Future<WalletSecret> exportImportedPrivateKey({
    required String accountId,
    required List<KeyDescription> keys,
  }) async {
    final client = await ensureClient();
    final account = await client.accounts.get(accountId);
    final wallet = await client.wallets.get(account.wallet);
    if (wallet.threshold != 0 ||
        wallet.keys.length != 1 ||
        wallet.pubkey.isEmpty ||
        account.index != 0 ||
        account.pubkey != wallet.pubkey ||
        keys.length != 1 ||
        keys.single.id != wallet.keys.single.id) {
      throw StateError('private_key_export_unavailable');
    }
    final secret = await client.wallets.exportSecret(wallet.id, keys: keys);
    if (secret.type != 'privateKey' ||
        secret.curve != wallet.curve ||
        !{'keypair', 'scalar', 'hex'}.contains(secret.format) ||
        secret.privateKey == null ||
        secret.privateKey!.isEmpty) {
      throw StateError('private_key_export_unavailable');
    }
    final current = await client.wallets.get(wallet.id);
    final currentAccount = await client.accounts.get(accountId);
    if (current.threshold != 0 ||
        current.keys.length != 1 ||
        current.pubkey != wallet.pubkey ||
        current.keys.single.id != wallet.keys.single.id ||
        currentAccount.wallet != wallet.id ||
        currentAccount.pubkey != current.pubkey ||
        currentAccount.address != account.address) {
      throw StateError('private_key_export_unavailable');
    }
    return secret;
  }

  /// Reveal the phrase only for the explicitly selected ordinary seed wallet.
  /// No active-wallet mutation, logging or plaintext persistence is allowed.
  Future<WalletSecret> exportRecoveryPhrase({
    required String walletId,
    required String password,
  }) async {
    final client = await ensureClient();
    final wallet = await client.wallets.get(walletId);
    if (WalletExportPolicy.formatFor(
          wallet,
          backupImports: await WalletExportPolicy.backupImports(),
        ) !=
        WalletExportFormat.recoveryPhrase) {
      throw StateError('recovery_phrase_export_unavailable');
    }
    await _verifyWalletPassword(client, wallet: wallet, password: password);
    final secret = await client.wallets.exportSecret(
      wallet.id,
      keys: [
        KeyDescription(
          type: 'Password',
          key: password,
          id: wallet.keys.single.id,
        ),
      ],
    );
    final phrase = secret.mnemonic;
    final wordCount = phrase?.trim().split(RegExp(r'\s+')).length;
    if (!secret.isMnemonic ||
        secret.curve != wallet.curve ||
        phrase == null ||
        !const {12, 15, 18, 21, 24}.contains(wordCount)) {
      throw StateError('recovery_phrase_export_unavailable');
    }
    final current = await client.wallets.get(walletId);
    if (!isNormalMnemonicWallet(current) ||
        current.pubkey != wallet.pubkey ||
        current.gen != wallet.gen ||
        current.keys.single.id != wallet.keys.single.id ||
        current.keys.single.key != wallet.keys.single.key ||
        (await WalletExportPolicy.backupImports()).contains(walletId)) {
      throw StateError('recovery_phrase_export_unavailable');
    }
    return secret;
  }

  /// A logical seed wallet has one phrase; verify every member before revealing it.
  Future<WalletSecret> exportRecoveryPhraseGroup({
    required Set<String> walletIds,
    required String password,
  }) async {
    if (walletIds.isEmpty) {
      throw StateError('recovery_phrase_export_unavailable');
    }
    if (walletIds.length == 1) {
      return exportRecoveryPhrase(
        walletId: walletIds.single,
        password: password,
      );
    }
    final groups = await WalletGroupStore.read();
    final group = groups[walletIds.first];
    if (group == null || walletIds.any((id) => groups[id] != group)) {
      throw StateError('recovery_phrase_export_unavailable');
    }
    WalletSecret? result;
    for (final id in walletIds) {
      final secret = await exportRecoveryPhrase(
        walletId: id,
        password: password,
      );
      if (result != null &&
          (secret.mnemonic != result.mnemonic ||
              (secret.passphrase ?? '') != (result.passphrase ?? ''))) {
        throw StateError('recovery_phrase_export_unavailable');
      }
      result = secret;
    }
    return result!;
  }

  /// Reshare the active wallet replacing the Password share with a new secret.
  /// Verifies [oldPassword] first, then reshares authorizing with the two
  /// shares this device holds — StoreKey (device-share secret) + Password (T+1
  /// for a 1-of-3 wallet). The device-share SECRET is unchanged; only the
  /// Password share (and the blob it's encrypted under) rotates. On success,
  /// re-persists the device share under the new password and re-reads the
  /// (regenerated) share ids.
  ///
  /// **2FA is required.** A reshare re-splits the wallet secret, so the
  /// RemoteKey share must be re-pushed to the fleet under a *fresh, active*
  /// RemoteKey session. The caller runs [startRemoteKeyReshare] first (which
  /// sends the SMS/email code), then passes that [sessionToken] + the user's
  /// [code] here; we validate them into the fresh RemoteKey resource used for
  /// the NEW committee.
  ///
  /// [storeKeyPriv] (6D): an optional per-op device-share secret (from the
  /// management-auth sheet). When absent the secret is resolved from the cached
  /// session, or read straight from the keystore using [oldPassword] (the D8
  /// fallback blob; biometric / no-auth copies need no password) — so this is
  /// self-sufficient without a prior unlock. Requires a StoreKey wallet
  /// (guarded above); returns a recovery error if the device share is absent.
  Future<List<PasswordRotationItem>> _passwordRotationPlans(
    String oldPassword,
    String newPassword, {
    String? storeKeyPriv,
  }) async {
    final id = walletId;
    if (id == null) throw StateError('No in-app wallet');
    final client = await ensureClient();
    final groups = await WalletGroupStore.read();
    final group = groups[id];
    final targets = (await client.wallets.list())
        .where((w) => w.id == id || (group != null && groups[w.id] == group))
        .toList();
    if (targets.isEmpty) throw StateError('No wallet selected');
    return preparePasswordRotation(
      wallets: targets,
      oldPassword: oldPassword,
      newPassword: newPassword,
      passwordMatches: (wallet, password) async {
        try {
          await _verifyWalletPassword(
            client,
            wallet: wallet,
            password: password,
          );
          return true;
        } on StateError {
          return false;
        }
      },
      readStoreSecret: (wallet, key, password) async =>
          (wallet.id == id ? storeKeyPriv : null) ??
          await readStoreKeyPrivateForWallet(
            wallet.id,
            key,
            password: password,
          ),
    );
  }

  Future<bool> hasPendingPasswordRotation() async {
    final group = await _activeBackupGroupId();
    final prefs = await SharedPreferences.getInstance();
    return group != null &&
        prefs.containsKey('libw_password_rotation_pending_$group');
  }

  /// Change the password of the active wallet group (both wallets of a
  /// multiCreate pair). Every wallet is reshared onto the new password one
  /// after the other, each on its OWN fresh RemoteKey session: before each
  /// wallet's reshare a code is sent and [requestCode] is asked for it
  /// (`step` of `steps`; return null to cancel). libwallet's signing fleet
  /// keeps one ceremony per session, so a session can't serve two reshares
  /// (docs/key-handling.md). An interrupted change resumes from the journal:
  /// wallets already on the new password are skipped.
  Future<bool> changePassword({
    required String oldPassword,
    required String newPassword,
    required Future<String?> Function(
      RemoteKeySession session,
      int step,
      int steps,
    )
    requestCode,
    String? storeKeyPriv,
  }) async {
    _error = null;
    try {
      if (newPassword.length < 8) {
        throw StateError('New password must be at least 8 characters');
      }
      final client = await ensureClient();
      final plans = await _passwordRotationPlans(
        oldPassword,
        newPassword,
        storeKeyPriv: storeKeyPriv,
      );
      final steps = plans
          .where(
            (p) => !p.alreadyUpdated && p.wallet.keys.any((k) => k.isRemoteKey),
          )
          .length;
      var step = 0;
      final group = await _activeBackupGroupId();
      final prefs = await SharedPreferences.getInstance();
      final journalKey = 'libw_password_rotation_pending_$group';
      await executePasswordRotation(
        plans: plans,
        newPassword: newPassword,
        remoteKeyFor: (plan) async {
          step++;
          final remoteKey = plan.wallet.keys.firstWhere((k) => k.isRemoteKey);
          final session = await _fleetCall(
            'remoteKeys.reshare(password ${plan.wallet.curve})',
            client.remoteKeys.reshare(key: remoteKey.key),
          );
          final code = await requestCode(session, step, steps);
          if (code == null || code.trim().isEmpty) {
            throw StateError('verification_cancelled');
          }
          final validation = await _fleetCall(
            'remoteKeys.validate(password ${plan.wallet.curve})',
            client.remoteKeys.validate(
              session: session.session,
              code: code.trim(),
            ),
          );
          if (validation.remoteKey.isEmpty) {
            throw StateError('2FA validation returned no remote key');
          }
          return validation.remoteKey;
        },
        journal: (remaining) async {
          final ok = remaining.isEmpty
              ? await prefs.remove(journalKey)
              : await prefs.setStringList(journalKey, remaining.toList());
          if (!ok) {
            throw StateError('Could not persist password update progress');
          }
        },
        reshare: (plan, newKeys) => _runReshare(
          client.wallets.reshare(
            plan.wallet.id,
            oldKeys: plan.oldKeys,
            newKeys: newKeys,
          ),
        ),
        persist: (wallet, secret) async {
          if (secret != null) {
            await _keystore.writeDeviceShare(
              walletId: wallet.id,
              value: secret,
              password: newPassword,
              osKeystoreCopy: false,
            );
            final verified = await _keystore.readDeviceShare(
              walletId: wallet.id,
              password: newPassword,
            );
            if (verified != secret) {
              throw StateError('Could not verify updated device share');
            }
          }
          // New Password shares are sealed with the current KDF.
          _kdfChecked.add(wallet.id);
          if (_walletId == wallet.id) {
            final ids = _extractKeyIdsByType(wallet);
            _passwordKeyId = ids['Password'];
            _storeKeyId = ids['StoreKey'];
            _remoteKeyId = ids['RemoteKey'];
            _password = newPassword;
            _storeKeyPriv = secret;
            await _persistActivePointer();
          }
        },
      );
      _error = null;
      notifyListeners();
      // Every share changed: backups made before this can't restore the
      // wallet any more.
      unawaited(_maybeAutoBackup(password: newPassword));
      return true;
    } catch (error) {
      _error = 'Change password failed: $error';
      if (error is PasswordRotationIncomplete) {
        debugPrint('Password update interrupted: ${error.cause}');
      }
      notifyListeners();
      return false;
    }
  }

  /// Start a remote-key reshare for the wallet's 2FA share. Returns the
  /// session descriptor so the UI can prompt for the code; complete by
  /// calling [completeRemoteKeyReshare] with the user-typed digits.
  Future<RemoteKeySession?> startRemoteKeyReshare({String? password}) async {
    final targetId = walletId;
    if (targetId == null) {
      _error = 'No in-app wallet';
      notifyListeners();
      return null;
    }
    _error = null;
    try {
      final client = await ensureClient();
      final wallet = await client.wallets.get(targetId);
      if (password != null) {
        await _verifyWalletPassword(client, wallet: wallet, password: password);
      }
      // RemoteKey:reshare expects the RemoteKey resource identifier
      // (`crws-…:crwsv-…`), which lives in the WalletKey's `key` field —
      // NOT the wallet-key id (`wkey-…`). The two are distinct: id
      // identifies the share within this wallet; key is the
      // server-side handle for the RemoteKey resource.
      WalletKey? remoteKey;
      for (final k in wallet.keys) {
        if (k.type == 'RemoteKey') {
          remoteKey = k;
          break;
        }
      }
      if (remoteKey == null || remoteKey.key.isEmpty) {
        _error = 'No remote key configured on this wallet';
        notifyListeners();
        return null;
      }
      // As of libwallet 0.4.41 reshare takes no curve — the backend
      // derives it from the remote key record, removing the foot-gun
      // where a host-side defaulted wallet.curve mis-routed the
      // ceremony into the wrong curve/protocol.
      return await _fleetCall(
        'remoteKeys.reshare(sendCode)',
        client.remoteKeys.reshare(key: remoteKey.key),
      );
    } catch (e) {
      _error = 'Reshare failed to start: $e';
      debugPrint(_error);
      notifyListeners();
      return null;
    }
  }

  /// Change the recovery contact for the active MPC wallet group, one
  /// RemoteKey session per technical wallet. Returns the wallets whose
  /// previous backups must be replaced, including after a partial change.
  Future<({Set<String> changed, Set<String> backupIds, bool backupReady})>
  changeRecoveryContact({
    required String identifier,
    required String password,
    required String devicePrivate,
    required String expectedWalletId,
    required Future<String?> Function(RemoteKeySession, int, int) requestCode,
    Future<bool> Function()? confirmActiveOnly,
  }) async {
    final changed = <String>{};
    final backupIds = <String>{};
    var verified = 0;
    _error = null;
    void checkSelection() {
      if (_walletId != expectedWalletId) {
        throw StateError('wallet_operation_changed');
      }
    }

    try {
      checkSelection();
      final email = identifier.contains('@');
      if (identifier.length > 254 ||
          !(email
              ? RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(identifier)
              : RegExp(r'^\+[1-9][0-9]{6,14}$').hasMatch(identifier))) {
        throw StateError('Invalid recovery contact');
      }
      final client = await ensureClient();
      final groups = await WalletGroupStore.read();
      final group = groups[expectedWalletId];
      final wallets = group == null
          ? [await client.wallets.get(expectedWalletId)]
          : (await client.wallets.list())
                .where((wallet) => groups[wallet.id] == group)
                .toList();
      if (!wallets.any((wallet) => wallet.id == expectedWalletId)) {
        throw StateError('No wallet selected');
      }
      backupIds.addAll(wallets.map((wallet) => wallet.id));
      final active = wallets.singleWhere(
        (wallet) => wallet.id == expectedWalletId,
      );
      final activeDevice = active.keys.singleWhere((key) => key.isStoreKey);
      final plans =
          <
            ({Wallet wallet, WalletKey device, WalletKey pass, String secret})
          >[];
      var siblingUnavailable = false;
      // Check every member before asking for a code or changing any of them.
      for (final wallet in wallets) {
        checkSelection();
        if (wallet.threshold != 1 ||
            wallet.keys.length != 3 ||
            !wallet.keys.any((key) => key.isRemoteKey)) {
          throw StateError('Unsupported recovery committee');
        }
        final device = wallet.keys.singleWhere((key) => key.isStoreKey);
        final pass = wallet.keys.singleWhere((key) => key.isPassword);
        // Creation can share the same device credential across curves. A
        // distinct public key must be opened with its own stored credential.
        final isActive = wallet.id == expectedWalletId;
        final sameDeviceKey =
            activeDevice.key.isNotEmpty && device.key == activeDevice.key;
        final secret = isActive || sameDeviceKey
            ? devicePrivate
            : await readStoreKeyPrivateForWallet(
                wallet.id,
                device,
                password: password,
              );
        if (secret == null || secret.isEmpty) {
          if (isActive) {
            throw StateError('The current device key is unavailable');
          }
          siblingUnavailable = true;
          continue;
        }
        await verifyMpcLocalShares(
          client: client,
          wallet: wallet,
          devicePrivate: secret,
          password: password,
        );
        plans.add((wallet: wallet, device: device, pass: pass, secret: secret));
      }
      if (siblingUnavailable) {
        if (confirmActiveOnly == null) {
          throw StateError('A linked wallet is not set up on this device');
        }
        if (!await confirmActiveOnly()) {
          return (changed: changed, backupIds: backupIds, backupReady: false);
        }
        checkSelection();
        plans.removeWhere((plan) => plan.wallet.id != expectedWalletId);
      }
      for (var i = 0; i < plans.length; i++) {
        checkSelection();
        final plan = plans[i];
        final session = await _fleetCall(
          'remoteKeys.create(change contact)',
          client.remoteKeys.create(
            email: email ? identifier : null,
            number: email ? null : identifier,
          ),
        );
        final code = (await requestCode(session, i + 1, plans.length))?.trim();
        if (code == null || code.isEmpty) {
          if (changed.isNotEmpty) {
            _error = 'Recovery contact change interrupted';
          }
          break;
        }
        checkSelection();
        final validation = await _fleetCall(
          'remoteKeys.validate(change contact)',
          client.remoteKeys.validate(session: session.session, code: code),
        );
        if (validation.remoteKey.isEmpty) {
          throw StateError('2FA validation returned no remote key');
        }
        // Only the destination RemoteKey changes. Reuse the verified device
        // secret already in the keystore, so it never needs a new local write.
        final committee = buildManagementReshareCommittee(
          oldStoreKeyId: plan.device.id,
          storeSecret: plan.secret,
          oldPasswordKeyId: plan.pass.id,
          oldPassword: password,
          newStorePublic: plan.device.key,
          newPassword: password,
          newRemoteKey: validation.remoteKey,
        );
        checkSelection();
        final after = await _runReshare(
          client.wallets.reshare(
            plan.wallet.id,
            oldKeys: committee.oldKeys,
            newKeys: committee.newKeys,
          ),
        );
        changed.add(plan.wallet.id);
        // The committee changed: adopt its key ids before any check below can
        // throw, so the active pointers never name the old generation.
        if (_walletId == after.id) {
          final ids = _extractKeyIdsByType(after);
          _storeKeyId = ids['StoreKey'];
          _passwordKeyId = ids['Password'];
          _remoteKeyId = ids['RemoteKey'];
          await _persistActivePointer();
        }
        verifyMpcIdentity(plan.wallet, after);
        final remote = after.keys.singleWhere((key) => key.isRemoteKey);
        if (remote.key != validation.remoteKey) {
          throw StateError('Unexpected recovery contact key');
        }
        await verifyMpcLocalShares(
          client: client,
          wallet: after,
          devicePrivate: plan.secret,
          password: password,
        );
        verified++;
      }
    } catch (error) {
      _error = 'Change recovery contact failed: $error';
    }
    notifyListeners();
    // Any committed reshare makes older backups of that group stale, even if
    // a later wallet was cancelled or failed, or the selection moved on.
    if (changed.isNotEmpty) {
      unawaited(
        _maybeAutoBackup(
          password: password,
          forWalletId: changed.first,
        ).catchError((Object error) {
          debugPrint(
            'Recovery contact backup refresh failed: ${error.runtimeType}',
          );
        }),
      );
    }
    return (
      changed: changed,
      backupIds: backupIds,
      backupReady: changed.isNotEmpty && changed.length == verified,
    );
  }

  /// Verify the existing recovery contact without committing a wallet reshare.
  /// The validated session is not a wallet share ID.
  Future<bool> completeRemoteKeyReshare({
    required String session,
    required String code,
  }) async {
    try {
      final client = await _getClient();
      final validation = await _fleetCall(
        'remoteKeys.validate(verify-contact)',
        client.remoteKeys.validate(session: session, code: code),
      );
      if (validation.remoteKey.isEmpty) {
        throw StateError('2FA validation returned no remote key');
      }
      return true;
    } catch (e) {
      _error = 'Reshare validation failed: $e';
      debugPrint(_error);
      notifyListeners();
      return false;
    }
  }

  /// Cross-device recovery: validate the 2FA verification code to
  /// authorize the RemoteKey share, then auto-rotate the device share
  /// so this device has its own StoreKey going forward. Caller has
  /// already collected the password (validated upstream via
  /// [startRemoteKeyReshare] succeeding) and the verification code.
  /// On success the fresh device share is persisted and the wallet is
  /// signable on this device (per-transaction via the sign sheet).
  Future<bool> recoverDeviceShareVia2fa({
    required String sessionToken,
    required String code,
    required String password,
  }) async {
    final targetId = walletId;
    if (targetId == null) {
      _error = 'No in-app wallet';
      notifyListeners();
      return false;
    }
    _error = null;
    try {
      debugPrint('[recovery] checking wallet recovery requirements');
      final client = await ensureClient();
      final wallet = await client.wallets.get(targetId);
      await _verifyWalletPassword(client, wallet: wallet, password: password);
      // Preserve legacy password-only wallets; setup must not silently
      // convert an existing committee into the standard device-key layout.
      if (canSignWithoutDeviceShare(wallet)) {
        unawaited(upgradePasswordKdfInBackground(password));
        return true;
      }
      // Validate the SMS/email code. We need the freshly-minted
      // RemoteKey resource id back from validate — the stored
      // `WalletKey.key` is the original keygen session which the
      // server has marked `done`, and using it in the subsequent
      // Wallet:reshare causes `invalid status for wallet sign
      // session: done`. Per libwallet 0.4.37 device_share.md, the
      // validate result's `remoteKey` field replaces it on both
      // old and new committee RemoteKey KeyDescriptions.
      final validation = await _fleetCall(
        'remoteKeys.validate(recover)',
        client.remoteKeys.validate(session: sessionToken, code: code),
      );
      if (validation.remoteKey.isEmpty) {
        _error = '2FA validation returned no remote key';
        notifyListeners();
        return false;
      }
      // Mint a fresh device share locally and run the Wallet:reshare
      // ceremony using the fresh RemoteKey session id.
      if (_walletId != targetId) throw StateError('wallet_operation_changed');
      debugPrint('[recovery] validated; running device-share reshare…');
      final priv = await _resharedDeviceShare(
        client: client,
        wallet: wallet,
        password: password,
        freshRemoteKeyResource: validation.remoteKey,
      );
      // The reshare is committed and persisted: older backups are stale
      // whatever happens next.
      unawaited(_maybeAutoBackup(password: password, forWalletId: targetId));
      if (_walletId != targetId) throw StateError('wallet_operation_changed');
      _storeKeyPriv = priv;
      _password = password;
      notifyListeners();
      unawaited(ensureSolanaDefault());
      return true;
    } catch (e) {
      _error = '2FA recovery failed: $e';
      debugPrint(_error);
      notifyListeners();
      return false;
    }
  }

  /// Repair a **desynced server-side RemoteKey (2FA) share** from the wallet's
  /// local backup copy (libwallet 0.4.76 `Wallet:repairRemoteKey`).
  ///
  /// Needed when a wallet restored from backup has a 2FA share that a
  /// mid-upload-abandoned reshare left out of sync — so `Wallet:reshare`
  /// (recovery) stalls with "participant stopped responding". The wallet keeps a
  /// byte-identical, fleet-encrypted copy of the share (preserved by backup);
  /// this pushes it back under a FRESH validated 2FA session. The device never
  /// sees the share plaintext.
  ///
  /// Flow: the caller runs [startRemoteKeyReshare] (sends the code), passes that
  /// [sessionToken] + [code] here → we validate + repair. Recovery is then run
  /// as usual with ANOTHER fresh session ([recoverDeviceShareVia2fa]).
  Future<bool> repairRemoteKeyVia2fa({
    required String sessionToken,
    required String code,
  }) async {
    if (_walletId == null) {
      _error = 'No wallet to repair';
      notifyListeners();
      return false;
    }
    try {
      final client = await _getClient();
      final validation = await _fleetCall(
        'remoteKeys.validate(repair)',
        client.remoteKeys.validate(session: sessionToken, code: code),
      );
      if (validation.remoteKey.isEmpty) {
        _error = '2FA validation returned no remote key';
        notifyListeners();
        return false;
      }
      await _fleetCall(
        'repairRemoteKey',
        client.wallets.repairRemoteKey(
          _walletId!,
          remoteKey: validation.remoteKey,
        ),
      );
      debugPrint('[recovery] RemoteKey share repaired for $_walletId');
      unawaited(_maybeAutoBackup());
      return true;
    } catch (e) {
      _error = 'Repair failed: $e';
      debugPrint(_error);
      notifyListeners();
      return false;
    }
  }

  /// Reset the wallet password WITHOUT the old one, using the on-device
  /// StoreKey share + a 2FA-validated RemoteKey. Reshare committee
  /// `[StoreKey + RemoteKey] → [StoreKey(new) + Password(new) + RemoteKey]`.
  ///
  /// Preconditions: [loadWalletForRecovery] has loaded the target wallet and a
  /// RemoteKey session was started via [startRemoteKeyReshare] (its SMS/email
  /// code is [code]). The device StoreKey priv must be readable from the
  /// keystore WITHOUT a password — true when the OS keystore holds it (the
  /// normal case). When only the password-encrypted fallback blob survived
  /// (e.g. after a restore) this can't run, and the user must restore from a
  /// backup instead.
  ///
  /// On success the wallet is reshared, the new device share is persisted under
  /// [newPassword], and the wallet is left active + unlocked.
  Future<bool> resetPasswordVia2fa({
    required String sessionToken,
    required String code,
    required String newPassword,
  }) async {
    if (_walletId == null || _storeKeyId == null) {
      _error = 'No wallet loaded to reset';
      notifyListeners();
      return false;
    }
    if (newPassword.length < 8) {
      _error = 'New password must be at least 8 characters';
      notifyListeners();
      return false;
    }
    try {
      final client = await _getClient();
      // Device StoreKey priv, read WITHOUT the password (OS-keystore path).
      final storeKeyPriv = await _keystore.readDeviceShare(
        walletId: _walletId!,
      );
      if (storeKeyPriv == null) {
        _error =
            "This device's wallet key isn't available without the "
            'password (e.g. after a restore). Restore from a backup instead.';
        notifyListeners();
        return false;
      }
      // Validate the 2FA code → fresh RemoteKey resource (the stored one is a
      // `done` session and can't authorize a reshare).
      final validation = await _fleetCall(
        'remoteKeys.validate(reset)',
        client.remoteKeys.validate(session: sessionToken, code: code),
      );
      if (validation.remoteKey.isEmpty) {
        _error = '2FA validation returned no remote key';
        notifyListeners();
        return false;
      }
      final freshRemote = validation.remoteKey;
      // Reshare: authorize with StoreKey + RemoteKey (no old password), set a
      // new Password. Mint a fresh StoreKey for the new committee.
      final wallet = await client.wallets.get(_walletId!);
      final newStorePair = await _fleetCall(
        'storeKeys.create(reset)',
        client.storeKeys.create(),
      );
      final oldKeys = buildReshareOldKeys(
        wallet: wallet,
        password: null,
        storeKeyPriv: storeKeyPriv,
        freshRemoteKeyResource: freshRemote,
      );
      WalletKey? oldRemoteKey;
      WalletKey? oldStoreKey;
      for (final k in wallet.keys) {
        if (k.type == 'RemoteKey') oldRemoteKey = k;
        if (k.type == 'StoreKey') oldStoreKey = k;
      }
      final newKeys = <KeyDescription>[
        KeyDescription.storeKey(newStorePair.publicKey),
        if (oldRemoteKey != null)
          KeyDescription(type: 'RemoteKey', key: freshRemote),
        KeyDescription.password(newPassword),
      ];
      final after = await _runReshare(
        client.wallets.reshare(_walletId!, oldKeys: oldKeys, newKeys: newKeys),
      );
      // Adopt the new committee + persist under the new password. The wallet
      // is now the active, unlocked one.
      final freshIds = _extractKeyIdsByType(after);
      _storeKeyId = freshIds['StoreKey'];
      _passwordKeyId = freshIds['Password'];
      _remoteKeyId = freshIds['RemoteKey'] ?? freshRemote;
      _storeKeyPriv = newStorePair.privateKey;
      _password = newPassword;
      await _persist(storeKeyPublic: newStorePair.publicKey);
      // Atonline custody for the fresh StoreKey (biometric-first; scrubs the dead
      // old share + any no-auth copy _persist just wrote on a biometric device).
      await _persistFreshStoreKey(
        priv: newStorePair.privateKey,
        pub: newStorePair.publicKey,
        password: newPassword,
        oldPub: oldStoreKey?.key,
      );
      notifyListeners();
      unawaited(ensureSolanaDefault());
      unawaited(_maybeAutoBackup(password: newPassword));
      return true;
    } catch (e) {
      _error = 'Password reset failed: $e';
      debugPrint(_error);
      notifyListeners();
      return false;
    }
  }

  /// Reshare the active wallet replacing the StoreKey share with a
  /// freshly-generated one. Useful when the user suspects the device
  /// share has been exposed and wants to invalidate it.
  ///
  /// **2FA is required** (see [changePassword]): the caller runs
  /// [startRemoteKeyReshare] first (sends the code), then passes [sessionToken]
  /// + [code] here to mint the fresh RemoteKey session the re-split RemoteKey
  /// share is pushed to.
  ///
  /// Credentials (6D): pass [password] + [storeKeyPriv] collected per-op via
  /// the management-auth sheet; when null they fall back to the cached unlock
  /// session ([_password]/[_storeKeyPriv]) so the legacy `unlock()` path keeps
  /// working during the transition. Both must resolve (from either source) or
  /// the op is refused. [storeKeyPriv] proves device-share possession; the new
  /// share is re-persisted under [password].
  Future<bool> rotateDeviceShare({
    required String sessionToken,
    required String code,
    String? password,
    String? storeKeyPriv,
  }) async {
    final creds = effectiveManagementCreds(
      paramPassword: password,
      paramStoreKeyPriv: storeKeyPriv,
      cachedPassword: _password,
      cachedStoreKeyPriv: _storeKeyPriv,
    );
    final pw = creds.password;
    if (pw == null || creds.storeKeyPriv == null) {
      _error = 'Unlock the wallet first';
      notifyListeners();
      return false;
    }
    final oldSecret = creds.storeKeyPriv!;
    try {
      final client = await _getClient();
      // Mint the fresh device-share keypair the wallet will move to.
      final storePair = await client.storeKeys.create();
      final prefs = await SharedPreferences.getInstance();

      // Reshare resolves each OLD descriptor by its WalletKey id.
      final w = await client.wallets.get(_walletId!);
      WalletKey? oldStore;
      WalletKey? oldPass;
      for (final k in w.keys) {
        if (k.type == 'StoreKey') oldStore ??= k;
        if (k.type == 'Password') oldPass ??= k;
      }
      if (oldStore == null || oldPass == null) {
        _error = 'Wallet is missing the StoreKey or Password share';
        notifyListeners();
        return false;
      }
      // Validate the 2FA code → the fresh RemoteKey session for the NEW share.
      final validation = await _fleetCall(
        'remoteKeys.validate',
        client.remoteKeys.validate(session: sessionToken, code: code),
      );
      if (validation.remoteKey.isEmpty) {
        _error = '2FA validation returned no remote key';
        notifyListeners();
        return false;
      }
      // OLD = the CURRENT StoreKey secret + Password (T+1); NEW = the full
      // committee with the FRESH StoreKey public, fresh RemoteKey session, and
      // the unchanged password. See buildManagementReshareCommittee.
      final committee = buildManagementReshareCommittee(
        oldStoreKeyId: oldStore.id,
        storeSecret: oldSecret,
        oldPasswordKeyId: oldPass.id,
        oldPassword: pw,
        newStorePublic: storePair.publicKey,
        newRemoteKey: validation.remoteKey,
        newPassword: pw,
      );

      final after = await _runReshare(
        client.wallets.reshare(
          _walletId!,
          oldKeys: committee.oldKeys,
          newKeys: committee.newKeys,
        ),
      );

      // The old device share is now useless (the server re-encrypted the new
      // share to the FRESH StoreKey public). Persist the fresh secret with
      // consistent custody (biometric-first on a biometric device, so signing
      // keeps prompting; else no-auth) and VERIFY before flipping the pointers —
      // a lost fresh secret would strand this device on 2FA recovery.
      final persisted = await _persistFreshStoreKey(
        priv: storePair.privateKey,
        pub: storePair.publicKey,
        password: pw,
        oldPub: oldStore.key,
      );
      if (!persisted) {
        _error =
            'Device share rotated, but re-saving it failed. Unlock again '
            'with your password to retry.';
        debugPrint('[rotateDeviceShare] device-share persist verify mismatch');
        notifyListeners();
        return false;
      }

      // Reshare bumps the generation and mints fresh WalletKey ids for every
      // committee member — re-extract and re-persist all of them.
      final ids = _extractKeyIdsByType(after);
      _storeKeyPriv = storePair.privateKey;
      _password = pw;
      _storeKeyId = ids['StoreKey'] ?? _storeKeyId;
      _passwordKeyId = ids['Password'] ?? _passwordKeyId;
      _remoteKeyId = ids['RemoteKey'] ?? _remoteKeyId;
      await prefs.setString(_prefsStorePub, storePair.publicKey);
      if (_storeKeyId != null) {
        await prefs.setString(_prefsStoreKeyId, _storeKeyId!);
      }
      if (_passwordKeyId != null) {
        await prefs.setString(_prefsPasswordKeyId, _passwordKeyId!);
      }
      if (_remoteKeyId != null) {
        await prefs.setString(_prefsRemoteKeyId, _remoteKeyId!);
      }
      notifyListeners();
      unawaited(_maybeAutoBackup()); // device share changed — refresh backup
      return true;
    } catch (e) {
      _error = 'Rotate device share failed: $e';
      debugPrint(_error);
      notifyListeners();
      return false;
    }
  }

  /// Ensure each wallet exposes the native account rows expected for its curve.
  /// Ensure each wallet has its default chain account(s). This is a backfill
  /// safety net — new wallets already get their defaults at creation time — so
  /// it is gated by [alreadyEnsured]: wallets known to have their defaults are
  /// skipped entirely, and a fresh `accounts.list()` is re-read before any
  /// creation (verify-before-create) so a transiently-partial [accounts]
  /// snapshot can't mint duplicate default accounts on the refresh read path.
  ///
  /// Returns the (possibly extended) account list plus the set of wallet ids
  /// now known to have all their defaults, for the caller to persist.
  Future<EnsureDefaultsResult> ensureDefaultAccountsForWallets({
    required List<Account> accounts,
    required Map<String, Wallet> walletsById,
    Set<String> alreadyEnsured = const {},
    Set<String> accountOnlyWalletIds = const {},
  }) async {
    var out = List<Account>.of(accounts);
    // A saved backfill flag cannot hide a wallet with no account records.
    // Verify against a second read before restoring its index-zero accounts.
    final missingWallets = walletsById.keys
        .where((id) => !accounts.any((account) => account.wallet == id))
        .toSet();
    final effectiveEnsured = alreadyEnsured.difference(missingWallets);
    var plan = planDefaultAccounts(
      accounts: out,
      walletsById: walletsById,
      alreadyEnsured: effectiveEnsured,
      accountOnlyWalletIds: accountOnlyWalletIds,
    );
    final ensured = <String>{...plan.ensured};
    if (plan.toCreate.isEmpty) {
      return EnsureDefaultsResult(accounts: out, ensuredWalletIds: ensured);
    }

    final client = await ensureClient();
    final accountToRestore = _accountId;
    // Verify-before-create: the passed-in list may have been transiently
    // partial. Re-read the authoritative list and recompute what's genuinely
    // missing before creating anything.
    out = _mergeAccountsById(out, await client.accounts.list());
    plan = planDefaultAccounts(
      accounts: out,
      walletsById: walletsById,
      alreadyEnsured: effectiveEnsured,
      accountOnlyWalletIds: accountOnlyWalletIds,
    );
    ensured
      ..clear()
      ..addAll(plan.ensured);

    for (final entry in plan.toCreate.entries) {
      final wallet = walletsById[entry.key]!;
      for (final type in entry.value) {
        try {
          out.add(
            await _createDefaultAccount(
              client,
              wallet: wallet,
              type: type,
              existing: out,
            ),
          );
          debugPrint(
            '[accounts] created default $type account for wallet ${wallet.id}',
          );
        } catch (e) {
          debugPrint(
            '[accounts] could not create default $type account for '
            'wallet ${wallet.id}: $e',
          );
        }
      }
      // Flag the wallet as ensured only once all its defaults are present, so a
      // failed create is retried on a later refresh instead of being skipped.
      if (defaultAccountTypesForWallet(
        wallet,
        accountOnly: accountOnlyWalletIds.contains(wallet.id),
      ).every((t) => out.any((a) => a.wallet == wallet.id && a.type == t))) {
        ensured.add(wallet.id);
      }
    }
    if (accountToRestore != null &&
        out.any((account) => account.id == accountToRestore)) {
      try {
        await client.accounts.setCurrent(accountToRestore);
      } catch (e) {
        debugPrint(
          '[accounts] could not restore current account after backfill: $e',
        );
      }
    } else if (accountToRestore != null && _walletId != null) {
      final candidates = out.where((account) => account.wallet == _walletId);
      final replacement =
          candidates.where((a) => a.address == _publicKey).firstOrNull ??
          candidates.firstOrNull;
      if (replacement != null) {
        await client.accounts.setCurrent(replacement.id);
        _accountId = replacement.id;
        _publicKey = replacement.address;
        await _persistActivePointer();
      }
    }
    return EnsureDefaultsResult(accounts: out, ensuredWalletIds: ensured);
  }

  /// Append accounts from [additions] to [base] whose id isn't already present.
  static List<Account> _mergeAccountsById(
    List<Account> base,
    List<Account> additions,
  ) {
    final ids = base.map((a) => a.id).toSet();
    return [
      ...base,
      for (final a in additions)
        if (ids.add(a.id)) a,
    ];
  }

  /// Pure decision for [ensureDefaultAccountsForWallets]: given the current
  /// [accounts], the [walletsById], and the [alreadyEnsured] wallet ids, decide
  /// which default account types each wallet still needs and which wallets are
  /// already fully satisfied. Wallets in [alreadyEnsured] are treated as
  /// satisfied without inspecting [accounts].
  @visibleForTesting
  static DefaultAccountPlan planDefaultAccounts({
    required List<Account> accounts,
    required Map<String, Wallet> walletsById,
    required Set<String> alreadyEnsured,
    Set<String> accountOnlyWalletIds = const {},
  }) {
    final toCreate = <String, List<String>>{};
    final ensured = <String>{};
    for (final wallet in walletsById.values) {
      final types = defaultAccountTypesForWallet(
        wallet,
        accountOnly: accountOnlyWalletIds.contains(wallet.id),
      );
      if (types.isEmpty) continue;
      if (alreadyEnsured.contains(wallet.id)) {
        ensured.add(wallet.id);
        continue;
      }
      final missing = [
        for (final type in types)
          if (!accounts.any((a) => a.wallet == wallet.id && a.type == type))
            type,
      ];
      if (missing.isEmpty) {
        ensured.add(wallet.id);
      } else {
        toCreate[wallet.id] = missing;
      }
    }
    return DefaultAccountPlan(toCreate: toCreate, ensured: ensured);
  }

  Future<Account> _createDefaultAccount(
    LibwalletClient client, {
    required Wallet wallet,
    required String type,
    required Iterable<Account> existing,
  }) async {
    final walletAccounts = existing
        .where((account) => account.wallet == wallet.id)
        .toList();
    final sameTypeIndexes = {
      for (final account in walletAccounts)
        if (account.type == type) account.index,
    };
    var nextFreeIndex = 0;
    for (final account in walletAccounts) {
      if (account.index >= nextFreeIndex) nextFreeIndex = account.index + 1;
    }
    Object? lastError;
    for (final index in {0, nextFreeIndex}) {
      if (sameTypeIndexes.contains(index)) continue;
      try {
        return await client.accounts.create(
          name: _defaultAccountNameForType(type),
          wallet: wallet.id,
          type: type,
          index: index,
        );
      } catch (e) {
        lastError = e;
      }
    }
    throw StateError(
      'Could not create default $type account'
      '${lastError == null ? '' : ': $lastError'}',
    );
  }

  /// Set [accountId] as the active account. Stage 1 supports switching only
  /// between accounts that share the same parent wallet — switching across
  /// wallets would require reloading a different wallet's TSS shares, which
  /// isn't wired yet. Returns true on success; sets [_error] and returns
  /// false otherwise.
  Future<bool> switchAccount(String accountId) async {
    if (accountId == _accountId) return true;
    try {
      final client = await _getClient();
      final acct = await client.accounts.get(accountId);
      if (acct.wallet != _walletId) {
        // Cross-wallet switches must activate the target wallet first — the UI
        // drives that via AccountsService.setCurrent (lockless switchWallet)
        // before this account switch.
        _error = 'Switch to that wallet first to use its accounts';
        notifyListeners();
        return false;
      }
      await client.accounts.setCurrent(accountId);
      // Re-read after setCurrent so libwallet can render the account address
      // in the now-active network context (notably Bitcoin-family accounts).
      final current = await client.accounts.get(accountId);
      final address = await _addressForCurrentNetwork(client, current);
      _accountId = current.id;
      _publicKey = address;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefsAccountId, _accountId!);
      await prefs.setString(_prefsAddress, _publicKey!);
      notifyListeners();
      return true;
    } catch (e) {
      _error = 'Account switch failed: $e';
      notifyListeners();
      return false;
    }
  }

  /// Derive a new account on [walletId] (D10 add-account). [type] must be
  /// compatible with the wallet's curve (see [allowedAccountTypesForCurve]).
  /// The derivation index is the next free one for the wallet. Returns the new
  /// account, or null on failure (sets [error]).
  Future<Account?> createAccount({
    required String walletId,
    required String name,
    required String type,
    List<SigningKey>? keys,
  }) async {
    try {
      final client = await ensureClient();
      if (!supportsDerivedAccounts(await client.wallets.get(walletId))) {
        throw StateError('Wallet does not support derived accounts');
      }
      final acct = await client.accounts.create(
        name: name,
        wallet: walletId,
        type: type,
        keys: keys?.map((key) => key.toJson()).toList(),
      );
      notifyListeners();
      return acct;
    } catch (e) {
      _error = 'Create account failed: $e';
      debugPrint(_error);
      notifyListeners();
      return null;
    }
  }

  /// Pure routing decision for tapping an account. Used by the accounts UI
  /// and unit-tested directly. Picks: no-op, same-wallet `setCurrent`, or
  /// switch-the-parent-wallet-first then `setCurrent`.
  static AccountSwitchRoute accountSwitchRoute({
    required String targetAccountId,
    required String? currentAccountId,
    required String targetWalletId,
    required String? activeWalletId,
  }) {
    if (targetAccountId == currentAccountId) {
      return AccountSwitchRoute.alreadyCurrent;
    }
    if (targetWalletId == activeWalletId) return AccountSwitchRoute.sameWallet;
    return AccountSwitchRoute.crossWallet;
  }

  /// Pure routing decision for [switchWallet]. Extracted so it can be
  /// unit-tested without a libwallet client.
  @visibleForTesting
  static SwitchPlan planWalletSwitch({
    required bool targetIsActiveAndUnlocked,
    required bool hasLocalDeviceShare,
    required bool passwordProvided,
  }) {
    if (targetIsActiveAndUnlocked) return SwitchPlan.alreadyActive;
    if (!hasLocalDeviceShare) return SwitchPlan.needsRecovery;
    if (!passwordProvided) return SwitchPlan.needsPassword;
    return SwitchPlan.proceed;
  }

  /// Make [walletId] the active, unlocked wallet by reloading its TSS shares
  /// from libwallet + this device's per-wallet keystore entry. Validates
  /// [password] against the wallet's Password share and swaps the in-memory
  /// active state — which LOCKS the previously-active wallet (its
  /// `_password`/`_storeKeyPriv` are overwritten). Day-to-day signing is
  /// unchanged (StoreKey + Password). Returns a typed [SwitchResult] so the
  /// UI can prompt for a password or route to 2FA recovery.
  Future<SwitchResult> switchWallet(String walletId, {String? password}) async {
    // Already active — signing is per-transaction (lockless), so an active
    // wallet is always ready; nothing to unlock. Avoids a needless fetch.
    if (_walletId == walletId) return SwitchResult.ok;

    try {
      final client = await _getClient();
      final w = await client.wallets.get(walletId);
      final keyIds = _extractKeyIdsByType(w);
      final storeKeyId = keyIds['StoreKey'];
      final passwordKeyId = keyIds['Password'];

      // Free, password-free activation (lockless signing): no device-share
      // load, no password — signing authorizes per-transaction via the sheet.
      // StoreKey metadata is kept; the session secrets stay null.
      final account = await _resolveAccount(client, w);
      final address = await _addressForCurrentNetwork(client, account);
      await client.accounts.setCurrent(account.id);
      _walletId = walletId;
      _accountId = account.id;
      _publicKey = address;
      _walletName = w.name.isNotEmpty ? w.name : 'In-app wallet';
      _storeKeyId = storeKeyId;
      _remoteKeyId = keyIds['RemoteKey'];
      _passwordKeyId = passwordKeyId;
      _storeKeyPriv = null;
      _password = null;
      final storeKeyPub = storeKeyId == null
          ? null
          : w.keys.firstWhere((k) => k.type == 'StoreKey').key;
      await _persist(storeKeyPublic: storeKeyPub);
      notifyListeners();
      if (w.curve == 'ed25519') unawaited(ensureSolanaDefault());
      return SwitchResult.ok;
    } catch (e) {
      _error = 'Could not switch wallet: $e';
      debugPrint(_error);
      notifyListeners();
      return SwitchResult.error;
    }
  }

  /// Pick the account to activate for [wallet]: an existing Solana account if
  /// any, else the first existing account, else a freshly-derived default
  /// account whose type MATCHES the wallet's curve (ed25519 → solana,
  /// otherwise → ethereum). The technical Bitcoin account stays hidden.
  Future<Account> _resolveAccount(LibwalletClient client, Wallet wallet) async {
    final all = await client.accounts.list(wallet: wallet.id);
    // Ignore phantom accounts (curve/type mismatch, non-0x EVM address, or
    // "N/A" — see [isUsableAccount]) so a wallet switch never lands on one;
    // they'd resolve `_publicKey` to "N/A".
    final accounts = all
        .where((a) => a.wallet == wallet.id && isUsableAccount(a, wallet))
        .toList();
    if (accounts.isNotEmpty) {
      for (final a in accounts) {
        if (a.type == 'solana') return a;
      }
      return accounts.first;
    }
    final defaultTypes = defaultAccountTypesForWallet(wallet);
    if (defaultTypes.isEmpty) {
      throw StateError('Unsupported wallet curve: ${wallet.curve}');
    }
    Account? firstCreated;
    for (final type in defaultTypes) {
      Account created;
      try {
        created = await _createDefaultAccount(
          client,
          wallet: wallet,
          type: type,
          existing: firstCreated == null ? const [] : [firstCreated],
        );
      } catch (e) {
        if (firstCreated == null) rethrow;
        debugPrint(
          '[accounts] could not create fallback $type account for '
          'wallet ${wallet.id}: $e',
        );
        continue;
      }
      firstCreated ??= created;
      if (type == 'solana') return created;
    }
    return firstCreated!;
  }

  /// Load [walletId]'s metadata into the active slot as active-but-LOCKED
  /// (no device share / password). Overwriting the active fields locks the
  /// previously-active wallet. Used by the 2FA recovery entry and after
  /// removing the active wallet.
  Future<bool> _loadWalletLocked(String walletId) async {
    try {
      final client = await _getClient();
      final w = await client.wallets.get(walletId);
      final keyIds = _extractKeyIdsByType(w);
      final account = await _resolveAccount(client, w);
      _walletId = walletId;
      _accountId = account.id;
      _publicKey = account.address;
      _walletName = w.name.isNotEmpty ? w.name : 'In-app wallet';
      _storeKeyId = keyIds['StoreKey'];
      _remoteKeyId = keyIds['RemoteKey'];
      _passwordKeyId = keyIds['Password'];
      _storeKeyPriv = null;
      _password = null;
      notifyListeners();
      return true;
    } catch (e) {
      _error = 'Could not load wallet: $e';
      debugPrint(_error);
      notifyListeners();
      return false;
    }
  }

  /// Load a wallet (active-but-locked) so the 2FA recovery flow can mint a
  /// fresh device share for it. See [_loadWalletLocked].
  Future<bool> loadWalletForRecovery(String walletId) =>
      _loadWalletLocked(walletId);

  Future<bool> walletCanSignWithoutDeviceShare(String walletId) async {
    final client = await ensureClient();
    return canSignWithoutDeviceShare(await client.wallets.get(walletId));
  }

  /// Verify the actual local key, not only its record in a restored backup.
  Future<bool> verifyRestoredWalletReady(
    String walletId, {
    required String password,
  }) async {
    final client = await ensureClient();
    final wallet = await client.wallets.get(walletId);
    await _verifyWalletPassword(client, wallet: wallet, password: password);
    unawaited(upgradePasswordKdfInBackground(password, forWalletId: walletId));
    if (canSignWithoutDeviceShare(wallet)) return true; // Legacy D5 / seed.
    final device = wallet.keys.where((key) => key.isStoreKey).firstOrNull;
    if (device == null) return false;
    final secret = await _keystore.readDeviceShare(
      walletId: walletId,
      password: password,
    );
    if (secret == null) return false;
    try {
      await verifyMpcLocalShares(
        client: client,
        wallet: wallet,
        devicePrivate: secret,
        password: password,
      );
      return true;
    } on StateError {
      return false;
    }
  }

  /// Pick the wallet to make active after [removedId] is removed: the first
  /// id in [walletIds] that isn't the removed one, or null if none remain.
  @visibleForTesting
  static String? pickNextActive(List<String> walletIds, String removedId) {
    return pickNextActiveAfterRemoving(walletIds, {removedId});
  }

  /// Pick the wallet to make active after several technical wallets are removed.
  @visibleForTesting
  static String? pickNextActiveAfterRemoving(
    List<String> walletIds,
    Set<String> removedIds,
  ) {
    for (final id in walletIds) {
      if (!removedIds.contains(id)) return id;
    }
    return null;
  }

  /// Remove [walletId] from this device: delete it from libwallet's local
  /// store and delete ITS per-wallet device share (other wallets are
  /// untouched). If it was the active wallet, the next remaining wallet
  /// becomes active-but-locked (the user unlocks it when needed), or the
  /// state clears to "no wallet" if none remain. Returns true on success.
  Future<bool> removeWallet(String walletId) async {
    return removeWallets({walletId});
  }

  /// Remove all [walletIds] from this device. Used by the user-facing wallet UI,
  /// where one Tibane wallet can be represented by two technical libwallet
  /// wallets (Solana ed25519 + Ethereum/Bitcoin secp256k1).
  Future<bool> removeWallets(Set<String> walletIds) async {
    if (walletIds.isEmpty) return true;
    try {
      final client = await _getClient();
      final wasActive = _walletId != null && walletIds.contains(_walletId);
      final walletsById = {
        for (final wallet in await client.wallets.list()) wallet.id: wallet,
      };
      for (final walletId in walletIds) {
        await deleteAccountsForRemovedWallet(client, walletId);
        await client.wallets.delete(walletId);
        await normalWalletBiometrics.forget({walletId});
        await WalletExportPolicy.forget({walletId});
        await _keystore.deleteDeviceShare(walletId);
        final removedWallet = walletsById[walletId];
        if (removedWallet != null) {
          for (final key in removedWallet.keys) {
            if (key.type == 'StoreKey' && key.key.isNotEmpty) {
              await Biometric.deleteSecuredKey(key.key);
            }
          }
        }
      }
      if (wasActive) {
        final remaining = (await client.wallets.list())
            .map((w) => w.id)
            .toList();
        final nextId = pickNextActiveAfterRemoving(remaining, walletIds);
        if (nextId != null) {
          await _loadWalletLocked(nextId);
          await _persistActivePointer();
        } else {
          _clearActiveFields();
          await _clearActivePrefs();
        }
      }
      notifyListeners();
      return true;
    } catch (e) {
      _error = 'Could not remove wallet: $e';
      debugPrint(_error);
      notifyListeners();
      return false;
    }
  }

  /// Remove every in-app wallet and account stored on this device. Exported
  /// backup files are outside the app database and are deliberately preserved.
  Future<bool> removeAllWallets() async {
    try {
      final client = await _getClient();
      final walletIds = (await client.wallets.list())
          .map((wallet) => wallet.id)
          .toSet();
      if (walletIds.isNotEmpty && !await removeWallets(walletIds)) {
        return false;
      }
      await normalWalletBiometrics.clear();
      _clearActiveFields();
      await _clearActivePrefs();
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_prefsNetworkPicked);
      _error = null;
      notifyListeners();
      return true;
    } catch (e) {
      _error = 'Could not remove all wallets: $e';
      debugPrint(_error);
      notifyListeners();
      return false;
    }
  }

  @visibleForTesting
  static Future<void> deleteAccountsForRemovedWallet(
    LibwalletClient client,
    String walletId,
  ) async {
    final accounts = await client.accounts.list(wallet: walletId);
    // A server-side filter is not an authorization boundary. In 0.5.5 this
    // endpoint can return every account, regardless of the Wallet filter.
    for (final account in accounts.where((a) => a.wallet == walletId)) {
      final current = await client.accounts.get(account.id);
      if (current.wallet != walletId) {
        throw StateError('Account no longer belongs to the selected wallet');
      }
      await client.accounts.delete(account.id);
    }
  }

  /// Rename [walletId] on the libwallet backend (PATCH `Wallet/<id>` with the
  /// new `Name`). libwallet imposes no naming convention — the name is an
  /// untrusted display string — so callers validate length up front (see
  /// [WalletDetailsScreen.validateWalletName]); [name] is trimmed defensively
  /// here. When the renamed wallet is the active one, the cached display name
  /// and its persisted pointer are refreshed so the home header / wallet list
  /// reflect the change immediately. Returns true on success.
  Future<bool> renameWallet(String walletId, String name) async {
    final trimmed = name.trim();
    try {
      final client = await _getClient();
      final updated = await client.wallets.update(walletId, name: trimmed);
      if (walletId == _walletId) {
        _walletName = updated.name.isNotEmpty ? updated.name : trimmed;
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_prefsName, _walletName!);
      }
      notifyListeners();
      return true;
    } catch (e) {
      _error = 'Could not rename wallet: $e';
      debugPrint(_error);
      notifyListeners();
      return false;
    }
  }

  void _clearActiveFields() {
    _publicKey = null;
    _walletId = null;
    _accountId = null;
    _walletName = null;
    _storeKeyPriv = null;
    _storeKeyId = null;
    _remoteKeyId = null;
    _passwordKeyId = null;
    _password = null;
  }

  Future<void> _clearActivePrefs() async {
    final prefs = await SharedPreferences.getInstance();
    for (final key in const [
      _prefsWalletId,
      _prefsAccountId,
      _prefsAddress,
      _prefsStorePub,
      _prefsStorePriv,
      _prefsStoreKeyId,
      _prefsRemoteKeyId,
      _prefsPasswordKeyId,
      _prefsName,
    ]) {
      await prefs.remove(key);
    }
  }

  Future<void> _persistActivePointer() async {
    final prefs = await SharedPreferences.getInstance();
    final entries = <String, String?>{
      _prefsWalletId: _walletId,
      _prefsAccountId: _accountId,
      _prefsAddress: _publicKey,
      _prefsName: _walletName,
      _prefsStoreKeyId: _storeKeyId,
      _prefsRemoteKeyId: _remoteKeyId,
      _prefsPasswordKeyId: _passwordKeyId,
    };
    for (final e in entries.entries) {
      final v = e.value;
      if (v != null) {
        await prefs.setString(e.key, v);
      } else {
        await prefs.remove(e.key);
      }
    }
  }

  @override
  Future<void> disconnect() async {
    final id = _walletId;
    try {
      if (id != null) {
        final client = await _getClient();
        await client.wallets.delete(id);
        await normalWalletBiometrics.forget({id});
      }
    } catch (e) {
      debugPrint('Delete libwallet wallet failed: $e');
    }
    _publicKey = null;
    _walletId = null;
    _accountId = null;
    _walletName = null;
    _storeKeyPriv = null;
    _storeKeyId = null;
    _remoteKeyId = null;
    _passwordKeyId = null;
    _password = null;
    _error = null;

    final prefs = await SharedPreferences.getInstance();
    for (final key in const [
      _prefsWalletId,
      _prefsAccountId,
      _prefsAddress,
      _prefsStorePub,
      _prefsStorePriv,
      _prefsStoreKeyId,
      _prefsRemoteKeyId,
      _prefsPasswordKeyId,
      _prefsName,
      _prefsNetworkPicked,
    ]) {
      await prefs.remove(key);
    }
    if (id != null) await _keystore.deleteDeviceShare(id);
    notifyListeners();
  }

  // In-app signing is lockless: callers collect shares via the sign sheet and
  // use the key-explicit variants (signMessageWithKeys /
  // signTransactionsWithKeys / signAndSendTransactionsWithKeys). The generic
  // WalletBackend methods below are only ever dispatched to the MWA backend
  // (Seed Vault signs itself); on the in-app backend they're unreachable, so
  // they fail loudly rather than silently signing with an empty key set (the
  // old cached-session path is gone).
  @override
  Future<Uint8List?> signMessage(Uint8List message) async =>
      throw UnsupportedError(
        'In-app signing is lockless. Use signMessageWithKeys.',
      );

  @override
  Future<List<Uint8List?>> signTransactions(
    List<Uint8List> transactions,
  ) async => throw UnsupportedError(
    'In-app signing is lockless. Use signTransactionsWithKeys.',
  );

  @override
  Future<List<String?>> signAndSendTransactions(
    List<Uint8List> transactions,
  ) async => throw UnsupportedError(
    'In-app signing is lockless. Use signAndSendTransactionsWithKeys.',
  );

  @override
  void clearError() {
    _error = null;
    notifyListeners();
  }

  // --- wallet dashboard APIs ---

  /// List assets for the current account. Bitcoin-family balances cover the
  /// whole HD account; other networks use LibWallet's converted snapshot.
  Future<List<Asset>> getAssets({String convert = 'USD'}) async {
    final network = _currentNetwork;
    final accountId = _accountId;
    final client = await _getClient();
    if (network != null &&
        BitcoinNativeBalance.supports(network) &&
        accountId != null) {
      // A failed lookup throws: it must never read as a zero balance.
      final lookup = await bitcoinBalanceLookup(accountId);
      if (lookup == null) return const [];
      return [await _bitcoinNativeBalance.load(network, lookup)];
    }
    return client.assets.list(convert: convert);
  }

  /// Resolve the lookup without switching the signer's account or network.
  Future<String?> bitcoinBalanceLookup(String accountId) async {
    final client = await _getClient();
    final account = await client.accounts.get(accountId);
    if (account.type != 'bitcoin') return null;
    // The stored address may belong to another Bitcoin-family network.
    // The xpub covers receive and change. An account without a chaincode (a
    // plain view account, or an imported single key) has no xpub: libwallet
    // refuses `xpub` there, so look its one address up instead.
    return account.chaincode.isEmpty
        ? account.address
        : await client.accounts.xpub(accountId);
  }

  /// Drop libwallet's short-lived balance-snapshot cache so the next
  /// [getAssets] fetches fresh on-chain balances instead of a memoized
  /// snapshot. Call after an action the host knows changed balances (e.g. a
  /// confirmed send) when waiting out the cache TTL isn't acceptable.
  Future<void> invalidateAssetCache() async {
    final client = await _getClient();
    await client.assets.invalidateCache();
  }

  /// Resolve an arbitrary token's metadata by contract/mint on the CURRENT
  /// network (chain-aware, via `tokens.discover`) — used by the swap output
  /// picker to resolve a pasted address on non-Solana chains, where the
  /// Solana Helius `RpcService.getAsset` path doesn't apply. Returns null if
  /// it can't resolve (unknown contract, missing decimals, error).
  Future<({String symbol, String name, int decimals})?> resolveTokenByAddress(
    String address,
  ) async {
    try {
      final client = await _getClient();
      final net = _currentNetwork ?? await client.networks.getCurrent();
      _currentNetwork = net;
      final d = await client.tokens.discover(
        network: '${net.type.name}.${net.chainId}',
        address: address,
      );
      if (d.decimals < 0) return null;
      return (symbol: d.symbol, name: d.name, decimals: d.decimals);
    } catch (e) {
      debugPrint('resolveTokenByAddress($address): $e');
      return null;
    }
  }

  /// List recent transactions, newest first. When [forAddress] is
  /// provided, only rows where the address appears as sender OR
  /// recipient are returned — libwallet's local transaction table is
  /// shared across every wallet ever created on this device, and the
  /// `from:` server filter on `transactions.list` is a sender-address
  /// match (so it loses incoming txs). Filtering client-side here is
  /// the only way to scope the dashboard to the active wallet.
  ///
  /// If the first page comes back with zero matches but is full (the
  /// active wallet's history sits past the newest 50 rows of the
  /// shared table — e.g. another wallet on this device has generated
  /// a flood of recent activity), we walk back up to [maxPages] more
  /// pages via the `before:` cursor before giving up. Each call still
  /// terminates: pagination stops as soon as a page returns fewer
  /// than [limit] rows.
  Future<List<Transaction>> getTransactions({
    int limit = 50,
    String? forAddress,
    int maxPages = 5,
  }) async => (await getTransactionPage(
    limit: limit,
    forAddress: forAddress,
    maxPages: maxPages,
  )).items;

  Future<TransactionHistoryPage> getTransactionPage({
    int limit = 50,
    String? forAddress,
    String? before,
    int maxPages = 5,
  }) => getActivityPage(
    limit: limit,
    forAddress: forAddress,
    before: before,
    maxPages: maxPages,
  );

  Future<TransactionHistoryPage> getActivityPage({
    int limit = 50,
    String? forAddress,
    String? before,
    int maxPages = 5,
    Network? forNetwork,
    Set<String> addressAliases = const {},
  }) async {
    final client = await ensureClient();
    if (forAddress == null || forAddress.isEmpty) {
      return const TransactionHistoryPage([], null, false);
    }
    final network = forNetwork ?? currentNetwork;
    final evm = network?.type == NetworkType.evm || forAddress.startsWith('0x');
    final mine = {
      for (final addr in [forAddress, ...addressAliases])
        if (addr.isNotEmpty) evm ? addr.toLowerCase() : addr,
    };
    bool isMine(Transaction t) {
      if (network != null) {
        final canonical = '${network.type.name}.${network.chainId}';
        if (t.network != null && t.network!.isNotEmpty) {
          if (t.network != network.id && t.network != canonical) return false;
        } else if (!t.asset.startsWith('$canonical.')) {
          return false;
        }
      }
      return mine.contains(evm ? t.from.toLowerCase() : t.from) ||
          mine.contains(evm ? t.to.toLowerCase() : t.to);
    }

    final matches = <String, Transaction>{};
    var cursor = before;
    var more = false;
    for (var i = 0; i <= maxPages; i++) {
      final page = await client.transactions.list(
        network: network?.id,
        convert: 'USD',
        limit: limit,
        before: cursor,
      );
      for (final tx in page.where(isMine)) {
        matches[tx.id.isNotEmpty ? tx.id : '${tx.network}:${tx.hash}'] = tx;
      }
      // The native cursor disambiguates transactions with equal timestamps.
      final next = page.lastOrNull?.cursor;
      more = page.length >= limit && next != null && next != cursor;
      cursor = next;
      if (!more || matches.length >= limit) break;
    }
    return TransactionHistoryPage(matches.values.toList(), cursor, more);
  }

  /// Cache of curated-token lists keyed by chainKey
  /// (`"<type>.<chainId>"`). `listCurated` is local but still pays
  /// JSON-decode cost on every call, and the list is stable within a
  /// session.
  final Map<String, List<CuratedToken>> _curatedCache = {};

  /// Search libwallet's embedded curated-token registry by
  /// case-insensitive substring match on symbol, name, or address,
  /// with verified matches before other matches.
  /// Purely local — no RPC, no third-party HTTP. Backed by the
  /// vetted per-chain list libwallet ships (Jupiter verified list
  /// for Solana, Uniswap default list for EVM, etc.).
  ///
  /// [network] defaults to the active wallet's current network's
  /// chainKey. If no network is loaded yet, returns an empty list.
  Future<List<TokenSearchResult>> searchCuratedTokens(
    String query, {
    String? network,
    int limit = 20,
  }) async {
    if (query.trim().isEmpty || limit <= 0) return const [];
    final chainKey = network ?? _curatedChainKey();
    if (chainKey == null) return const [];
    return rankCuratedTokenMatches(await _loadCurated(chainKey), query, limit);
  }

  @visibleForTesting
  static List<TokenSearchResult> rankCuratedTokenMatches(
    Iterable<CuratedToken> tokens,
    String query,
    int limit,
  ) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty || limit <= 0) return const [];
    final verified = <CuratedToken>[];
    final other = <CuratedToken>[];
    for (final t in tokens) {
      if (t.symbol.toLowerCase().contains(q) ||
          t.name.toLowerCase().contains(q) ||
          t.address.toLowerCase().contains(q)) {
        if (_isCuratedTokenVerified(t)) {
          verified.add(t);
          if (verified.length == limit) break;
        } else if (other.length < limit) {
          other.add(t);
        }
      }
    }
    return [
      for (final t in [...verified, ...other.take(limit - verified.length)])
        TokenSearchResult(
          mint: t.address,
          name: t.name,
          symbol: t.symbol,
          imageUrl: t.logoUri.isEmpty ? null : t.logoUri,
          decimals: t.decimals,
          verified: t.verified,
        ),
    ];
  }

  Future<Set<String>> verifiedCuratedTokenAddresses({String? network}) async {
    final chainKey = network ?? _curatedChainKey();
    if (chainKey == null) return const {};
    return {
      for (final token in await _loadCurated(chainKey))
        if (token.verified) token.address,
    };
  }

  Future<Map<String, String>> curatedTokenLogos({
    required String network,
  }) async => {
    for (final token in await _loadCurated(network))
      if (token.logoUri.isNotEmpty) token.address.toLowerCase(): token.logoUri,
  };

  /// libwallet 0.5.9: the token's issuer is identified and confirmed.
  static bool _isCuratedTokenVerified(CuratedToken token) => token.verified;

  String? _curatedChainKey() {
    final n = _currentNetwork;
    if (n == null) return null;
    return '${n.type.name}.${n.chainId}';
  }

  Future<List<CuratedToken>> _loadCurated(String chainKey) async {
    final cached = _curatedCache[chainKey];
    if (cached != null) return cached;
    try {
      final client = await _getClient();
      final list = await client.tokens.listCurated(chainKey);
      _curatedCache[chainKey] = list;
      return list;
    } catch (e) {
      debugPrint('listCurated($chainKey) failed: $e');
      return const [];
    }
  }

  /// Fetch on-chain history into LibWallet's local transaction table.
  /// Re-selecting an unchanged account does not reliably trigger this sweep.
  bool _historyBackfillFailed = false;
  bool get historyBackfillFailed => _historyBackfillFailed;

  Future<void> kickHistoryBackfill() async {
    _historyBackfillFailed = false;
    if (accountId == null) {
      debugPrint('[txhist] kickHistoryBackfill: no accountId, skipping');
      return;
    }
    try {
      final client = await ensureClient();
      final result = await client.transactions.backfill();
      debugPrint('[txhist] Transaction:backfill: $result');
    } catch (e) {
      debugPrint('[txhist] kickHistoryBackfill failed: $e');
      _historyBackfillFailed = true;
    }
  }

  /// Compute the max sendable amount (accounting for fees + rent).
  Future<MaxSendableResult> maxSendable({String? asset, String? to}) async {
    final client = await ensureClient();
    final source = accountId;
    for (var attempt = 0; ; attempt++) {
      try {
        return await client.transactions
            .maxSendable(from: source, asset: asset, to: to)
            .timeout(const Duration(seconds: 10));
      } catch (error) {
        final message = error.toString().toLowerCase();
        final transient =
            message.contains('resource temporarily unavailable') ||
            message.contains('os error 35');
        if (!transient || attempt >= 2) rethrow;
        await Future<void>.delayed(Duration(milliseconds: 200 * (attempt + 1)));
      }
    }
  }

  static const _prefsAutoBackupAt = 'libw_auto_backup_at';
  static const _autoBackupFileName = 'tibane_wallet_autobackup.json';
  AutoBackupStore? _backupStore;
  Future<AutoBackupStore> _autoBackupStore() async {
    final file = await _autoBackupFile();
    return _backupStore ??= AutoBackupStore(file);
  }

  Future<String?> _activeBackupGroupId() async {
    final id = walletId;
    if (id == null) return null;
    final groups = await WalletGroupStore.read();
    return groups[id] ?? id;
  }

  Future<List<AutoBackupEntry>> listAutoBackups() async =>
      (await _autoBackupStore()).read();
  Future<AutoBackupEntry?> _selectedAutoBackup(String? backupId) async {
    final entries = await listAutoBackups();
    final id = backupId ?? await _activeBackupGroupId();
    return entries.where((e) => e.id == id).firstOrNull ??
        (id == null ? entries.firstOrNull : null);
  }

  /// Path to the auto-backup file inside the app's documents directory.
  /// On iOS this directory is auto-backed up via the system iCloud Backup
  /// setting; on Android via Google Auto Backup when allowBackup=true.
  Future<File> _autoBackupFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/$_autoBackupFileName');
  }

  /// Write an encrypted copy of the wallet to the app's auto-backed-up
  /// documents directory. Returns the timestamp on success, or null on
  /// failure (with [_error] populated).
  ///
  /// On iOS this file is uploaded to iCloud Backup when the user has
  /// "iCloud Backup" enabled for the device. On Android it's included in
  /// Google Auto Backup if the app's allowBackup flag is set. No extra
  /// entitlements are needed — only the device-level backup setting.
  ///
  /// [forWalletId] backs up that wallet's group instead of the active one,
  /// for a key change that finished after the user switched wallets.
  Future<DateTime?> writeAutoBackup(
    String password, {
    String? forWalletId,
  }) async {
    try {
      final groups = await WalletGroupStore.read();
      final anchor = forWalletId ?? walletId;
      if (anchor == null) throw StateError('No wallet to export');
      final groupId = groups[anchor] ?? anchor;
      final client = await ensureClient();
      final all = await client.wallets.list();
      final targets = all
          .where(
            (w) =>
                (w.id == anchor || groups[w.id] == groupId) &&
                w.keys.any((k) => k.isPassword),
          )
          .map((w) => w.id)
          .toSet();
      final json = await exportBackupJson(password, walletIds: targets);
      final now = DateTime.now();
      final name = forWalletId == null
          ? walletName
          : all.where((w) => w.id == anchor).firstOrNull?.name;
      await (await _autoBackupStore()).put(
        AutoBackupEntry(
          id: groupId,
          name: (name == null || name.isEmpty) ? groupId : name,
          updated: now,
          bundle: json,
        ),
      );
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefsAutoBackupAt, now.toIso8601String());
      notifyListeners();
      return now;
    } catch (e) {
      _error = 'Auto-backup failed: $e';
      debugPrint(_error);
      notifyListeners();
      return null;
    }
  }

  /// Timestamp of the last successful auto-backup, or null if none yet.
  Future<DateTime?> lastAutoBackup({String? backupId}) async =>
      (await _selectedAutoBackup(backupId))?.updated;

  /// Read the JSON content of the auto-backup file, or null if it's not
  /// present (e.g. fresh install on a device that hasn't restored yet).
  Future<String?> readAutoBackup({String? backupId}) async {
    try {
      return (await _selectedAutoBackup(backupId))?.bundle;
    } catch (e) {
      _error = 'Read auto-backup failed: $e';
      notifyListeners();
      return null;
    }
  }

  /// Delete the on-disk auto-backup file and clear the recorded timestamp.
  /// Useful for "stop backing up" / "wipe local copy" flows.
  Future<void> clearAutoBackup({String? backupId}) async {
    final entry = await _selectedAutoBackup(backupId);
    if (entry != null) await (await _autoBackupStore()).remove(entry.id);
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefsAutoBackupAt);
    notifyListeners();
  }

  /// Best-effort: re-write the auto-backup with the cached password so the
  /// iCloud / Google copy stays current after a key-material change (password
  /// change, device- or 2FA-share rotation). Only runs when auto-backup is
  /// already enabled (the user has backed up at least once) — it never
  /// auto-enrolls a wallet. No-op when locked; never throws (writeAutoBackup
  /// swallows its own errors).
  Future<void> _maybeAutoBackup({String? password, String? forWalletId}) async {
    final pw = password ?? _password;
    if (pw == null) return; // locked — can't export
    String? backupId;
    if (forWalletId != null) {
      final groups = await WalletGroupStore.read();
      backupId = groups[forWalletId] ?? forWalletId;
    }
    // Auto-backup not enabled for that group.
    if (await lastAutoBackup(backupId: backupId) == null) return;
    await writeAutoBackup(pw, forWalletId: forWalletId);
  }

  /// Export the connected wallet's backup bundle as a pretty-printed JSON
  /// string. Re-validates the supplied [password] before exporting; throws
  /// `StateError` on bad password or missing wallet state.
  Future<String> exportBackupJson(
    String password, {
    Set<String>? walletIds,
  }) async {
    final walletId = _walletId;
    final targets = Set<String>.of(walletIds ?? {?walletId});
    if (targets.isEmpty) {
      throw StateError('No wallet to export');
    }
    final client = await ensureClient();
    // Verify the entire selection before exporting anything. Never silently
    // omit a technical wallet that cannot be restored with this password.
    for (final id in targets) {
      final wallet = await client.wallets.get(id);
      if (!wallet.keys.any((key) => key.isPassword)) {
        throw StateError('private_key_wallet_backup_unavailable');
      }
      final check = await _verifyWalletPassword(
        client,
        wallet: wallet,
        password: password,
      );
      // A backup is what an attacker would brute-force: re-seal PBKDF2-era
      // Password shares first so the file only holds Argon2id ones.
      if (check.needsKdfUpgrade) {
        await _upgradePasswordKdf(client, wallet, password);
        _kdfChecked.add(id);
      }
    }
    final files = <String, Map<String, dynamic>>{};
    for (final id in targets) {
      final entries = await client.wallets.backup(id);
      if (entries.isEmpty) throw StateError('Wallet backup is empty');
      for (final entry in entries) {
        final json = entry.toJson();
        final previous = files[entry.filename];
        if (previous != null && previous['data'] != json['data']) {
          throw StateError('Conflicting wallet backup filenames');
        }
        files[entry.filename] = json;
      }
    }
    final groups = await WalletGroupStore.read();
    return const JsonEncoder.withIndent('  ').convert([
      ...files.values,
      if (targets.any(groups.containsKey))
        {
          'filename': walletGroupManifest,
          'data': jsonEncode({
            for (final id in targets)
              if (groups[id] != null && targets.contains(groups[id]))
                id: groups[id],
          }),
        },
    ]);
  }

  /// Restore a wallet from a previously exported backup JSON. The password
  /// must match the original wallet's password. On success the restored wallet
  /// is ADDED (multi-wallet) and becomes the active in-app wallet; any
  /// previously-active wallet stays in the list (switchable via the account
  /// switcher) — its per-wallet device share is untouched, since restore never
  /// writes the keystore.
  ///
  /// Returns true on success. Note: the original device-share private key
  /// is not part of the backup — after import, signing flows will require
  /// re-establishing a fresh device share via reshare (out of scope here).
  Future<bool> importFromBackup({
    required String backupJson,
    required String password,
  }) async {
    if (_connecting) return false;
    final previous = (
      wallet: _walletId,
      account: _accountId,
      address: _publicKey,
      name: _walletName,
      storeId: _storeKeyId,
      remoteId: _remoteKeyId,
      passwordId: _passwordKeyId,
      password: _password,
      secret: _storeKeyPriv,
      network: _currentNetwork,
    );
    var activated = false;
    _connecting = true;
    _error = null;
    notifyListeners();
    Wallet? restored;
    LibwalletClient? client;
    Set<String> addedIds = {};
    try {
      client = await ensureClient();
      final result = await restoreValidatedBackup(
        client: client,
        bundle: BackupBundle.decode(backupJson),
        password: password,
        createValidationClient: createBackupValidationClient,
        verifyPassword: (c, w, pw) =>
            _verifyWalletPassword(c, wallet: w, password: pw),
      );
      restored = result.wallet;
      final account = result.account;
      addedIds = result.addedIds;
      final oldGroups = await WalletGroupStore.read();
      await WalletGroupStore.merge({
        for (final entry in result.groups.entries)
          if (!oldGroups.containsKey(entry.key)) entry.key: entry.value,
      });
      if (_walletId != previous.wallet || _accountId != previous.account) {
        throw StateError('wallet_operation_changed');
      }

      final keyIds = _extractKeyIdsByType(restored);
      final passwordKeyId = keyIds['Password'];
      if (passwordKeyId == null) {
        throw StateError('Restored wallet has no Password share');
      }
      activated = true;
      final type = account.type == 'solana'
          ? NetworkType.solana
          : account.type == 'bitcoin'
          ? NetworkType.bitcoin
          : NetworkType.evm;
      final current = _currentNetwork;
      final networks = await client.networks.list(testNet: false);
      final candidates = networks.where((n) => n.type == type).toList();
      if (candidates.isEmpty) {
        throw StateError('No supported network for restored account');
      }
      final preferred = candidates.firstWhere(
        (n) => type == NetworkType.evm
            ? n.chainId == '1'
            : type == NetworkType.bitcoin
            ? n.chainId == 'bitcoin'
            : n.chainId == 'mainnet',
        orElse: () => candidates.first,
      );
      final network = current?.type == type ? current! : preferred;
      await client.networks.setCurrent(network.id);
      _currentNetwork = network;
      await client.accounts.setCurrent(account.id);
      _walletId = restored.id;
      _accountId = account.id;
      _publicKey = account.address;
      _walletName = restored.name.isNotEmpty ? restored.name : 'In-app wallet';
      _storeKeyId = keyIds['StoreKey'];
      _remoteKeyId = keyIds['RemoteKey'];
      _passwordKeyId = passwordKeyId;
      _password = addedIds.contains(restored.id) ? password : null;
      _storeKeyPriv = null;

      // Cross-device imports leave _storeKeyPriv null intentionally —
      // the device-share Keychain/Keystore entry from the source
      // device doesn't transfer. First unlock on this device will
      // detect the gap and route the user through the 2FA recovery
      // screen, which runs `_resharedDeviceShare` to mint a fresh
      // device share locally.

      final prefs = await SharedPreferences.getInstance();
      await _clearActivePrefs();
      await prefs.setString(_prefsWalletId, _walletId!);
      await prefs.setString(_prefsAccountId, _accountId!);
      await prefs.setString(_prefsAddress, _publicKey!);
      await prefs.setString(_prefsName, _walletName!);
      if (_storeKeyId != null) {
        await prefs.setString(_prefsStoreKeyId, _storeKeyId!);
      }
      if (_remoteKeyId != null) {
        await prefs.setString(_prefsRemoteKeyId, _remoteKeyId!);
      }
      await prefs.setString(_prefsPasswordKeyId, _passwordKeyId!);
      await WalletExportPolicy.recordBackupImports(addedIds);
      notifyListeners();
      unawaited(upgradePasswordKdfInBackground(password));
      return true;
    } catch (e) {
      // Clean up any wallet that landed in libwallet's local store before
      // a downstream check failed — otherwise a retry sees stale "new"
      // wallets and may pick the wrong one.
      var cleanupFailed = e is BackupRollbackIncomplete;
      if (client != null) {
        for (final id in addedIds) {
          try {
            await client.wallets.delete(id);
            await WalletExportPolicy.forget({id});
          } catch (cleanupErr) {
            cleanupFailed = true;
            debugPrint('Import cleanup failed: $cleanupErr');
          }
        }
      }
      if (activated) {
        _walletId = previous.wallet;
        _accountId = previous.account;
        _publicKey = previous.address;
        _walletName = previous.name;
        _storeKeyId = previous.storeId;
        _remoteKeyId = previous.remoteId;
        _passwordKeyId = previous.passwordId;
        _password = previous.password;
        _storeKeyPriv = previous.secret;
        _currentNetwork = previous.network;
        try {
          if (client != null && previous.account != null) {
            await client.accounts.setCurrent(previous.account!);
          }
          if (client != null && previous.network != null) {
            await client.networks.setCurrent(previous.network!.id);
          }
          await _persistActivePointer();
        } catch (_) {
          cleanupFailed = true;
        }
      }
      _error = cleanupFailed
          ? 'backup_rollback_incomplete'
          : 'Import failed: $e';
      debugPrint(_error);
      notifyListeners();
      return false;
    } finally {
      _connecting = false;
      notifyListeners();
    }
  }

  @visibleForTesting
  Future<LibwalletClient> createBackupValidationClient(String path) async =>
      LibwalletClient.initialize(path);

  /// Simulate a send (transfer) without broadcasting. Returns the
  /// [TransactionSimulation] for use in an approval-sheet review step:
  /// expected balance changes, recipient_new_account warnings, etc. The
  /// wallet doesn't need to be unlocked — simulation requires no key
  /// material.
  Future<TransactionSimulation> simulateSend({
    required String to,
    required Amount amount,
    String? asset,
    MaxSendableResult? maxPlan,
  }) async {
    final client = await ensureClient();
    final resolvedAsset = await _resolveAssetKey(client, asset);
    final network = currentNetwork ?? await client.networks.getCurrent();
    final source = accountId;
    if (source == null) throw StateError('No account selected');
    final sender = network.type == NetworkType.evm
        ? (await client.accounts.get(source)).address
        : (publicKey ?? '');
    final tx = buildSendTransaction(
      network: network,
      accountId: source,
      senderAddress: sender,
      recipient: to,
      amount: amount,
      asset: resolvedAsset,
      simulation: true,
      maxPlan: maxPlan,
    );
    // LibWallet builds and simulates the transfer. Never approve a preview
    // when simulation fails; the send screen must surface that failure.
    final simulation = await _simulateSendPreview(client, tx, network, source);
    if (network.type != NetworkType.solana ||
        !simulation.willRevert ||
        !(simulation.revertReason?.contains('IncorrectProgramId') ?? false)) {
      return simulation;
    }
    final prefix = 'solana.${network.chainId}.';
    if (!resolvedAsset.startsWith(prefix)) return simulation;
    final mint = resolvedAsset.substring(prefix.length);
    if (mint.isEmpty || mint == 'NATIVE') return simulation;

    // LibWallet builds from the registered program. Repair stale metadata
    // only when the mint lookup confirms a different program on this network.
    try {
      final registered = (await client.tokens.list(search: mint))
          .where(
            (token) => token.address == mint && token.network == network.id,
          )
          .firstOrNull;
      if (registered == null) return simulation;
      final discovered = await client.tokens.discover(
        network: network.id,
        address: mint,
      );
      if (discovered.address != mint ||
          !_isSolanaTokenType(discovered.type) ||
          discovered.type == registered.type ||
          discovered.decimals != amount.exp ||
          registered.decimals != discovered.decimals) {
        return simulation;
      }
      await client.tokens.update(registered.id, type: discovered.type);
    } catch (e) {
      debugPrint('[send] Unable to verify registered Solana token program: $e');
      return simulation;
    }
    return _simulateSendPreview(client, tx, network, source);
  }

  Future<TransactionSimulation> _simulateSendPreview(
    LibwalletClient client,
    UnsignedTransaction tx,
    Network network,
    String sourceAccount,
  ) async {
    for (var attempt = 0; ; attempt++) {
      if (sourceAccount != accountId ||
          (currentNetwork != null && currentNetwork!.id != network.id)) {
        throw StateError('wallet_operation_changed');
      }
      WalletError failure;
      try {
        final result = await client.transactions.simulate(tx);
        final reason = result.revertReason;
        if (network.type != NetworkType.solana ||
            !result.willRevert ||
            result.logs != null ||
            result.unitsConsumed != null ||
            reason == null ||
            !_isTransientSimulationRpcError(reason)) {
          return result;
        }
        // LibWallet can encode a failed RPC read as willRevert instead of
        // throwing. That only says the node never completed the simulation.
        failure = WalletError.sendSimulationRpcUnavailable(raw: reason);
      } on LibwalletException catch (error) {
        if (network.type != NetworkType.solana ||
            !_isTransientSimulationRpcError(error.message)) {
          rethrow;
        }
        failure = WalletError.sendSimulationRpcUnavailable(
          raw: error.toString(),
          code: error.code,
        );
      }
      if (attempt >= 2) throw failure;
      // Never retry approval, signing, broadcast or an actual chain reject.
      await Future<void>.delayed(Duration(milliseconds: 300 * (attempt + 1)));
    }
  }

  static bool _isTransientSimulationRpcError(String reason) {
    final message = reason.trim().toLowerCase().replaceFirst('env error: ', '');
    if (const [
      'certificate',
      'tls',
      'ssl',
      'handshake',
    ].any(message.contains)) {
      return false;
    }
    const transportFailures = [
      'connection reset',
      'connection refused',
      'connection closed',
      'unexpected end of response',
      'unexpected eof',
      'temporarily unavailable',
      'service unavailable',
      'server unavailable',
      'broken pipe',
      'timed out',
      'timeout',
      'bad gateway',
      'gateway timeout',
    ];
    final rpcFailure =
        message.contains('rpc ') &&
        (message.contains('request failed:') || message.contains(' error:'));
    final httpUnavailable = RegExp(
      r'\b(?:http(?: status(?: code)?)?[: ]+|status(?: code)?[: ]+)(?:502|503|504)\b',
    ).hasMatch(message);
    if (!rpcFailure) {
      return transportFailures.any(message.startsWith) ||
          (httpUnavailable && message.startsWith('http'));
    }
    return transportFailures.any(message.contains) || httpUnavailable;
  }

  // ------------------------------------------------------------------
  // Per-transaction (lockless) signing (ATONLINE_PARITY §4.3 / §3.2). Every in-app
  // send/sign collects shares per call via the sign sheet (the *WithKeys
  // methods) — it never touches a cached session.
  // ------------------------------------------------------------------

  /// Fetch the current wallet record (its key shares + threshold) for the
  /// per-transaction sign sheet. Null when no in-app wallet exists.
  Future<Wallet?> currentWallet() async {
    if (_walletId == null) return null;
    final client = await _getClient();
    return client.wallets.get(_walletId!);
  }

  Future<List<Wallet>> normalBiometricWallets() async {
    final id = walletId;
    if (id == null) return const [];
    final client = await _getClient();
    final wallets = await client.wallets.list();
    final selected = wallets.where((w) => w.id == id).firstOrNull;
    if (selected == null || !supportsNormalWalletBiometrics(selected)) {
      return const [];
    }
    if (!isNormalMnemonicWallet(selected)) return [selected];
    final groups = await WalletGroupStore.read();
    final group = groups[id];
    return [
      for (final wallet in wallets)
        if (isNormalMnemonicWallet(wallet) &&
            (wallet.id == id || (group != null && groups[wallet.id] == group)))
          wallet,
    ];
  }

  Future<void> enableNormalWalletBiometrics({
    String? password,
    required NormalBiometricPrompt prompt,
  }) async {
    final source = signingContext;
    final targets = await normalBiometricWallets();
    if (targets.isEmpty) throw const NormalBiometricUnavailable();
    final client = await _getClient();
    final credentials = <Wallet, String>{};
    for (final wallet in targets) {
      if (isNormalMnemonicWallet(wallet)) {
        if (password == null || password.isEmpty) {
          throw StateError('Wrong password');
        }
        await _verifyWalletPassword(client, wallet: wallet, password: password);
        credentials[wallet] = password;
      } else {
        final secret = await readStoreKeyPrivateForWallet(
          wallet.id,
          wallet.keys.single,
        );
        if (secret == null || secret.isEmpty) {
          throw const NormalBiometricUnavailable();
        }
        credentials[wallet] = secret;
      }
    }
    if (source != signingContext) throw StateError('wallet_operation_changed');
    await normalWalletBiometrics.enable(credentials, prompt);
    notifyListeners();
  }

  Future<bool> disableNormalWalletBiometrics(String reason) async {
    final source = signingContext;
    final targets = await normalBiometricWallets();
    if (source != signingContext || targets.isEmpty) return false;
    final disabled = await normalWalletBiometrics.disable(
      targets.map((w) => w.id),
      reason,
    );
    notifyListeners();
    return disabled;
  }

  /// Resolve [storeKey]'s private share via the §3.2 fallback chain — used by
  /// the sign sheet and by any not-yet-migrated wallet:
  ///   1. `biometric_storage` (post-migration / biometric-created wallets),
  ///   2. the no-auth OS keystore copy (no password),
  ///   3. the password-encrypted recovery blob ([password] required, D8).
  /// Returns null when none of the three holds it (caller → 2FA recovery, §4.8).
  Future<String?> readStoreKeyPrivate(
    WalletKey storeKey, {
    String? password,
  }) async {
    final walletId = _walletId;
    if (walletId == null) return null;
    return readStoreKeyPrivateForWallet(walletId, storeKey, password: password);
  }

  Future<String?> readStoreKeyPrivateForWallet(
    String walletId,
    WalletKey storeKey, {
    String? password,
  }) async {
    // 1. biometric-gated copy (triggers a biometric prompt; null on cancel /
    //    when there's no entry — Phase-1 wallets aren't here yet).
    try {
      final bio = await Biometric.askSecuredKey(storeKey.key);
      if (bio != null && bio.isNotEmpty) return bio;
    } catch (e) {
      debugPrint('readStoreKeyPrivate biometric: $e');
    }
    // 2. no-auth OS keystore copy (no password needed).
    final noAuth = await _keystore.readDeviceShare(
      walletId: walletId,
      password: null,
    );
    if (noAuth != null) return noAuth;
    // 3. password-encrypted recovery blob — needs the typed password.
    if (password != null) {
      return _keystore.readDeviceShare(walletId: walletId, password: password);
    }
    return null;
  }

  /// Send SOL or an SPL token using pre-collected per-transaction [keys] (from
  /// the sign sheet) instead of the cached session. Mirrors [send] but needs
  /// no app-level unlock. Returns the broadcast transaction.
  Future<Transaction> sendWithKeys({
    required String to,
    required Amount amount,
    required TransactionSimulation reviewed,
    String? asset,
    required List<SigningKey> keys,
    MaxSendableResult? maxPlan,
    String? expectedAccountId,
    String? expectedNetworkId,
  }) async {
    _checkSigningAuthorization(keys);
    final source = accountId;
    if (source == null ||
        (expectedAccountId != null && source != expectedAccountId)) {
      throw StateError('wallet_operation_changed');
    }
    final client = await ensureClient();
    final resolvedAsset = await _resolveAssetKey(client, asset);
    final network = currentNetwork ?? await client.networks.getCurrent();
    if (expectedNetworkId != null && network.id != expectedNetworkId) {
      throw StateError('wallet_operation_changed');
    }
    final sender = network.type == NetworkType.evm
        ? (await client.accounts.get(source)).address
        : (publicKey ?? '');
    final tx = buildSendTransaction(
      network: network,
      accountId: source,
      senderAddress: sender,
      recipient: to,
      amount: amount,
      asset: resolvedAsset,
      simulation: false,
      reviewed: reviewed,
      maxPlan: maxPlan,
    );
    await client.transactions.validate(tx);
    return client.transactions.signAndSendSimple(tx, keys: keys);
  }

  Future<Transaction> revokeAllowanceWithKeys({
    required AllowanceRevocation reviewed,
    required List<SigningKey> keys,
    required bool Function() isCurrent,
  }) async {
    final client = await ensureClient();
    if (!isCurrent() ||
        !reviewed.canSign ||
        _signingContexts[keys] != signingContext ||
        allowanceScope(accountId, publicKey, currentNetwork) !=
            reviewed.scope) {
      throw StateError('wallet_operation_changed');
    }
    return client.transactions.signAndSendSimple(
      reviewed.transaction,
      keys: keys,
    );
  }

  /// Sign [message] with pre-collected per-transaction [keys] (from the sign
  /// sheet). Lockless analogue of [signMessage] — no app-level unlock.
  Future<Uint8List?> signMessageWithKeys(
    Uint8List message,
    List<SigningKey> keys,
  ) async {
    if (_accountId == null) return null;
    try {
      _checkSigningAuthorization(keys);
      final client = await _getClient();
      final result = await client.accounts.signMessage(
        _accountId!,
        message: message,
        keys: keys.map((k) => k.toJson()).toList(),
        mode: 'solana',
      );
      return base58Decode(result.signature);
    } catch (e) {
      _error = 'Message signing failed: $e';
      debugPrint(_error);
      notifyListeners();
      return null;
    }
  }

  /// Sign (only) each tx with pre-collected [keys]. Lockless analogue of
  /// [signTransactions] — collect the keys ONCE and reuse across the batch.
  Future<List<Uint8List?>> signTransactionsWithKeys(
    List<Uint8List> transactions,
    List<SigningKey> keys,
  ) async {
    final source = accountId;
    if (source == null) throw StateError('No account selected');
    _checkSigningAuthorization(keys);
    final client = await ensureClient();
    final keyMaps = keys.map((k) => k.toJson()).toList();
    final out = <Uint8List?>[];
    for (final tx in transactions) {
      try {
        _checkSigningAuthorization(keys);
        final signed = await client.accounts.signTransaction(
          source,
          transaction: tx,
          keys: keyMaps,
        );
        out.add(signed);
      } catch (e) {
        _error = 'Transaction signing failed: $e';
        notifyListeners();
        rethrow;
      }
    }
    return out;
  }

  /// Sign + broadcast each tx with pre-collected [keys]. Lockless analogue of
  /// [signAndSendTransactions] — collect the keys ONCE and reuse across the
  /// batch.
  Future<List<String?>> signAndSendTransactionsWithKeys(
    List<Uint8List> transactions,
    List<SigningKey> keys,
  ) async {
    final source = accountId;
    if (source == null) throw StateError('No account selected');
    _checkSigningAuthorization(keys);
    final client = await ensureClient();
    final keyMaps = keys.map((k) => k.toJson()).toList();
    final out = <String?>[];
    for (final tx in transactions) {
      try {
        _checkSigningAuthorization(keys);
        final sig = await client.accounts.signAndSendTransaction(
          source,
          transaction: tx,
          keys: keyMaps,
        );
        out.add(sig);
      } catch (e) {
        _error = 'Transaction submission failed: $e';
        notifyListeners();
        final submitted = out.whereType<String>().toList();
        if (submitted.isNotEmpty) throw PartialBroadcastException(submitted, e);
        rethrow;
      }
    }
    return out;
  }

  /// Resolve the canonical asset key for a transfer. SPL transfers pass an
  /// explicit `solana.mainnet.<mint>` key; native SOL passes null, which
  /// libwallet's `validate` rejects ("asset is required"), so fill in the
  /// network's native key `<type>.<chainId>.NATIVE` (e.g. solana.mainnet.NATIVE).
  Future<String> _resolveAssetKey(LibwalletClient client, String? asset) async {
    if (asset != null && asset.isNotEmpty) return asset;
    final net = _currentNetwork ?? await client.networks.getCurrent();
    _currentNetwork = net;
    return '${net.type.name}.${net.chainId}.NATIVE';
  }

  // ------------------------------------------------------------------
  // Device transfer — RECEIVE side (this device = the new phone)
  // ------------------------------------------------------------------

  /// Receive a wallet pushed from another device over libwallet's
  /// device-transfer channel. [pairingCode] is the raw
  /// `tibane://device-transfer?…` string scanned from the OLD device's QR.
  ///
  /// Blocks (up to ~2 min) while the old device's user confirms; on success
  /// the wallet — including its StoreKey device share — lands in libwallet's
  /// local store (so it appears in `client.wallets.list()`) and the share is
  /// held in the PENDING slot. The active wallet is untouched: a received
  /// wallet is ADDED, never swapped in. Call [activateAfterTransfer] with the
  /// wallet password to validate it, persist its per-wallet device share, and
  /// (optionally) make it active.
  ///
  /// Returns true on success. On failure [error] carries a friendly message.
  Future<bool> importViaDeviceTransfer(String pairingCode) async {
    if (hasPendingTransfer) {
      _error = 'A received wallet is already awaiting its password.';
      notifyListeners();
      return false;
    }
    _connecting = true;
    _error = null;
    notifyListeners();
    DeviceTransferImportResult? result;
    LibwalletClient? client;
    try {
      client = await _getClient();
      // Blocks until the old device confirms (or a coded error fires).
      result = await client.wallets.importFromDevice(pairingCode);

      final wallet = await client.wallets.get(result.walletId);
      final keyIds = _extractKeyIdsByType(wallet);
      // Acceptance gate (curve / required shares / device share present).
      final storeKeyId = validateTransferAcceptance(
        curve: wallet.curve,
        keyIdsByType: keyIds,
        deviceShareKeyIds: result.deviceShares
            .map((d) => d.walletKeyId)
            .toSet(),
      );
      final passwordKeyId = keyIds['Password']!; // validated non-null above
      // The transferred device share must belong to this wallet's StoreKey
      // (guaranteed present by validateTransferAcceptance above).
      final share = result.deviceShares.firstWhere(
        (d) => d.walletKeyId == storeKeyId,
      );
      // The StoreKey's public keys the biometric entry (Atonline convention).
      final storeKeyPub = wallet.keys.firstWhere((k) => k.id == storeKeyId).key;

      final accounts = (await client.accounts.list(
        wallet: wallet.id,
      )).where((a) => a.wallet == wallet.id).toList();
      Account? account;
      for (final a in accounts) {
        if (a.type == 'solana') {
          account = a;
          break;
        }
      }
      // Accounts aren't part of the transfer — derive one at index 0 if the
      // wallet arrived without a Solana account (mirrors create).
      account ??= await client.accounts.create(
        name: 'Solana',
        wallet: wallet.id,
        type: 'solana',
        index: 0,
      );

      // Stash what activate needs in the PENDING slot — active wallet stays
      // put. The account was derived above so switchWallet can resolve it.
      _pendingWalletId = wallet.id;
      _pendingName = wallet.name.isNotEmpty ? wallet.name : 'In-app wallet';
      _pendingPasswordKeyId = passwordKeyId;
      _pendingStoreKeyPriv = share.privateKey;
      _pendingStoreKeyPub = storeKeyPub;
      notifyListeners();
      return true;
    } catch (e) {
      // Roll back any wallet that landed locally before a downstream check
      // failed, and clear partial pending state.
      if (result != null && client != null) {
        try {
          await client.wallets.delete(result.walletId);
        } catch (cleanupErr) {
          debugPrint('Device-transfer cleanup failed: $cleanupErr');
        }
      }
      _clearPendingTransfer();
      _error = friendlyTransferError(e);
      debugPrint('[device-transfer] failed: $e');
      notifyListeners();
      return false;
    } finally {
      _connecting = false;
      notifyListeners();
    }
  }

  /// Finish a device transfer started by [importViaDeviceTransfer]: validate
  /// the wallet [password], persist the transferred device share under the
  /// NEW wallet's id (per-wallet keystore), and — when [makeActive] is true
  /// (or this is the only wallet) — switch to it. When [makeActive] is false
  /// the wallet is left in the list, unlockable later, and the active wallet
  /// is unchanged. Returns true once the wallet is added.
  Future<bool> activateAfterTransfer(
    String password, {
    required bool makeActive,
  }) async {
    final walletId = _pendingWalletId;
    final passwordKeyId = _pendingPasswordKeyId;
    final storeKeyPriv = _pendingStoreKeyPriv;
    final storeKeyPub = _pendingStoreKeyPub;
    if (walletId == null ||
        passwordKeyId == null ||
        storeKeyPriv == null ||
        storeKeyPub == null) {
      _error = 'No transferred wallet to activate';
      debugPrint('[device-transfer] activate: $_error');
      notifyListeners();
      return false;
    }
    try {
      final client = await _getClient();
      try {
        // Validate the password against the Password share without signing.
        final wallet = await client.wallets.get(walletId);
        await _verifyWalletPassword(client, wallet: wallet, password: password);
      } on StateError catch (e) {
        _error = 'Wrong password for this wallet';
        debugPrint(
          '[device-transfer] activate: password validation failed: $e',
        );
        notifyListeners();
        return false;
      }
      // Persist the transferred device share under the NEW wallet's id with the
      // same Atonline custody as a created/rotated wallet: biometric-first (so the
      // imported wallet also prompts on sign) + the D8 blob; else no-auth. Keyed
      // per-wallet, so it never touches the active wallet's share.
      final persisted = await _persistFreshStoreKey(
        walletId: walletId,
        priv: storeKeyPriv,
        pub: storeKeyPub,
        password: password,
      );
      if (!persisted) {
        _error = 'Could not save the transferred wallet key on this device.';
        debugPrint('[device-transfer] activate: persist verify failed');
        notifyListeners();
        return false;
      }
      final hadActive = hasWallet;
      _clearPendingTransfer();
      // Promote to active when asked, or unconditionally when this is the
      // first/only wallet (nothing else to keep active). Reuses the tested
      // switchWallet path, which loads the just-written per-wallet share,
      // re-validates the password, and persists the active pointer.
      if (makeActive || !hadActive) {
        final res = await switchWallet(walletId, password: password);
        if (res != SwitchResult.ok) {
          _error =
              'Wallet added, but activating it failed. '
              'open it from the wallet list.';
          debugPrint(
            '[device-transfer] activate: switchWallet returned $res '
            '(wallet $walletId added but not made active)',
          );
          notifyListeners();
          return true; // the wallet IS added; activation is best-effort
        }
      }
      notifyListeners();
      return true;
    } catch (e) {
      _error = 'Could not activate wallet: $e';
      debugPrint(_error);
      notifyListeners();
      return false;
    }
  }

  /// Discard a wallet received via [importViaDeviceTransfer] that was never
  /// activated (no password entered). Deletes it from libwallet's local store
  /// and clears the pending state, so a cancelled transfer leaves nothing
  /// behind. No-op unless a pending un-activated transfer exists. The active
  /// wallet is never touched.
  Future<void> abandonPendingTransfer() async {
    final id = _pendingWalletId;
    if (id == null) return;
    _clearPendingTransfer();
    try {
      final client = await _getClient();
      await client.wallets.delete(id);
    } catch (e) {
      debugPrint('abandonPendingTransfer cleanup failed: $e');
    }
    notifyListeners();
  }

  void _clearPendingTransfer() {
    _pendingWalletId = null;
    _pendingName = null;
    _pendingPasswordKeyId = null;
    _pendingStoreKeyPriv = null;
    _pendingStoreKeyPub = null;
  }

  /// Acceptance gate for a wallet arriving over device transfer, extracted so
  /// the curve / required-share / device-share checks are unit-testable
  /// without a live client. Returns the StoreKey share id (the share that must
  /// travel) on success; throws [StateError] with a user-facing message —
  /// which [friendlyTransferError] passes through verbatim — on rejection.
  @visibleForTesting
  static String validateTransferAcceptance({
    required String curve,
    required Map<String, String> keyIdsByType,
    required Set<String> deviceShareKeyIds,
  }) {
    if (curve != 'ed25519') {
      throw StateError('Transferred wallet is not a Solana (ed25519) wallet');
    }
    final passwordKeyId = keyIdsByType['Password'];
    final storeKeyId = keyIdsByType['StoreKey'];
    if (passwordKeyId == null || storeKeyId == null) {
      throw StateError('Transferred wallet is missing required key shares');
    }
    if (!deviceShareKeyIds.contains(storeKeyId)) {
      throw StateError("Transfer did not include this wallet's device share");
    }
    return storeKeyId;
  }

  /// Map a device-transfer failure to a user-facing message. The libwallet
  /// FFI surfaces the wire code inside [LibwalletException.message]. Static +
  /// pure so the UI can reuse it and it's unit-testable without a client.
  static String friendlyTransferError(Object e) {
    if (e is StateError) return e.message;
    if (e is LibwalletException) {
      final m = e.message;
      bool has(String c) => m == c || m.contains(c);
      if (has('local_offline')) {
        return "This device isn't connected to the transfer network yet. "
            'Check your internet connection and try again in a moment.';
      }
      if (has('url_malformed') || has('token_invalid')) {
        return 'That QR code is not a valid device-transfer code.';
      }
      if (has('token_expired')) {
        return 'The transfer code expired. Generate a new one on the '
            'other device.';
      }
      if (has('declined')) {
        return 'The transfer was declined on the other device.';
      }
      if (has('timeout')) {
        return 'The other device did not confirm in time. Try again.';
      }
      if (has('peer_unreachable')) {
        return "Couldn't reach the other device. Make sure both are online.";
      }
      if (has('session_not_found')) {
        return 'That transfer session is no longer active. Start a new one.';
      }
      return 'Transfer failed: $m';
    }
    return 'Transfer failed: $e';
  }

  // ------------------------------------------------------------------
  // Device transfer — SEND side (this device = the old/source phone)
  // ------------------------------------------------------------------

  /// Open a device-to-device transfer session for [walletId]. The caller
  /// paints [DeviceTransferSession.pairingCode] as a QR; the new device scans
  /// it and calls importFromDevice. Requires [walletId] to be the active,
  /// unlocked wallet — the StoreKey share must be in memory to release it at
  /// confirm time (the send screen switches/unlocks first). 5-minute,
  /// single-use session.
  Future<DeviceTransferSession> startDeviceTransferExport(
    String walletId, {
    String? storeKeyPriv,
  }) async {
    if (_walletId != walletId) {
      throw StateError(
        'This wallet is not the active one. Open it first, then transfer',
      );
    }
    // Lockless passes the share collected on-demand; legacy uses the cached
    // session. Either way the share must be available to release at confirm.
    if (_storeKeyId == null || (storeKeyPriv ?? _storeKeyPriv) == null) {
      throw StateError('Could not read the device key to transfer it');
    }
    final client = await _getClient();
    return client.wallets.exportToDevice(walletId);
  }

  /// Read the ACTIVE wallet's StoreKey private via the §3.2 fallback chain
  /// (biometric → no-auth keystore → password blob). Used by lockless flows
  /// that must release/use the device share without a cached session (e.g.
  /// device-transfer export). Null when there's no StoreKey or the read fails.
  Future<String?> readActiveStoreKeyPrivate() async {
    final w = await currentWallet();
    if (w == null) return null;
    final storeKeys = w.keys.where((k) => k.type == 'StoreKey');
    if (storeKeys.isEmpty) return null;
    return readStoreKeyPrivate(storeKeys.first);
  }

  /// Approve a pending transfer after the new device connected
  /// (`wallet:transfer:pair_received`). Releases this device's StoreKey share
  /// so the new device ends up with a full, signable wallet — no reshare.
  /// Requires the wallet to still be unlocked.
  Future<void> confirmDeviceTransferExport(
    String sid, {
    String? storeKeyPriv,
  }) async {
    final storeKeyId = _storeKeyId;
    final priv = storeKeyPriv ?? _storeKeyPriv;
    if (storeKeyId == null || priv == null) {
      throw StateError('Could not read the device key to release it');
    }
    final client = await _getClient();
    final entry = DeviceShareEntry(walletKeyId: storeKeyId, privateKey: priv);
    await client.wallets.exportToDeviceConfirm(sid: sid, deviceShares: [entry]);
  }

  /// Cancel / decline a pending transfer session. Best-effort and idempotent —
  /// the waiting new device receives a `declined` error.
  Future<void> cancelDeviceTransferExport(String sid) async {
    try {
      final client = await _getClient();
      await client.wallets.exportToDeviceCancel(sid);
    } catch (e) {
      debugPrint('[device-transfer] cancel failed for sid=$sid: $e');
    }
  }

  @override
  void dispose() {
    _bitcoinNativeBalance.dispose();
    if (_client != null) Web3RequestCoordinator.disposeFor(_client!);
    _balanceSub?.cancel();
    _logSub?.cancel();
    balanceTick.dispose();
    super.dispose();
  }

  // --- internals ---

  /// Build the `oldKeys` list for a device-share reshare ceremony.
  ///
  /// Pure function — extracted from [_resharedDeviceShare] so it can be
  /// unit-tested without a live [LibwalletClient]. The wallet must
  /// carry a StoreKey row (we're replacing it); throws otherwise. The
  /// StoreKey entry is included only when [storeKeyPriv] is non-null,
  /// since that's the 64-byte private produced by StoreKey:create and
  /// is what libwallet's opener expects — the wallet's stored
  /// `WalletKey.key` is the X.509 public, which would trip the length
  /// check. On a recovery device that never held the private, omit
  /// the entry; Password + RemoteKey still satisfies T+1 for a 2-of-3
  /// wallet, and `reshareNew` mints the replacement StoreKey.
  @visibleForTesting
  /// Build the OLD-committee key descriptors for a reshare. Include only the
  /// shares the caller can actually authorize with (any two of three):
  /// - device-share recovery: pass [password] + null [storeKeyPriv] →
  ///   `[Password, RemoteKey]`.
  /// - password reset via 2FA: pass [storeKeyPriv] + null [password] →
  ///   `[StoreKey, RemoteKey]`.
  static List<KeyDescription> buildReshareOldKeys({
    required Wallet wallet,
    String? password,
    required String? storeKeyPriv,
    String? freshRemoteKeyResource,
  }) {
    final oldStoreKey = wallet.keys.firstWhere(
      (k) => k.type == 'StoreKey',
      orElse: () => throw StateError('Wallet has no StoreKey share'),
    );
    WalletKey? oldPasswordKey;
    WalletKey? oldRemoteKey;
    for (final k in wallet.keys) {
      if (k.type == 'Password') oldPasswordKey = k;
      if (k.type == 'RemoteKey') oldRemoteKey = k;
    }
    // A supplied password must correspond to a Password share on the wallet —
    // preserve the original contract. (When [password] is null the Password
    // share is intentionally omitted from the committee.)
    if (password != null && oldPasswordKey == null) {
      throw StateError('Wallet has no Password share');
    }

    // Per libwallet 0.4.37 device_share.md: the stored
    // `WalletKey.key` for the RemoteKey share is the original keygen
    // session id which the server marked `done`. Reshare against it
    // produces `invalid status for wallet sign session: done`.
    // Callers in the cross-device recovery flow must run
    // RemoteKey:reshare + :validate first and pass the fresh
    // `RemoteKeyValidation.remoteKey` here.
    final remoteKeyForReshare = freshRemoteKeyResource ?? oldRemoteKey?.key;

    return <KeyDescription>[
      if (storeKeyPriv != null)
        KeyDescription(type: 'StoreKey', key: storeKeyPriv, id: oldStoreKey.id),
      if (oldRemoteKey != null && remoteKeyForReshare != null)
        KeyDescription(
          type: 'RemoteKey',
          key: remoteKeyForReshare,
          id: oldRemoteKey.id,
        ),
      if (password != null && oldPasswordKey != null)
        KeyDescription(type: 'Password', key: password, id: oldPasswordKey.id),
    ];
  }

  /// Consume a `wallets.reshare` stream to its final [Wallet].
  ///
  /// We deliberately do NOT impose a client-side timeout here: libwallet 0.4.75
  /// bounds the ceremony internally — a 2-minute rounds deadline that surfaces a
  /// descriptive error if a committee participant (RemoteKey/wdrone) goes silent
  /// mid-ceremony ("the wallet committee is unchanged"), plus a *tenacious*
  /// `setGeneratedKey` that retries transport failures for up to 5 minutes. A
  /// client cap short of that would cut off the tenacious upload retry and could
  /// re-open the share-desync window 0.4.75 exists to close. So we let the
  /// ceremony run to its own conclusion and just surface its error/result.
  Future<Wallet> _runReshare(Stream<ProgressOr<Wallet>> stream) async {
    Wallet? after;
    await for (final ev in stream) {
      if (ev is Complete<Wallet>) after = ev.value;
    }
    if (after == null) {
      throw StateError('Reshare did not return a wallet');
    }
    return after;
  }

  /// Bound a single fleet/WalletSign round-trip (RemoteKey reshare/validate)
  /// so a stalled server fails cleanly instead of hanging the whole flow
  /// forever — the reshare STREAM has its own [_runReshare] bound; this covers
  /// the plain Futures BEFORE it (which is where a stuck recovery hangs with no
  /// ceremony logs). [label] is logged on timeout to pinpoint the stall.
  static const Duration _fleetCallTimeout = Duration(seconds: 45);

  Future<T> _fleetCall<T>(String label, Future<T> op) async {
    debugPrint('[fleet] $label …');
    try {
      final r = await op.timeout(_fleetCallTimeout);
      debugPrint('[fleet] $label ok');
      return r;
    } on TimeoutException {
      debugPrint(
        '[fleet] $label TIMED OUT after ${_fleetCallTimeout.inSeconds}s',
      );
      throw ReshareStalledException(
        "Couldn't reach the signing service. It may be temporarily busy. "
        'Check your connection and try again.',
      );
    }
  }

  /// Auto-rotate the device share on a wallet that exists locally but
  /// has no SecureKeystore entry for its StoreKey private. Per
  /// libwallet's device-share docs
  /// (https://github.com/KarpelesLab/libwallet/blob/master/dart/doc/device_share.md),
  /// the wallet has T+1 shares available on a fresh device (RemoteKey
  /// via the authenticated WalletSign session + Password from the user)
  /// — enough to authorize the reshare ceremony. Mints a new StoreKey,
  /// reshares to swap it in, and persists the private half locally.
  ///
  /// Caller is responsible for using the returned private key (set
  /// `_storeKeyPriv = …`). Throws on any failure; surrounding code
  /// should surface a clear error.
  Future<String> _resharedDeviceShare({
    required LibwalletClient client,
    required Wallet wallet,
    required String password,
    String? freshRemoteKeyResource,
  }) async {
    final newStorePair = await _fleetCall(
      'storeKeys.create(recover)',
      client.storeKeys.create(),
    );
    final reshareOld = buildReshareOldKeys(
      wallet: wallet,
      password: password,
      // Recovery is authorized by exactly Password + RemoteKey. A cached
      // device key may belong to a different generation and is not a third party.
      storeKeyPriv: null,
      freshRemoteKeyResource: freshRemoteKeyResource,
    );
    WalletKey? oldRemoteKey;
    WalletKey? oldStoreKey;
    for (final k in wallet.keys) {
      if (k.type == 'RemoteKey') oldRemoteKey = k;
      if (k.type == 'StoreKey') oldStoreKey = k;
    }
    final remoteKeyForReshare = freshRemoteKeyResource ?? oldRemoteKey?.key;
    final reshareNew = <KeyDescription>[
      KeyDescription.storeKey(newStorePair.publicKey),
      if (oldRemoteKey != null && remoteKeyForReshare != null)
        KeyDescription(type: 'RemoteKey', key: remoteKeyForReshare),
      KeyDescription.password(password),
    ];
    debugPrint('[recovery] starting Wallet:reshare ceremony…');
    final afterReshare = await _runReshare(
      client.wallets.reshare(
        wallet.id,
        oldKeys: reshareOld,
        newKeys: reshareNew,
      ),
    );
    debugPrint('[recovery] Wallet:reshare ceremony complete');
    verifyMpcIdentity(wallet, afterReshare);
    final freshKeyIds = _extractKeyIdsByType(afterReshare);
    final freshStoreKeyId = freshKeyIds['StoreKey'];
    if (freshStoreKeyId == null ||
        freshKeyIds['Password'] == null ||
        freshKeyIds['RemoteKey'] == null) {
      throw StateError('Recovered wallet is missing signing shares');
    }

    final persisted = await _persistFreshStoreKey(
      priv: newStorePair.privateKey,
      pub: newStorePair.publicKey,
      password: password,
      walletId: wallet.id,
    );
    if (!persisted) {
      throw StateError('Could not persist the recovered device share');
    }
    final savedPrivate = await _keystore.readDeviceShare(
      walletId: wallet.id,
      password: password,
    );
    if (savedPrivate == null) {
      throw StateError('Recovered device share is unavailable');
    }
    await verifyMpcLocalShares(
      client: client,
      wallet: afterReshare,
      devicePrivate: savedPrivate,
      password: password,
    );
    if (_walletId != wallet.id) throw StateError('wallet_operation_changed');
    // Reshare replaces every share; the old Password/RemoteKey IDs are stale.
    _storeKeyId = freshStoreKeyId;
    _passwordKeyId = freshKeyIds['Password'];
    _remoteKeyId = freshKeyIds['RemoteKey'];
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsStorePub, newStorePair.publicKey);
    await _persistActivePointer();
    // A multi-curve wallet may still use the old biometric entry on its
    // other curve. Remove it only after its last wallet has moved away.
    final oldPublic = oldStoreKey?.key;
    if (oldPublic != null && oldPublic != newStorePair.publicKey) {
      try {
        final wallets = await client.wallets.list();
        final stillUsed = wallets.any(
          (w) => w.keys.any((k) => k.isStoreKey && k.key == oldPublic),
        );
        if (!stillUsed) await Biometric.deleteSecuredKey(oldPublic);
      } catch (error) {
        debugPrint('[recovery] old biometric cleanup: ${error.runtimeType}');
      }
    }
    return newStorePair.privateKey;
  }

  /// Persist a StoreKey private ([priv]/[pub]) for [walletId] (default: the
  /// active wallet) with consistent custody — the Atonline model, matching
  /// creation + [migrateToBiometricV1]. Used by every path that lands a fresh
  /// StoreKey on this device: rotate, 2FA recovery, and device-transfer import.
  ///
  /// On a biometric device the private is enrolled behind `biometric_storage`
  /// (so every sign prompts) and kept ONLY as the D8 password blob at rest (no
  /// no-auth copy); without biometric it falls back to the no-auth OS keystore
  /// copy. See [freshStoreKeyPersistPlan].
  ///
  /// The at-rest blob is written + verified FIRST (zero-data-loss: the wallet
  /// must have a readable local copy), then biometric enrollment is best-effort
  /// on top. When replacing a share via reshare, pass the old StoreKey public as
  /// [oldPub] to scrub its now-dead biometric entry (null for a fresh import).
  /// Returns false only when the at-rest copy can't be verified — the caller
  /// must then NOT flip pointers.
  Future<bool> _persistFreshStoreKey({
    required String priv,
    required String pub,
    required String password,
    String? walletId,
    String? oldPub,
  }) async {
    final wid = walletId ?? _walletId!;
    final plan = freshStoreKeyPersistPlan(
      hasBiometric: await Biometric.hasBiometric(),
    );
    // 1. At-rest safety net FIRST: the D8 password blob always, plus the no-auth
    //    OS copy only when there's no biometric. Never leave a freshly-reshared
    //    wallet with no local copy.
    await _keystore.writeDeviceShare(
      walletId: wid,
      value: priv,
      password: password,
      osKeystoreCopy: plan.osKeystoreCopy,
    );
    // 2. Biometric custody: scrub any stale no-auth copy so nothing bypasses the
    //    gate, then verify the remaining at-rest copy reads back.
    if (plan.enrollBiometric) {
      await _keystore.deleteNoAuthKeystoreCopy(wid);
    }
    final readBack = await _keystore.readDeviceShare(
      walletId: wid,
      password: password,
    );
    if (readBack != priv) return false;
    // 3. Enroll behind biometric so signing prompts (Atonline). Best-effort — the
    //    verified blob above is the safety net if the prompt is cancelled.
    if (plan.enrollBiometric) {
      try {
        await Biometric.setSecuredKey(priv, pub);
      } catch (e) {
        debugPrint('[persistFreshStoreKey] biometric enroll failed: $e');
      }
    }
    // 4. The old StoreKey's secret is dead post-reshare — scrub its biometric
    //    entry so a future read can't resurrect it.
    if (oldPub != null && oldPub.isNotEmpty && oldPub != pub) {
      await Biometric.deleteSecuredKey(oldPub);
    }
    return true;
  }

  Future<void> _persist({
    String? storeKeyPublic,
    bool osKeystoreCopy = true,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsWalletId, _walletId!);
    await prefs.setString(_prefsAccountId, _accountId!);
    await prefs.setString(_prefsAddress, _publicKey!);
    await prefs.setString(_prefsName, _walletName!);
    // A D5 (password-only) wallet has no StoreKey — clear any stale entries
    // so tryRestore sees null and routes signing through the sheet.
    if (storeKeyPublic != null) {
      await prefs.setString(_prefsStorePub, storeKeyPublic);
    } else {
      await prefs.remove(_prefsStorePub);
    }
    if (_storeKeyId != null) {
      await prefs.setString(_prefsStoreKeyId, _storeKeyId!);
    } else {
      await prefs.remove(_prefsStoreKeyId);
    }
    if (_remoteKeyId != null) {
      await prefs.setString(_prefsRemoteKeyId, _remoteKeyId!);
    } else {
      await prefs.remove(_prefsRemoteKeyId);
    }
    if (_passwordKeyId != null) {
      await prefs.setString(_prefsPasswordKeyId, _passwordKeyId!);
    } else {
      await prefs.remove(_prefsPasswordKeyId);
    }
    // The device-share private key — the only true secret on this side —
    // goes through SecureKeystore, never plaintext SharedPreferences. A D5
    // wallet has no device share, so there's nothing to write.
    if (_storeKeyPriv != null) {
      await _keystore.writeDeviceShare(
        walletId: _walletId!,
        value: _storeKeyPriv!,
        password: _password!,
        osKeystoreCopy: osKeystoreCopy,
      );
    }
    // If we somehow still have a legacy plaintext entry, scrub it.
    await prefs.remove(_prefsStorePriv);
  }

  Map<String, String> _extractKeyIdsByType(Wallet w) {
    final map = <String, String>{};
    for (final k in w.keys) {
      map[k.type] = k.id;
    }
    return map;
  }

  /// Check [password] by opening the wallet's Password share
  /// (`Wallet/Key/<id>:verify`, libwallet ≥ 0.5.11), changing nothing. Throws
  /// `StateError('Wrong password')` when it doesn't open. The returned check
  /// says whether the share should be re-sealed to a newer KDF.
  Future<WalletKeyCheck> _verifyWalletPassword(
    LibwalletClient client, {
    required Wallet wallet,
    required String password,
  }) async {
    WalletKey? passwordKey;
    for (final key in wallet.keys) {
      if (key.type == 'Password') {
        passwordKey = key;
        break;
      }
    }
    if (passwordKey == null) {
      throw StateError('Wallet has no Password share');
    }
    if (password.isEmpty) throw StateError('Wrong password');
    final WalletKeyCheck check;
    try {
      check = await client.walletKeys.verify(
        passwordKey.id,
        key: KeyDescription.password(password),
      );
    } on LibwalletException catch (error) {
      if (error.code == '400' &&
          error.message.contains('password is too short')) {
        throw StateError('Wrong password');
      }
      rethrow;
    }
    if (!check.valid) throw StateError('Wrong password');
    return check;
  }

  // ------------------------------------------------------------------
  // Password KDF upgrade (libwallet 0.5.11+, docs/key-handling.md
  // "Password KDF"): Password shares sealed before 0.5.11 use PBKDF2, which is
  // cheap to brute-force from a backup. When the user next types the
  // password, re-seal them to the same password (Argon2id), then back up.
  // ------------------------------------------------------------------

  /// Wallets whose Password shares were checked this run; cleared by nothing
  /// but a restart (a share only ever gets upgraded, never downgraded).
  final Set<String> _kdfChecked = {};
  Future<void> _kdfQueue = Future.value();

  /// Re-seal [wallet]'s Password shares that [password] opens and whose KDF is
  /// older than what new shares get. Returns how many were re-sealed. A share
  /// under a password shorter than 8 characters can't be re-sealed to it and
  /// is left alone (the user has to change the password). Never throws.
  Future<int> _upgradePasswordKdf(
    LibwalletClient client,
    Wallet wallet,
    String password,
  ) async {
    if (password.length < 8) return 0;
    var upgraded = 0;
    for (final key in wallet.keys.where((k) => k.isPassword)) {
      try {
        final check = await client.walletKeys.verify(
          key.id,
          key: KeyDescription.password(password),
        );
        if (!check.valid || !check.needsKdfUpgrade) continue;
        await client.walletKeys.recrypt(
          key.id,
          oldPassword: password,
          newPassword: password,
        );
        upgraded++;
        debugPrint(
          '[kdf] re-sealed ${key.id} (was ${check.kdfParams ?? check.kdf})',
        );
      } catch (e) {
        debugPrint('[kdf] upgrade of ${key.id} failed: $e');
      }
    }
    return upgraded;
  }

  /// Background KDF upgrade for the active wallet group after the user typed
  /// [password] (sign sheet, unlock, restore). One check per wallet per run;
  /// refreshes the auto-backup when anything was re-sealed, since the stored
  /// backup still holds the PBKDF2 copy.
  Future<void> upgradePasswordKdfInBackground(
    String password, {
    String? forWalletId,
  }) {
    final id = forWalletId ?? walletId;
    if (id == null || password.length < 8) return Future.value();
    return _kdfQueue = _kdfQueue.then((_) async {
      try {
        final client = await ensureClient();
        final groups = await WalletGroupStore.read();
        final group = groups[id] ?? id;
        final targets = (await client.wallets.list()).where(
          (w) =>
              (w.id == id || groups[w.id] == group) &&
              !_kdfChecked.contains(w.id) &&
              w.keys.any((k) => k.isPassword),
        );
        var upgraded = 0;
        for (final wallet in targets.toList()) {
          upgraded += await _upgradePasswordKdf(client, wallet, password);
          _kdfChecked.add(wallet.id);
        }
        if (upgraded > 0) {
          await _maybeAutoBackup(password: password, forWalletId: id);
        }
      } catch (e) {
        debugPrint('[kdf] background upgrade failed: $e');
      }
    });
  }
}
