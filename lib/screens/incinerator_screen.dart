import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../constants/solana_constants.dart';
import '../models/token_account.dart';
import '../services/balances_store.dart';
import '../services/domain_instructions.dart';
import '../services/nft_instructions.dart';
import '../services/relay_service.dart';
import '../services/rpc_service.dart';
import '../services/solana_common.dart';
import '../services/spl_instructions.dart';
import '../services/wallet_service.dart';
import '../theme/tibane_theme.dart';
import '../widgets/gradient_button.dart';
import '../widgets/tibane_card.dart';
import '../widgets/token_icon.dart';
import 'wallet/widgets/authorize_and_sign.dart';
import '../utils/amount.dart';
import '../utils/asset_display.dart';
import '../utils/log.dart';
import '../utils/wallet_error.dart';
import '../widgets/wallet_error_display.dart';
import '../l10n/l10n.dart';
import '../utils/context_extensions.dart';

typedef _BurnSelection = ({
  List<TokenAccount> tokens,
  List<NftItem> nfts,
  List<DomainItem> domains,
});

class IncineratorScreen extends StatefulWidget {
  const IncineratorScreen({super.key});

  @override
  State<IncineratorScreen> createState() => _IncineratorScreenState();
}

class _IncineratorScreenState extends State<IncineratorScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  final _rpc = RpcService();
  final _relay = RelayService();
  WalletService? _wallet;

  // Token state
  List<TokenAccount> _tokenAccounts = [];
  bool _loadingTokens = false;

  // NFT state
  List<NftItem> _nfts = [];
  bool _loadingNfts = false;

  // Domain state
  List<DomainItem> _domains = [];
  bool _loadingDomains = false;

  bool _burning = false;
  String? _error;

  // Sponsored burn settings
  bool _sponsoredMode = false;
  double _tipPercent =
      5.0; // 0 = minimum (relay keeps fees only), 100 = user gives all rent
  int _sponsoredCurrent = 0;
  int _sponsoredTotal = 0;

  Object? _walletScope;
  int _scopeRevision = 0;

  Object? _scopeOf(WalletService wallet) =>
      wallet.isConnected && wallet.publicKey != null
      ? (wallet.kind, wallet.publicKey, wallet.libwallet.signingContext)
      : null;

  bool _isScope(int revision) =>
      mounted && revision == _scopeRevision && _walletScope != null;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
    final wallet = context.read<WalletService>();
    _wallet = wallet;
    wallet.addListener(_onWalletChanged);
    _walletScope = _scopeOf(wallet);
    if (_walletScope != null) {
      _loadAll();
    }
  }

  void _onWalletChanged() {
    final scope = _scopeOf(_wallet!);
    if (scope == _walletScope) return;
    _walletScope = scope;
    _scopeRevision++;
    setState(() {
      _tokenAccounts = [];
      _nfts = [];
      _domains = [];
      _loadingTokens = _loadingNfts = _loadingDomains = false;
      _error = null;
    });
    if (scope != null) _loadAll();
  }

  @override
  void dispose() {
    _wallet?.removeListener(_onWalletChanged);
    _tabController.dispose();
    _rpc.dispose();
    super.dispose();
  }

  Future<void> _loadAll() async {
    _loadTokens();
    _loadNfts();
    _loadDomains();
  }

  Future<void> _loadTokens() async {
    final wallet = context.read<WalletService>();
    final owner = wallet.publicKey;
    if (!wallet.isConnected || owner == null) return;
    final revision = _scopeRevision;

    setState(() {
      _loadingTokens = true;
      _error = null;
    });

    try {
      final splAccounts = await _rpc.getTokenAccountsByOwner(owner);
      if (!_isScope(revision)) return;
      final t22Accounts = await _rpc.getTokenAccountsByOwner(
        owner,
        token2022: true,
      );
      if (!_isScope(revision)) return;
      final allAccounts = [
        for (final account in [...splAccounts, ...t22Accounts])
          if (account.owner == owner &&
              account.amount > BigInt.zero &&
              !account.isNative &&
              account.mint != wsolMint)
            account,
      ];

      final mints = allAccounts.map((a) => a.mint).toSet().toList();
      if (mints.isNotEmpty) {
        for (var i = 0; i < mints.length; i += 100) {
          final batch = mints.sublist(
            i,
            i + 100 > mints.length ? mints.length : i + 100,
          );
          final metadata = await _rpc.getAssetBatch(batch);
          if (!_isScope(revision)) return;
          for (final account in allAccounts) {
            final meta = metadata[account.mint];
            if (meta != null) {
              account.name = meta.name;
              account.symbol = meta.symbol;
              account.imageUrl = meta.imageUrl;
              account.usdPrice = meta.pricePerToken;
            }
          }
        }
      }

      setState(() {
        _tokenAccounts = allAccounts;
        _loadingTokens = false;
      });
    } catch (e) {
      logError('[Incinerator._loadTokens] error: $e');
      if (!_isScope(revision) || !mounted) return;
      setState(() {
        _error = walletErrorMessageForContext(context, e);
        _loadingTokens = false;
      });
    }
  }

  Future<void> _loadNfts() async {
    final wallet = context.read<WalletService>();
    final owner = wallet.publicKey;
    if (!wallet.isConnected || owner == null) return;
    final revision = _scopeRevision;

    setState(() => _loadingNfts = true);

    try {
      final assets = await _rpc.getAssetsByOwner(owner);
      if (!_isScope(revision)) return;
      final nfts = <NftItem>[];

      for (final asset in assets) {
        final iface = asset['interface'] as String? ?? '';
        // Only include NFT-like interfaces
        if (!['V1_NFT', 'V1_PRINT', 'ProgrammableNFT'].contains(iface)) {
          continue;
        }
        nfts.add(NftItem.fromHeliusAsset(asset));
      }

      setState(() {
        _nfts = nfts;
        _loadingNfts = false;
      });
    } catch (e) {
      if (_isScope(revision)) setState(() => _loadingNfts = false);
    }
  }

  Future<void> _loadDomains() async {
    final wallet = context.read<WalletService>();
    final owner = wallet.publicKey;
    if (!wallet.isConnected || owner == null) return;
    final revision = _scopeRevision;

    setState(() => _loadingDomains = true);

    try {
      final assets = await _rpc.getAssetsByOwner(owner);
      if (!_isScope(revision)) return;
      final domains = <DomainItem>[];

      for (final asset in assets) {
        final content = asset['content'] as Map<String, dynamic>?;
        final metadata = content?['metadata'] as Map<String, dynamic>?;
        final name = metadata?['name'] as String? ?? '';
        if (name.endsWith('.sol')) {
          domains.add(DomainItem(id: asset['id'] as String? ?? '', name: name));
        }
      }

      setState(() {
        _domains = domains;
        _loadingDomains = false;
      });
    } catch (e) {
      if (_isScope(revision)) setState(() => _loadingDomains = false);
    }
  }

  // Selection helpers
  List<TokenAccount> get _selectedTokens =>
      _tokenAccounts.where((a) => a.selected).toList();

  List<NftItem> get _selectedNfts => _nfts.where((n) => n.selected).toList();

  List<DomainItem> get _selectedDomains =>
      _domains.where((d) => d.selected).toList();

  int get _selectedCount =>
      _selectedTokens.length + _selectedNfts.length + _selectedDomains.length;

  void _toggleAllTokens(bool? selected) {
    setState(() {
      for (final a in _tokenAccounts) {
        a.selected = selected ?? false;
      }
    });
  }

  void _toggleAllNfts(bool? selected) {
    setState(() {
      for (final n in _nfts) {
        n.selected = selected ?? false;
      }
    });
  }

  void _toggleAllDomains(bool? selected) {
    setState(() {
      for (final d in _domains) {
        d.selected = selected ?? false;
      }
    });
  }

  /// Per-item rounding: user receive amount is rounded per item.
  /// tipPercent 0 = minimum tip (relay just covers fees), 100 = user gives all rent.
  int _userReceiveLamports(List<int> itemRents) {
    var total = 0;
    for (final rent in itemRents) {
      total += ((rent * (100 - _tipPercent) / 100 / 100000).round()) * 100000;
    }
    return total;
  }

  int _calculateTipLamports(List<int> itemRents) {
    final totalRent = itemRents.fold(0, (s, r) => s + r);
    final tip = totalRent - _userReceiveLamports(itemRents);
    return tip > 0 ? tip : 0;
  }

  Future<void> _burnSelected() async {
    if (_burning || _selectedCount == 0) return;
    final revision = _scopeRevision;
    if (!_isScope(revision)) return;
    final selection = (
      tokens: _selectedTokens,
      nfts: _selectedNfts,
      domains: _selectedDomains,
    );
    final count =
        selection.tokens.length +
        selection.nfts.length +
        selection.domains.length;
    final sponsored = _sponsoredMode;
    final l10n = context.l10n;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(
          l10n.incineratorConfirmBurnTitle,
          style: Theme.of(
            ctx,
          ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600),
        ),
        content: Text(
          [
            l10n.incineratorConfirmBurnBody(count),
            l10n.incineratorBurnWarning,
            if (sponsored) l10n.incineratorSponsoredBurnWarning,
          ].join('\n\n'),
          style: Theme.of(ctx).textTheme.bodyMedium?.copyWith(
            color: context.tibaneColors.textMuted,
          ),
        ),
        actions: [
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: context.tibaneColors.textDim,
              foregroundColor: context.tibaneColors.text,
            ),
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(l10n.actionCancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: context.tibaneColors.orange,
              foregroundColor: TibaneColors.black,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(l10n.actionConfirm),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    if (!mounted || !_isScope(revision) || _burning) return;

    // Authorize ONCE for the whole batch (sign sheet or legacy unlock), then
    // sign each tx with the collected keys so the sheet isn't shown per item.
    final auth = await authorizeBatch(context, transactionReviewed: true);
    if (auth == null || !_isScope(revision) || _burning) return;

    if (sponsored) {
      await _sponsoredBurn(auth, selection, revision);
    } else {
      await _directBurn(auth, selection, revision);
    }
  }

  Future<void> _partialBurn(TokenAccount account) async {
    final revision = _scopeRevision;
    if (_burning || !_isScope(revision)) return;
    final l10n = context.l10n;
    final controller = TextEditingController();
    final confirmed = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        backgroundColor: context.tibaneColors.card,
        title: Text(l10n.incineratorPartialBurnTitle(account.displayName)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n.incineratorBurnWarning),
            const SizedBox(height: 12),
            Text(
              l10n.commonBalanceLabel(
                formatSpecialAssetAmount(
                      account.amount,
                      account.decimals,
                      account.mint,
                    ) ??
                    formatTokenAmount(account.amount, account.decimals),
              ),
              style: context.tibaneMono(
                fontSize: 12,
                color: context.tibaneColors.textMuted,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(hintText: l10n.incineratorAmountHint),
              autofocus: true,
            ),
            const SizedBox(height: 8),
            GestureDetector(
              onTap: () {
                controller.text = formatExactTokenAmount(
                  account.amount,
                  account.decimals,
                );
              },
              child: Text(
                'MAX',
                style: context.tibaneMono(
                  fontSize: 11,
                  color: context.tibaneColors.orange,
                ),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(l10n.actionCancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: Text(
              l10n.incineratorBurnButton,
              style: TextStyle(color: context.tibaneColors.error),
            ),
          ),
        ],
      ),
    );
    controller.dispose();
    if (confirmed == null || confirmed.isEmpty) return;
    final amount = parseTokenAmount(confirmed, account.decimals);
    if (amount == null || amount <= BigInt.zero || amount > account.amount) {
      return;
    }

    if (!mounted || !_isScope(revision) || _burning) return;
    final wallet = context.read<WalletService>();
    final owner = wallet.publicKey;
    if (owner == null || owner != account.owner) return;

    setState(() => _burning = true);
    try {
      final blockhash = await _rpc.getLatestBlockhash();
      if (!mounted || !_isScope(revision)) return;
      final tokenProgramId = account.isToken2022
          ? token2022ProgramId
          : splTokenProgramId;
      final ix = createBurnCheckedIx(
        tokenAccount: account.pubkey,
        mint: account.mint,
        authority: owner,
        amount: amount,
        decimals: account.decimals,
        tokenProgramId: tokenProgramId,
      );
      final tx = buildTransaction(
        recentBlockhash: blockhash,
        feePayer: owner,
        instructions: [ix],
      );
      if (!mounted) return;
      final auth = await authorizeBatch(context, transactionReviewed: true);
      if (auth == null || !_isScope(revision)) return;
      final sig = await signAndSendOne(
        wallet,
        Uint8List.fromList(tx),
        auth.keys,
      );
      if (!mounted) return;
      if (sig != null) {
        context.showSnackBar(
          SnackBar(
            content: Text(
              context.l10n.incineratorBurnedSig(sig.substring(0, 8)),
            ),
          ),
        );
        await _rpc.confirmTransaction(sig);
        if (!_isScope(revision)) return;
        _loadTokens();
        wallet.notifyTxCommitted();
      }
    } catch (e) {
      logError('[Incinerator._partialBurn] error: $e');
      if (!mounted) return;
      showWalletError(context, e);
    } finally {
      if (mounted) setState(() => _burning = false);
    }
  }

  void _clearSelection() {
    for (final a in _tokenAccounts) {
      a.selected = false;
    }
    for (final n in _nfts) {
      n.selected = false;
    }
    for (final d in _domains) {
      d.selected = false;
    }
  }

  /// Direct burn: user pays fees, sign & send. [auth] was collected once by
  /// the caller so the sign sheet isn't shown per tx.
  Future<void> _directBurn(
    BatchAuth auth,
    _BurnSelection selection,
    int revision,
  ) async {
    final wallet = context.read<WalletService>();
    final owner = wallet.publicKey;
    if (owner == null || !_isScope(revision)) return;

    setState(() => _burning = true);

    String? lastSig;
    try {
      final blockhash = await _rpc.getLatestBlockhash();
      var successCount = 0;

      // Burn tokens (batch 5 per tx)
      final tokens = selection.tokens;
      for (var i = 0; i < tokens.length; i += 5) {
        final batch = tokens.sublist(
          i,
          i + 5 > tokens.length ? tokens.length : i + 5,
        );
        final instructions = <SolanaInstruction>[];
        for (final account in batch) {
          instructions.add(
            createBurnCheckedIx(
              tokenAccount: account.pubkey,
              mint: account.mint,
              authority: owner,
              amount: account.amount,
              decimals: account.decimals,
              tokenProgramId: account.isToken2022
                  ? token2022ProgramId
                  : splTokenProgramId,
            ),
          );
        }
        final tx = buildTransaction(
          recentBlockhash: blockhash,
          feePayer: owner,
          instructions: instructions,
        );
        if (!_isScope(revision)) return;
        final sig = await signAndSendOne(
          wallet,
          Uint8List.fromList(tx),
          auth.keys,
        );
        if (sig != null) {
          successCount += batch.length;
          lastSig = sig;
        } else {
          break;
        }
      }

      // Burn regular NFTs (batch 3 per tx)
      final regularNfts = selection.nfts
          .where((n) => !n.compressed && n.mint != null)
          .toList();
      for (var i = 0; i < regularNfts.length; i += 3) {
        final batch = regularNfts.sublist(
          i,
          i + 3 > regularNfts.length ? regularNfts.length : i + 3,
        );
        final instructions = batch
            .map((n) => buildRegularNftBurnIx(n, owner))
            .toList();
        final tx = buildTransaction(
          recentBlockhash: blockhash,
          feePayer: owner,
          instructions: instructions,
        );
        if (!_isScope(revision)) return;
        final sig = await signAndSendOne(
          wallet,
          Uint8List.fromList(tx),
          auth.keys,
        );
        if (sig != null) {
          successCount += batch.length;
          lastSig = sig;
        } else {
          break;
        }
      }

      // Burn cNFTs (1 per tx)
      final cNfts = selection.nfts.where((n) => n.compressed);
      for (final nft in cNfts) {
        if (!_isScope(revision)) return;
        final proof = await _rpc.getAssetProof(nft.id);
        if (proof == null) continue;
        final ix = buildCnftBurnIx(nft, owner, proof);
        final tx = buildTransaction(
          recentBlockhash: blockhash,
          feePayer: owner,
          instructions: [ix],
        );
        if (!_isScope(revision)) return;
        final sig = await signAndSendOne(
          wallet,
          Uint8List.fromList(tx),
          auth.keys,
        );
        if (sig != null) {
          successCount++;
          lastSig = sig;
        } else {
          break;
        }
      }

      // Delete domains (batch 25 per tx)
      final domains = selection.domains;
      for (var i = 0; i < domains.length; i += 25) {
        final batch = domains.sublist(
          i,
          i + 25 > domains.length ? domains.length : i + 25,
        );
        final instructions = batch
            .map((d) => buildDomainDeleteIx(nameAccount: d.id, owner: owner))
            .toList();
        final tx = buildTransaction(
          recentBlockhash: blockhash,
          feePayer: owner,
          instructions: instructions,
        );
        if (!_isScope(revision)) return;
        final sig = await signAndSendOne(
          wallet,
          Uint8List.fromList(tx),
          auth.keys,
        );
        if (sig != null) {
          successCount += batch.length;
          lastSig = sig;
        } else {
          break;
        }
      }

      if (!mounted) return;
      if (successCount > 0) {
        context.showSnackBar(
          SnackBar(
            content: Text(context.l10n.incineratorBurnedItems(successCount)),
          ),
        );
        _clearSelection();
      } else if (wallet.error != null) {
        logError('[Incinerator._directBurn] wallet error: ${wallet.error}');
        showWalletError(context, wallet.error ?? 'Something went wrong');
        wallet.clearError();
      }
    } catch (e) {
      logError('[Incinerator._directBurn] error: $e');
      if (!mounted) return;
      showWalletError(context, e);
    } finally {
      if (mounted) setState(() => _burning = false);
      if (lastSig != null && _isScope(revision)) {
        await _rpc.confirmTransaction(lastSig);
      }
      if (_isScope(revision)) {
        _loadAll();
        wallet.notifyTxCommitted();
      }
    }
  }

  /// Sponsored burn: relayer pays fees, user signs only, relay submits.
  /// Matches tibanenet IncineratorView.vue executeCombinedSponsoredBurn().
  /// [auth] was collected once by the caller (no per-tx sheet).
  Future<void> _sponsoredBurn(
    BatchAuth auth,
    _BurnSelection selection,
    int revision,
  ) async {
    final wallet = context.read<WalletService>();
    final owner = wallet.publicKey;
    if (owner == null || !_isScope(revision)) return;

    setState(() {
      _burning = true;
      _sponsoredCurrent = 0;
      _sponsoredTotal = 0;
    });

    String? lastSig;
    try {
      final feePayer = relayerAddress;

      // Gather all work items: (instructions, rent) pairs
      final items = <({List<SolanaInstruction> ixs, int rent})>[];

      for (final account in selection.tokens) {
        items.add((
          ixs: buildBurnAndCloseInstructions(
            tokenAccount: account.pubkey,
            mint: account.mint,
            owner: owner,
            amount: account.amount,
            decimals: account.decimals,
            isToken2022: account.isToken2022,
          ),
          rent: account.rentLamports.toInt(),
        ));
      }

      final regularNfts = selection.nfts
          .where((n) => !n.compressed && n.mint != null)
          .toList();
      for (final nft in regularNfts) {
        items.add((
          ixs: [buildRegularNftBurnIx(nft, owner)],
          rent: nft.rentLamports,
        ));
      }

      for (final domain in selection.domains) {
        items.add((
          ixs: [buildDomainDeleteIx(nameAccount: domain.id, owner: owner)],
          rent: domain.rentLamports,
        ));
      }

      // Pack items into size-capped batches (matching web app's buildMixedBatches)
      final blockhash = await _rpc.getLatestBlockhash();
      final batches = <(List<SolanaInstruction>, List<int>)>[];
      var currentIxs = <SolanaInstruction>[];
      var currentRents = <int>[];

      for (final item in items) {
        // Probe: would adding this item exceed max tx size?
        final probeIxs = [...currentIxs, ...item.ixs];
        final probeRents = [...currentRents, item.rent];
        final tipLamports = _calculateTipLamports(probeRents);
        final probeFull = [...probeIxs];
        if (tipLamports > 0) {
          probeFull.add(
            createSystemTransferIx(
              from: owner,
              to: feePayer,
              lamports: BigInt.from(tipLamports),
            ),
          );
        }
        final probeSize = buildTransaction(
          recentBlockhash: blockhash,
          feePayer: feePayer,
          instructions: probeFull,
        ).length;

        if (currentIxs.isNotEmpty && probeSize > 1180) {
          // Finalize current batch
          final tip = _calculateTipLamports(currentRents);
          if (tip > 0) {
            currentIxs.add(
              createSystemTransferIx(
                from: owner,
                to: feePayer,
                lamports: BigInt.from(tip),
              ),
            );
          }
          batches.add((currentIxs, currentRents));
          currentIxs = [];
          currentRents = [];
        }
        currentIxs.addAll(item.ixs);
        currentRents.add(item.rent);
      }
      if (currentIxs.isNotEmpty) {
        final tip = _calculateTipLamports(currentRents);
        if (tip > 0) {
          currentIxs.add(
            createSystemTransferIx(
              from: owner,
              to: feePayer,
              lamports: BigInt.from(tip),
            ),
          );
        }
        batches.add((currentIxs, currentRents));
      }

      // cNFTs: 1 per tx, no tip (0 rent)
      final cNfts = selection.nfts.where((n) => n.compressed);
      for (final nft in cNfts) {
        if (!_isScope(revision)) return;
        final proof = await _rpc.getAssetProof(nft.id);
        if (proof == null) continue;
        batches.add(([buildCnftBurnIx(nft, owner, proof)], [0]));
      }

      if (!_isScope(revision)) return;
      setState(() => _sponsoredTotal = batches.length);

      final signatures = <String>[];
      for (final (ixs, _) in batches) {
        if (!_isScope(revision)) return;
        final freshHash = await _rpc.getLatestBlockhash();
        final txBytes = buildTransaction(
          recentBlockhash: freshHash,
          feePayer: feePayer,
          instructions: ixs,
        );

        // Simulate first to catch errors with useful context
        debugPrint(
          '[SponsoredBurn] tx size=${txBytes.length}, feePayer=$feePayer, owner=$owner',
        );
        debugPrint(
          '[SponsoredBurn] numSignatures=${txBytes[0]}, instructions=${ixs.length}',
        );
        debugPrint('[SponsoredBurn] tx_b64=${base64Encode(txBytes)}');
        try {
          final simResult = await _rpc.simulateTransaction(
            Uint8List.fromList(txBytes),
          );
          final simErr = simResult['err'];
          if (simErr != null) {
            debugPrint('[SponsoredBurn] Simulation error: $simErr');
            debugPrint('[SponsoredBurn] Logs: ${simResult['logs']}');
            throw Exception('Simulation failed: $simErr');
          }
          debugPrint('[SponsoredBurn] Simulation OK');
        } catch (e) {
          debugPrint('[SponsoredBurn] Simulation exception: $e');
          // Continue to try signing even if sim fails (relay might handle differently)
        }

        // Sign only — relay adds fee payer signature and submits
        if (!_isScope(revision)) return;
        final signed = await signOne(
          wallet,
          Uint8List.fromList(txBytes),
          auth.keys,
        );
        if (signed == null) {
          debugPrint(
            '[SponsoredBurn] signTransaction returned null, wallet error: ${wallet.error}',
          );
          if (mounted && wallet.error != null) {
            showWalletError(context, wallet.error ?? 'Wallet error');
            wallet.clearError();
          }
          break;
        }
        if (!_isScope(revision)) return;
        final sig = await _relay.relay(signed);
        signatures.add(sig);
        lastSig = sig;
        if (!_isScope(revision)) return;
        setState(() => _sponsoredCurrent++);
      }

      if (!mounted) return;
      if (signatures.isNotEmpty) {
        context.showSnackBar(
          SnackBar(
            content: Text(
              context.l10n.incineratorBurnedBatches(signatures.length),
            ),
          ),
        );
        _clearSelection();
      }
    } catch (e) {
      logError('[Incinerator._sponsoredBurn] error: $e');
      if (!mounted) return;
      showWalletError(context, e);
    } finally {
      if (mounted) setState(() => _burning = false);
      // Wait for the last submitted tx to confirm before reloading. Without
      // this, RPC returns pre-burn state and the just-burned accounts and
      // balances appear unchanged in the UI.
      if (lastSig != null && _isScope(revision)) {
        await _rpc.confirmTransaction(lastSig);
      }
      if (_isScope(revision)) {
        _loadAll();
        wallet.notifyTxCommitted();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final wallet = context.watch<WalletService>();
    final walletPrices = <String, double>{
      for (final token in context.watch<BalancesStore?>()?.holdings ?? [])
        if (token.priceUsd case final price? when price.isFinite && price > 0)
          token.mint: price,
    };
    final anyLoading = _loadingTokens || _loadingNfts || _loadingDomains;

    return Column(
      children: [
        // Header
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.incineratorTitle,
                      style: context.textTheme.titleLarge,
                    ),
                    Text(
                      l10n.incineratorSubtitle,
                      style: context.textTheme.bodySmall?.copyWith(
                        color: context.tibaneColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              if (wallet.isConnected)
                IconButton(
                  onPressed: anyLoading ? null : _loadAll,
                  icon: const Icon(Icons.refresh, size: 20),
                  color: context.tibaneColors.textMuted,
                ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
          child: Text(
            l10n.incineratorBurnWarning,
            style: context.textTheme.bodySmall?.apply(
              fontSizeFactor: 1.2,
              color: context.tibaneColors.warning,
            ),
          ),
        ),
        // Tabs
        Container(
          margin: const EdgeInsets.symmetric(horizontal: 20),
          decoration: BoxDecoration(
            color: context.tibaneColors.inset,
            borderRadius: BorderRadius.circular(8),
          ),
          child: TabBar(
            controller: _tabController,
            indicatorSize: TabBarIndicatorSize.tab,
            dividerColor: Colors.transparent,
            indicator: BoxDecoration(
              color: context.tibaneColors.card,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: context.tibaneColors.border),
            ),
            tabs: [
              Tab(
                text: _loadingTokens
                    ? l10n.incineratorTabTokensLoading
                    : l10n.incineratorTabTokens(_tokenAccounts.length),
              ),
              Tab(
                text: _loadingNfts
                    ? l10n.incineratorTabNftsLoading
                    : l10n.incineratorTabNfts(_nfts.length),
              ),
              Tab(
                text: _loadingDomains
                    ? l10n.incineratorTabDomainsLoading
                    : l10n.incineratorTabDomains(_domains.length),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        // Content
        Expanded(
          child: !wallet.isConnected
              ? _NotConnectedView()
              : _error != null
              ? _ErrorView(error: _error!, onRetry: _loadAll)
              : TabBarView(
                  controller: _tabController,
                  children: [
                    _loadingTokens
                        ? Center(
                            child: CircularProgressIndicator(
                              color: context.tibaneColors.orange,
                            ),
                          )
                        : RefreshIndicator(
                            color: context.tibaneColors.orange,
                            onRefresh: _loadTokens,
                            child: _TokensList(
                              accounts: _tokenAccounts,
                              walletPrices: walletPrices,
                              onToggle: (account) => setState(
                                () => account.selected = !account.selected,
                              ),
                              onToggleAll: _toggleAllTokens,
                              onPartialBurn: _partialBurn,
                            ),
                          ),
                    _loadingNfts
                        ? Center(
                            child: CircularProgressIndicator(
                              color: context.tibaneColors.orange,
                            ),
                          )
                        : RefreshIndicator(
                            color: context.tibaneColors.orange,
                            onRefresh: _loadNfts,
                            child: _NftsList(
                              nfts: _nfts,
                              onToggle: (nft) =>
                                  setState(() => nft.selected = !nft.selected),
                              onToggleAll: _toggleAllNfts,
                            ),
                          ),
                    _loadingDomains
                        ? Center(
                            child: CircularProgressIndicator(
                              color: context.tibaneColors.orange,
                            ),
                          )
                        : RefreshIndicator(
                            color: context.tibaneColors.orange,
                            onRefresh: _loadDomains,
                            child: _DomainsList(
                              domains: _domains,
                              onToggle: (domain) => setState(
                                () => domain.selected = !domain.selected,
                              ),
                              onToggleAll: _toggleAllDomains,
                            ),
                          ),
                  ],
                ),
        ),
        // Bottom action bar
        if (wallet.isConnected && _selectedCount > 0)
          _BottomBar(
            selectedCount: _selectedCount,
            burning: _burning,
            sponsoredMode: _sponsoredMode,
            tipPercent: _tipPercent,
            sponsoredCurrent: _sponsoredCurrent,
            sponsoredTotal: _sponsoredTotal,
            onBurn: _burnSelected,
            onToggleSponsored: (v) => setState(() => _sponsoredMode = v),
            onTipChanged: (v) => setState(() => _tipPercent = v),
          ),
      ],
    );
  }
}

class _NotConnectedView extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(40),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.account_balance_wallet_outlined,
              size: 48,
              color: context.tibaneColors.textDim,
            ),
            const SizedBox(height: 16),
            Text(
              context.l10n.incineratorConnectWallet,
              style: context.textTheme.bodyLarge?.copyWith(
                color: context.tibaneColors.textMuted,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}

class _ErrorView extends StatelessWidget {
  final String error;
  final VoidCallback onRetry;

  const _ErrorView({required this.error, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(40),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.error_outline,
              size: 48,
              color: context.tibaneColors.error,
            ),
            const SizedBox(height: 16),
            Text(
              error,
              style: TextStyle(color: context.tibaneColors.textMuted),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            OutlinedButton(
              onPressed: onRetry,
              child: Text(context.l10n.actionRetry),
            ),
          ],
        ),
      ),
    );
  }
}

class _TokensList extends StatelessWidget {
  final List<TokenAccount> accounts;
  final Map<String, double> walletPrices;
  final void Function(TokenAccount) onToggle;
  final void Function(bool?) onToggleAll;
  final void Function(TokenAccount)? onPartialBurn;

  const _TokensList({
    required this.accounts,
    required this.walletPrices,
    required this.onToggle,
    required this.onToggleAll,
    this.onPartialBurn,
  });

  @override
  Widget build(BuildContext context) {
    if (accounts.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          SizedBox(
            height: 240,
            child: Center(
              child: Text(
                context.l10n.incineratorNoTokenAccounts,
                style: TextStyle(color: context.tibaneColors.textMuted),
              ),
            ),
          ),
        ],
      );
    }

    final l10n = context.l10n;

    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        Row(
          children: [
            Checkbox(
              value: accounts.every((a) => a.selected)
                  ? true
                  : accounts.any((a) => a.selected)
                  ? null
                  : false,
              tristate: true,
              onChanged: onToggleAll,
              activeColor: context.tibaneColors.orange,
            ),
            Text(
              l10n.incineratorAccountCount(accounts.length),
              style: context.tibaneMono(
                fontSize: 12,
                color: context.tibaneColors.textMuted,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        for (final account in accounts)
          _TokenAccountTile(
            account: account,
            walletPrice: walletPrices[account.mint],
            onToggle: () => onToggle(account),
            onLongPress: onPartialBurn == null
                ? null
                : () => onPartialBurn!(account),
          ),
      ],
    );
  }
}

class _TokenAccountTile extends StatelessWidget {
  final TokenAccount account;
  final double? walletPrice;
  final VoidCallback onToggle;
  final VoidCallback? onLongPress;

  const _TokenAccountTile({
    required this.account,
    this.walletPrice,
    required this.onToggle,
    this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final metadataPrice = account.usdPrice;
    final price =
        metadataPrice != null && metadataPrice.isFinite && metadataPrice > 0
        ? metadataPrice
        : walletPrice;
    final value = price == null ? null : account.displayAmount * price;
    final roundedAmount =
        formatSpecialAssetAmount(
          account.amount,
          account.decimals,
          account.mint,
        ) ??
        formatTokenAmount(account.amount, account.decimals);
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: GestureDetector(
        onLongPress: onLongPress,
        child: TibaneCard(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          onTap: onToggle,
          child: Row(
            children: [
              Checkbox(
                value: account.selected,
                onChanged: (_) => onToggle(),
                activeColor: context.tibaneColors.orange,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                visualDensity: VisualDensity.compact,
              ),
              const SizedBox(width: 8),
              TokenIcon(
                imageUrl: account.imageUrl,
                mint: account.mint,
                symbol: account.symbol ?? account.displayName,
                size: 44.85,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      account.displayName,
                      style: TextStyle(
                        color: context.tibaneColors.text,
                        fontSize: 16.1,
                        fontWeight: FontWeight.w600,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      account.amount > BigInt.zero && roundedAmount == '0.00'
                          ? formatExactTokenAmount(
                              account.amount,
                              account.decimals,
                            )
                          : roundedAmount,
                      style: context.tibaneMono(
                        fontSize: 12.65,
                        color: context.tibaneColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 96),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      value != null && value.isFinite
                          ? '\$${value.toStringAsFixed(2)}'
                          : '—',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.tibaneMono(
                        fontSize: 11.25,
                        color: context.tibaneColors.textMuted,
                      ),
                    ),
                    if (account.isToken2022)
                      Container(
                        margin: const EdgeInsets.only(top: 2),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: TibaneColors.purple.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(3),
                        ),
                        child: Text(
                          'Token-2022',
                          style: context.tibaneMono(
                            fontSize: 8,
                            color: TibaneColors.purple,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NftsList extends StatelessWidget {
  final List<NftItem> nfts;
  final void Function(NftItem) onToggle;
  final void Function(bool?) onToggleAll;

  const _NftsList({
    required this.nfts,
    required this.onToggle,
    required this.onToggleAll,
  });

  @override
  Widget build(BuildContext context) {
    if (nfts.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          SizedBox(
            height: 240,
            child: Center(
              child: Text(
                context.l10n.incineratorNoNfts,
                style: TextStyle(color: context.tibaneColors.textMuted),
              ),
            ),
          ),
        ],
      );
    }

    final l10n = context.l10n;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.symmetric(horizontal: 20),
      children: [
        Row(
          children: [
            Checkbox(
              value: nfts.every((n) => n.selected)
                  ? true
                  : nfts.any((n) => n.selected)
                  ? null
                  : false,
              tristate: true,
              onChanged: onToggleAll,
              activeColor: context.tibaneColors.orange,
            ),
            Text(
              l10n.incineratorNftCount(nfts.length),
              style: context.tibaneMono(
                fontSize: 12,
                color: context.tibaneColors.textMuted,
              ),
            ),
            const Spacer(),
            Text(
              l10n.incineratorCompressedCount(
                nfts.where((n) => n.compressed).length,
              ),
              style: context.tibaneMono(
                fontSize: 12,
                color: context.tibaneColors.textDim,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ...nfts.map((n) => _NftTile(nft: n, onToggle: () => onToggle(n))),
      ],
    );
  }
}

class _NftTile extends StatelessWidget {
  final NftItem nft;
  final VoidCallback onToggle;

  const _NftTile({required this.nft, required this.onToggle});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: TibaneCard(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        onTap: onToggle,
        child: Row(
          children: [
            Checkbox(
              value: nft.selected,
              onChanged: (_) => onToggle(),
              activeColor: context.tibaneColors.orange,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              visualDensity: VisualDensity.compact,
            ),
            const SizedBox(width: 8),
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: context.tibaneColors.inset,
                borderRadius: BorderRadius.circular(8),
              ),
              child: nft.image != null
                  ? ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Image.network(
                        nft.image!,
                        width: 36,
                        height: 36,
                        fit: BoxFit.cover,
                        errorBuilder: (_, e, s) => Icon(
                          Icons.image,
                          size: 18,
                          color: context.tibaneColors.textDim,
                        ),
                      ),
                    )
                  : Icon(
                      Icons.image,
                      size: 18,
                      color: context.tibaneColors.textDim,
                    ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    nft.name,
                    style: TextStyle(
                      color: context.tibaneColors.text,
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (nft.collection != null)
                    Text(
                      shortenAddress(nft.collection!, chars: 4),
                      style: context.tibaneMono(
                        fontSize: 11,
                        color: context.tibaneColors.textMuted,
                      ),
                    ),
                ],
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Container(
                  margin: const EdgeInsets.only(top: 2),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color:
                        (nft.compressed
                                ? context.tibaneColors.cyan
                                : TibaneColors.purple)
                            .withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(3),
                  ),
                  child: Text(
                    nft.compressed ? 'cNFT' : 'NFT',
                    style: context.tibaneMono(
                      fontSize: 8,
                      color: nft.compressed
                          ? context.tibaneColors.cyan
                          : TibaneColors.purple,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _DomainsList extends StatelessWidget {
  final List<DomainItem> domains;
  final void Function(DomainItem) onToggle;
  final void Function(bool?) onToggleAll;

  const _DomainsList({
    required this.domains,
    required this.onToggle,
    required this.onToggleAll,
  });

  @override
  Widget build(BuildContext context) {
    if (domains.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          SizedBox(
            height: 240,
            child: Center(
              child: Text(
                context.l10n.incineratorNoDomains,
                style: TextStyle(color: context.tibaneColors.textMuted),
              ),
            ),
          ),
        ],
      );
    }

    final l10n = context.l10n;
    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        Row(
          children: [
            Checkbox(
              value: domains.every((d) => d.selected)
                  ? true
                  : domains.any((d) => d.selected)
                  ? null
                  : false,
              tristate: true,
              onChanged: onToggleAll,
              activeColor: context.tibaneColors.orange,
            ),
            Text(
              l10n.incineratorDomainCount(domains.length),
              style: context.tibaneMono(
                fontSize: 12,
                color: context.tibaneColors.textMuted,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ...domains.map(
          (d) => _DomainTile(domain: d, onToggle: () => onToggle(d)),
        ),
      ],
    );
  }
}

class _DomainTile extends StatelessWidget {
  final DomainItem domain;
  final VoidCallback onToggle;

  const _DomainTile({required this.domain, required this.onToggle});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: TibaneCard(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        onTap: onToggle,
        child: Row(
          children: [
            Checkbox(
              value: domain.selected,
              onChanged: (_) => onToggle(),
              activeColor: context.tibaneColors.orange,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              visualDensity: VisualDensity.compact,
            ),
            const SizedBox(width: 8),
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: context.tibaneColors.inset,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(
                Icons.language,
                size: 18,
                color: context.tibaneColors.textDim,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                domain.name,
                style: TextStyle(
                  color: context.tibaneColors.text,
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BottomBar extends StatelessWidget {
  final int selectedCount;
  final bool burning;
  final bool sponsoredMode;
  final double tipPercent;
  final int sponsoredCurrent;
  final int sponsoredTotal;
  final VoidCallback onBurn;
  final ValueChanged<bool> onToggleSponsored;
  final ValueChanged<double> onTipChanged;

  const _BottomBar({
    required this.selectedCount,
    required this.burning,
    required this.sponsoredMode,
    required this.tipPercent,
    required this.sponsoredCurrent,
    required this.sponsoredTotal,
    required this.onBurn,
    required this.onToggleSponsored,
    required this.onTipChanged,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
      decoration: BoxDecoration(
        color: context.tibaneColors.navigation,
        border: Border(top: BorderSide(color: context.tibaneColors.border)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Sponsored mode toggle
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        l10n.incineratorSelectedCount(selectedCount),
                        style: TextStyle(
                          color: context.tibaneColors.text,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          l10n.incineratorSponsored,
                          style: context.tibaneMono(
                            fontSize: 11,
                            color: context.tibaneColors.textMuted,
                          ),
                        ),
                        const SizedBox(width: 4),
                        SizedBox(
                          height: 24,
                          child: Switch(
                            value: sponsoredMode,
                            onChanged: burning ? null : onToggleSponsored,
                            activeTrackColor: context.tibaneColors.orange,
                            materialTapTargetSize:
                                MaterialTapTargetSize.shrinkWrap,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ],
            ),
            // Tip slider (only in sponsored mode)
            if (sponsoredMode) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  Text(
                    tipPercent.round() == 0
                        ? l10n.incineratorTipMinimum
                        : l10n.incineratorTipPercent(tipPercent.round()),
                    style: context.tibaneMono(
                      fontSize: 11,
                      color: context.tibaneColors.textMuted,
                    ),
                  ),
                  Expanded(
                    child: Slider(
                      value: tipPercent,
                      min: 0,
                      max: 100,
                      divisions: 100,
                      onChanged: burning ? null : onTipChanged,
                      activeColor: context.tibaneColors.orange,
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 8),
            // Progress indicator for sponsored burns
            if (burning && sponsoredMode && sponsoredTotal > 0) ...[
              Row(
                children: [
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: sponsoredCurrent / sponsoredTotal,
                        backgroundColor: context.tibaneColors.inset,
                        color: context.tibaneColors.orange,
                        minHeight: 4,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '$sponsoredCurrent/$sponsoredTotal',
                    style: context.tibaneMono(
                      fontSize: 11,
                      color: context.tibaneColors.textMuted,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
            ],
            // Burn button
            GradientButton(
              label: sponsoredMode
                  ? l10n.incineratorSponsoredBurn
                  : l10n.incineratorBurnButton,
              icon: Icons.local_fire_department,
              loading: burning,
              expanded: true,
              onPressed: onBurn,
            ),
          ],
        ),
      ),
    );
  }
}
