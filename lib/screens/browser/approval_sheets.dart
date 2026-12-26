import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:libwallet/libwallet.dart'
    show
        Account,
        AddNetworkRequest,
        ChainSwitchRequest,
        ConnectRequest,
        MessageSignRequest,
        Network,
        WatchAssetRequest;
import 'package:libwallet/libwallet.dart'
    show
        Amount,
        Asset,
        NetworkType,
        PendingRequest,
        TransactionSignRequest,
        TxSignEffect,
        TypedDataSummary,
        TypedDataToken;
import 'package:provider/provider.dart';

import '../../l10n/l10n.dart';
import '../../services/balances_store.dart';
import '../../services/wallet/unified_account.dart'
    show abbreviateAccountAddress;
import '../../theme/tibane_theme.dart';
import '../../utils/context_extensions.dart';
import '../../utils/amount.dart';
import '../../widgets/network_logos.dart';
import 'connect_consent.dart';

part 'signing_review.dart';

Future<bool> showTransactionSignSheet(
  BuildContext context, {
  required TransactionSignRequest req,
  required Uint8List payload,
  required String accountAddress,
}) async {
  final l10n = context.l10n;
  final blocking =
      req.willRevert || req.warnings.any((warning) => warning.isBlocking);
  return await _show(
        context,
        title: l10n.browserReviewTransferCall,
        host: req.host.isEmpty ? l10n.commonUnknown : req.host,
        approveLabel: l10n.actionApprove,
        canApprove: !blocking,
        requireReview: req.isWalletConnect,
        pinActions: true,
        showSiteIcon: !req.isWalletConnect,
        request: req,
        body: _transactionBody(context, req, payload, accountAddress),
      ) ??
      false;
}

Future<bool> showConnectSheet(
  BuildContext context, {
  required String host,
  required String accountAddress,
  ConnectRequest? request,
}) async {
  final l10n = context.l10n;
  final origin = request?.isWalletConnect == true
      ? host
      : request?.origin ?? host;
  final blocked =
      origin.isEmpty || (request != null && connectionBlocked(request));
  return await _show(
        context,
        title: l10n.browserApprovalConnectTitle,
        host: origin.isEmpty ? l10n.commonUnknown : origin,
        approveLabel: l10n.actionConnect,
        canApprove: !blocked,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (request != null)
              ConnectionIdentity(request: request)
            else ...[
              Text(l10n.connectConsentCheckAddress),
              const SizedBox(height: 16),
            ],
            _KeyValue(l10n.browserApprovalAccount, accountAddress),
            const SizedBox(height: 16),
            ConnectionPermissions(
              disclosure: request?.disclosure,
              permissions: request?.requestedPermissions ?? const [],
            ),
          ],
        ),
      ) ??
      false;
}

Future<bool> showSignSheet(
  BuildContext context, {
  required String host,
  required String verb,
  required Uint8List payload,
  required String accountAddress,
}) async {
  final l10n = context.l10n;
  final preview = _previewPayload(payload, l10n);
  return await _show(
        context,
        title: verb,
        requireReview: true,
        host: host,
        approveLabel: l10n.actionApprove,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _KeyValue(l10n.browserApprovalAccount, accountAddress),
            const SizedBox(height: 12),
            Text(
              l10n.browserApprovalPayload,
              style: TextStyle(
                color: context.tibaneColors.textMuted,
                fontSize: 12,
              ),
            ),
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: context.tibaneColors.inset,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                preview,
                style: context.tibaneMono(
                  fontSize: 11,
                  color: context.tibaneColors.textMuted,
                ),
              ),
            ),
          ],
        ),
      ) ??
      false;
}

/// Renders a [MessageSignRequest] approval sheet that adapts to the shape
/// of the message:
///   • EIP-712 typed data — shows domain, primaryType and the message
///     struct rather than the raw bytes
///   • SIWE / SIWS — shows the parsed "Sign in to `<domain>`" fields
///   • Plain personal_sign — shows the message as text (or hex preview)
Future<bool> showMessageSignSheet(
  BuildContext context, {
  required MessageSignRequest req,
  required String accountAddress,
}) async {
  final l10n = context.l10n;
  final host = req.host.isEmpty ? l10n.commonUnknown : req.host;
  final verb = _verbForMethod(l10n, req.method);
  final Widget body;
  if (req.structuredData != null) {
    body = _typedDataBody(l10n, req, accountAddress);
  } else if (req.isSiwe || req.isSiws) {
    body = _siweBody(l10n, req, accountAddress);
  } else {
    body = _plainMessageBody(context, l10n, req, accountAddress);
  }
  return await _show(
        context,
        title: verb,
        requireReview: true,
        host: host,
        request: req,
        canApprove: !req.warnings.any((warning) => warning.isBlocking),
        approveLabel: l10n.actionSign,
        body: body,
      ) ??
      false;
}

String _verbForMethod(AppLocalizations l10n, String method) {
  switch (method) {
    case 'eth_signTypedData':
    case 'eth_signTypedData_v3':
    case 'eth_signTypedData_v4':
      return l10n.browserApprovalSignTypedData;
    case 'personal_sign':
    case 'solana_signMessage':
    case 'mpurse_signMessage':
      return l10n.browserApprovalSignMessage;
    default:
      return method.isEmpty
          ? l10n.browserApprovalSignMessage
          : method.replaceAll('_', ' ');
  }
}

Widget _typedDataBody(
  AppLocalizations l10n,
  MessageSignRequest req,
  String accountAddress,
) {
  final domain = req.structuredDomain ?? const <String, dynamic>{};
  final primary = req.structuredPrimaryType;
  final contractLabel = req.verifyingContractLabel;
  final message =
      (req.structuredData?['message'] as Map?)?.cast<String, dynamic>() ??
      const <String, dynamic>{};
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _KeyValue(l10n.browserApprovalAccount, accountAddress),
      if (req.typedDataSummary case final summary?) _TypedSummary(summary),
      if (contractLabel.isNotEmpty) ...[
        const SizedBox(height: 12),
        _KeyValue(l10n.labelContract, contractLabel),
      ],
      if (primary.isNotEmpty) ...[
        const SizedBox(height: 12),
        _KeyValue(l10n.labelType, primary),
      ],
      if (domain.isNotEmpty) ...[
        const SizedBox(height: 14),
        _SectionLabel(l10n.browserApprovalDomain),
        const SizedBox(height: 6),
        _StructBox(map: domain),
      ],
      if (message.isNotEmpty) ...[
        const SizedBox(height: 14),
        _SectionLabel(l10n.browserApprovalMessage),
        const SizedBox(height: 6),
        _StructBox(map: message),
      ],
      if (req.warnings.isNotEmpty) ...[
        const SizedBox(height: 14),
        for (final w in req.warnings) _WarningRow(text: w.message),
      ],
    ],
  );
}

Widget _siweBody(
  AppLocalizations l10n,
  MessageSignRequest req,
  String accountAddress,
) {
  final f = req.siweFields;
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _KeyValue(l10n.browserApprovalAccount, accountAddress),
      const SizedBox(height: 12),
      _KeyValue(l10n.browserApprovalSignInTo, f['domain'] ?? '(unknown)'),
      if ((f['uri'] ?? '').isNotEmpty) ...[
        const SizedBox(height: 8),
        _KeyValue(l10n.browserApprovalUri, f['uri']!),
      ],
      if ((f['chainid'] ?? '').isNotEmpty) ...[
        const SizedBox(height: 8),
        _KeyValue(l10n.browserApprovalChain, f['chainid']!),
      ],
      if ((f['expirationtime'] ?? '').isNotEmpty) ...[
        const SizedBox(height: 8),
        _KeyValue(l10n.browserApprovalExpires, f['expirationtime']!),
      ],
      if (req.messageText.isNotEmpty || req.messageBytes.isNotEmpty) ...[
        const SizedBox(height: 14),
        _SectionLabel(l10n.browserApprovalMessage),
        SelectableText(
          req.messageText.isNotEmpty
              ? req.messageText
              : _previewPayload(req.messageBytes, l10n),
        ),
      ],
      if (req.warnings.isNotEmpty) ...[
        const SizedBox(height: 14),
        for (final w in req.warnings) _WarningRow(text: w.message),
      ],
    ],
  );
}

Widget _plainMessageBody(
  BuildContext context,
  AppLocalizations l10n,
  MessageSignRequest req,
  String accountAddress,
) {
  final preview = req.messageText.isNotEmpty
      ? req.messageText
      : _previewPayload(req.messageBytes, l10n);
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _KeyValue(l10n.browserApprovalAccount, accountAddress),
      const SizedBox(height: 12),
      _SectionLabel(l10n.browserApprovalMessage),
      const SizedBox(height: 6),
      Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: context.tibaneColors.inset,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          preview,
          style: context.tibaneMono(
            fontSize: 11,
            color: context.tibaneColors.textMuted,
          ),
        ),
      ),
      if (req.warnings.isNotEmpty) ...[
        const SizedBox(height: 14),
        for (final w in req.warnings) _WarningRow(text: w.message),
      ],
    ],
  );
}

/// Raw bytes shown in a review, bounded: a site can send a payload of any
/// size, and the approval waits until the review has been scrolled to its
/// end, so an unbounded dump would stall the sheet or bury the decision.
const _previewMaxBytes = 4096;
const _previewMaxChars = 16000;

String _previewPayload(Uint8List bytes, AppLocalizations l10n) {
  try {
    final text = utf8.decode(bytes, allowMalformed: false);
    if (text.runes.every(_isPrintable)) {
      if (text.length <= _previewMaxChars) return text;
      final shown = text.substring(0, _previewMaxChars);
      final hidden = bytes.length - utf8.encode(shown).length;
      return '$shown…\n${l10n.browserPayloadMoreBytes(hidden)}';
    }
  } catch (_) {}
  final shown = bytes.length > _previewMaxBytes
      ? bytes.sublist(0, _previewMaxBytes)
      : bytes;
  final hex = shown.map((b) => b.toRadixString(16).padLeft(2, '0')).join(' ');
  if (shown.length == bytes.length) return hex;
  return '$hex …\n${l10n.browserPayloadMoreBytes(bytes.length - shown.length)}';
}

bool _isPrintable(int rune) =>
    rune == 0x0a || rune == 0x09 || (rune >= 0x20 && rune != 0x7f);

Future<bool?> _show(
  BuildContext context, {
  required String title,
  required String host,
  required String approveLabel,
  required Widget body,
  bool canApprove = true,
  bool requireReview = false,
  bool pinActions = false,
  bool showSiteIcon = false,
  PendingRequest? request,
}) {
  return showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    backgroundColor: context.tibaneColors.card,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) {
      final peer = request?.isWalletConnect == true
          ? request?.claimedPeer
          : null;
      final content = Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: context.tibaneColors.textDim,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Text(title, style: ctx.textTheme.titleLarge),
            const SizedBox(height: 4),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (showSiteIcon) ...[
                  Icon(
                    Icons.language,
                    size: 16,
                    color: ctx.tibaneColors.textMuted,
                  ),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: Text(
                    host,
                    style: TextStyle(
                      color: ctx.tibaneColors.textMuted,
                      fontSize: 13,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            if (peer != null &&
                (peer.name.isNotEmpty || peer.url.isNotEmpty)) ...[
              _WarningRow(text: ctx.l10n.wcProposalConnectingTo),
              if (peer.name.isNotEmpty) Text(peer.name),
              if (peer.url.isNotEmpty) Text(peer.url),
              const Divider(height: 24),
            ],
            body,
            const SizedBox(height: 20),
          ],
        ),
      );
      Widget actions(bool reviewed) => Row(
        children: [
          Expanded(
            child: OutlinedButton(
              onPressed: () => Navigator.pop(ctx, false),
              style: OutlinedButton.styleFrom(
                foregroundColor: context.tibaneColors.textMuted,
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              child: Text(ctx.l10n.actionReject),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: FilledButton(
              onPressed: canApprove && reviewed
                  ? () => Navigator.pop(ctx, true)
                  : null,
              style: FilledButton.styleFrom(
                backgroundColor: context.tibaneColors.orange,
                foregroundColor: TibaneColors.black,
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              child: Text(
                approveLabel,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
          ),
        ],
      );
      return ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(ctx).height * .88,
        ),
        child: requireReview || pinActions
            ? _ReviewViewport(
                content: content,
                actions: actions,
                canApprove: canApprove,
                requireReview: requireReview,
              )
            : SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    content,
                    Padding(
                      padding: EdgeInsets.fromLTRB(
                        20,
                        0,
                        20,
                        20 + ctx.keyboardInset,
                      ),
                      child: actions(true),
                    ),
                  ],
                ),
              ),
      );
    },
  );
}

class _KeyValue extends StatelessWidget {
  final String k;
  final String v;

  const _KeyValue(this.k, this.v);

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 72,
          child: Text(
            k,
            style: TextStyle(
              color: context.tibaneColors.textMuted,
              fontSize: 12,
            ),
          ),
        ),
        Expanded(
          child: Text(
            v,
            style: context.tibaneMono(
              fontSize: 12,
              color: context.tibaneColors.text,
            ),
          ),
        ),
      ],
    );
  }
}

class _SectionLabel extends StatelessWidget {
  final String text;

  const _SectionLabel(this.text);

  @override
  Widget build(BuildContext context) {
    return Text(
      text.toUpperCase(),
      style: context.tibaneMono(
        fontSize: 10,
        color: context.tibaneColors.textDim,
      ),
    );
  }
}

/// Renders an EIP-712 struct (domain or message) as a flat indented list
/// of key→value lines. Nested maps recurse one level deep; deeper structs
/// fall back to JSON encoding.
class _StructBox extends StatelessWidget {
  final Map<String, dynamic> map;

  const _StructBox({required this.map});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: context.tibaneColors.inset,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final entry in map.entries)
            _row(context, entry.key, entry.value),
        ],
      ),
    );
  }

  Widget _row(BuildContext context, String key, dynamic value) {
    String rendered;
    if (value is Map || value is List) {
      try {
        rendered = const JsonEncoder.withIndent('  ').convert(value);
      } catch (_) {
        rendered = value.toString();
      }
    } else {
      rendered = '$value';
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: RichText(
        text: TextSpan(
          style: context.tibaneMono(
            fontSize: 11,
            color: context.tibaneColors.text,
          ),
          children: [
            TextSpan(
              text: '$key: ',
              style: context.tibaneMono(
                fontSize: 11,
                color: context.tibaneColors.textMuted,
              ),
            ),
            TextSpan(text: rendered),
          ],
        ),
      ),
    );
  }
}

/// Sheet for `AddNetworkRequest` — dApp wants the wallet to register a new
/// network without activating it. Returns true on approve.
Future<bool> showAddNetworkSheet(
  BuildContext context, {
  required AddNetworkRequest req,
}) async {
  final l10n = context.l10n;
  final n = req.network;
  if (n == null) return false;
  final body = Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _KeyValue(l10n.labelName, n.name),
      const SizedBox(height: 8),
      _KeyValue(l10n.labelType, n.type.name),
      const SizedBox(height: 8),
      _KeyValue(l10n.browserApprovalChainId, n.chainId),
      if (n.rpc.isNotEmpty) ...[
        const SizedBox(height: 8),
        _KeyValue('RPC', n.rpc),
      ],
      if (n.currencySymbol.isNotEmpty) ...[
        const SizedBox(height: 8),
        _KeyValue(l10n.browserApprovalCurrency, n.currencySymbol),
      ],
      if (req.alreadyExists) ...[
        const SizedBox(height: 14),
        _WarningRow(text: l10n.browserApprovalNetworkAlreadyExists),
      ],
      if (!req.isKnown) ...[
        const SizedBox(height: 14),
        _WarningRow(text: l10n.browserApprovalNetworkUnknown(n.chainId)),
      ],
      if (req.nameMismatch) ...[
        const SizedBox(height: 14),
        _WarningRow(
          text: l10n.browserApprovalNetworkNameMismatch(
            n.chainId,
            req.knownName,
          ),
        ),
      ],
    ],
  );
  return await _show(
        context,
        title: l10n.browserApprovalAddNetworkTitle,
        host: req.host.isEmpty ? '(unknown)' : req.host,
        approveLabel: l10n.actionAdd,
        body: body,
      ) ??
      false;
}

/// Sheet for `WatchAssetRequest` (EIP-747 wallet_watchAsset) — dApp wants
/// us to add a token to the wallet's tracked-assets list. Returns true on
/// approve.
Future<bool> showWatchAssetSheet(
  BuildContext context, {
  required WatchAssetRequest req,
}) async {
  final l10n = context.l10n;
  final isNft = req.assetType == 'ERC721' || req.assetType == 'ERC1155';
  final preview = req.address.length > 14
      ? '${req.address.substring(0, 8)}…${req.address.substring(req.address.length - 6)}'
      : req.address;
  final body = Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(
        children: [
          if (req.image.isNotEmpty)
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Image.network(
                req.image,
                width: 40,
                height: 40,
                errorBuilder: (_, _, _) => const _AssetIconFallback(),
              ),
            )
          else
            const _AssetIconFallback(),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  req.symbol.isEmpty ? l10n.tokensNoSymbol : req.symbol,
                  style: TextStyle(
                    color: context.tibaneColors.text,
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  req.assetType,
                  style: context.tibaneMono(
                    fontSize: 11,
                    color: context.tibaneColors.textMuted,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      const SizedBox(height: 16),
      _KeyValue(l10n.labelContract, preview),
      if (!isNft) ...[
        const SizedBox(height: 8),
        _KeyValue(l10n.labelDecimals, req.decimals.toString()),
      ],
      if (req.tokenId.isNotEmpty) ...[
        const SizedBox(height: 8),
        _KeyValue(l10n.browserApprovalTokenId, req.tokenId),
      ],
      if (req.addressLooksInvalid) ...[
        const SizedBox(height: 14),
        _WarningRow(text: l10n.browserApprovalAddressInvalid),
      ],
      if (req.isAlreadyTracked) ...[
        const SizedBox(height: 14),
        _WarningRow(text: l10n.browserApprovalAlreadyTracked),
      ],
    ],
  );
  return await _show(
        context,
        title: isNft
            ? l10n.browserApprovalAddNftTitle
            : l10n.browserApprovalAddTokenTitle,
        host: req.host.isEmpty ? '(unknown)' : req.host,
        approveLabel: l10n.actionAdd,
        body: body,
      ) ??
      false;
}

class _AssetIconFallback extends StatelessWidget {
  const _AssetIconFallback();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: context.tibaneColors.orange.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Icon(
        Icons.token_outlined,
        color: context.tibaneColors.orange,
        size: 22,
      ),
    );
  }
}

class ChainSwitchResult {
  final String? networkId;
  final String? accountId;

  const ChainSwitchResult({this.networkId, this.accountId});
}

/// Sheet for `ChainSwitchRequest` — either a confirm sheet for a specific
/// target network (`targetNetwork` non-null) or a picker over
/// `candidateNetworks`. Returns the picked network/account on approve, or
/// `null` on reject.
Future<ChainSwitchResult?> showChainSwitchSheet(
  BuildContext context, {
  required ChainSwitchRequest req,
}) async {
  return showModalBottomSheet<ChainSwitchResult?>(
    context: context,
    isScrollControlled: true,
    backgroundColor: context.tibaneColors.card,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => _ChainSwitchSheet(req: req),
  );
}

class _ChainSwitchSheet extends StatefulWidget {
  final ChainSwitchRequest req;

  const _ChainSwitchSheet({required this.req});

  @override
  State<_ChainSwitchSheet> createState() => _ChainSwitchSheetState();
}

class _ChainSwitchSheetState extends State<_ChainSwitchSheet> {
  Network? _pickedNetwork;
  Account? _pickedAccount;

  @override
  void initState() {
    super.initState();
    _pickedNetwork =
        widget.req.targetNetwork ??
        (widget.req.candidateNetworks.isNotEmpty
            ? widget.req.candidateNetworks.first
            : null);
    final accts = widget.req.candidateAccounts;
    if (accts.isNotEmpty) _pickedAccount = accts.first;
  }

  @override
  Widget build(BuildContext context) {
    final req = widget.req;
    final pickerMode = req.targetNetwork == null;
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 20,
        bottom: 20 + context.keyboardInset,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: context.tibaneColors.textDim,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            req.isNewNetwork
                ? context.l10n.browserApprovalAddAndSwitchTitle
                : context.l10n.browserApprovalSwitchNetworkTitle,
            style: context.textTheme.titleLarge,
          ),
          const SizedBox(height: 4),
          Text(
            req.host.isEmpty ? '(unknown)' : req.host,
            style: TextStyle(
              color: context.tibaneColors.textMuted,
              fontSize: 13,
            ),
          ),
          const SizedBox(height: 16),
          if (req.currentNetwork != null)
            _KeyValue(
              context.l10n.browserApprovalCurrent,
              req.currentNetwork!.name,
            ),
          const SizedBox(height: 12),
          if (pickerMode) ...[
            _SectionLabel(context.l10n.browserApprovalPickNetwork),
            const SizedBox(height: 6),
            RadioGroup<String>(
              groupValue: _pickedNetwork?.id,
              onChanged: (id) {
                setState(() {
                  _pickedNetwork = req.candidateNetworks.firstWhere(
                    (x) => x.id == id,
                  );
                });
              },
              child: Column(
                children: [
                  for (final n in req.candidateNetworks)
                    RadioListTile<String>(
                      value: n.id,
                      title: Text(
                        n.name,
                        style: TextStyle(color: context.tibaneColors.text),
                      ),
                      subtitle: Text(
                        'chainId ${n.chainId}',
                        style: context.tibaneMono(
                          fontSize: 11,
                          color: context.tibaneColors.textMuted,
                        ),
                      ),
                      activeColor: context.tibaneColors.orange,
                      dense: true,
                    ),
                ],
              ),
            ),
          ] else ...[
            _KeyValue(
              context.l10n.browserApprovalSwitchTo,
              req.targetNetwork!.name,
            ),
            const SizedBox(height: 8),
            _KeyValue(
              context.l10n.browserApprovalChainId,
              req.targetNetwork!.chainId,
            ),
            if (req.isNewNetwork) ...[
              const SizedBox(height: 14),
              _WarningRow(text: context.l10n.browserApprovalNetworkNotInWallet),
            ],
          ],
          if (req.candidateAccounts.length > 1) ...[
            const SizedBox(height: 12),
            _SectionLabel(context.l10n.browserApprovalPickAccount),
            const SizedBox(height: 6),
            RadioGroup<String>(
              groupValue: _pickedAccount?.id,
              onChanged: (id) {
                setState(() {
                  _pickedAccount = req.candidateAccounts.firstWhere(
                    (x) => x.id == id,
                  );
                });
              },
              child: Column(
                children: [
                  for (final a in req.candidateAccounts)
                    RadioListTile<String>(
                      value: a.id,
                      title: Text(
                        a.name.isEmpty ? a.type : a.name,
                        style: TextStyle(color: context.tibaneColors.text),
                      ),
                      subtitle: Text(
                        a.address,
                        overflow: TextOverflow.ellipsis,
                        style: context.tibaneMono(
                          fontSize: 11,
                          color: context.tibaneColors.textMuted,
                        ),
                      ),
                      activeColor: context.tibaneColors.orange,
                      dense: true,
                    ),
                ],
              ),
            ),
          ] else if (_pickedAccount != null) ...[
            const SizedBox(height: 8),
            _KeyValue(
              context.l10n.browserApprovalAccount,
              _pickedAccount!.address,
            ),
          ],
          const SizedBox(height: 20),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () => Navigator.pop(context),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: context.tibaneColors.textMuted,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  child: Text(context.l10n.actionReject),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton(
                  onPressed: _pickedNetwork == null || _pickedAccount == null
                      ? null
                      : () => Navigator.pop(
                          context,
                          ChainSwitchResult(
                            networkId: pickerMode ? _pickedNetwork!.id : null,
                            accountId: _pickedAccount!.id,
                          ),
                        ),
                  style: FilledButton.styleFrom(
                    backgroundColor: context.tibaneColors.orange,
                    foregroundColor: TibaneColors.black,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  child: Text(
                    req.isNewNetwork
                        ? context.l10n.browserApprovalAddAndSwitch
                        : context.l10n.browserApprovalSwitch,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _WarningRow extends StatelessWidget {
  final String text;

  const _WarningRow({required this.text});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.warning_amber_rounded,
            color: context.tibaneColors.warning,
            size: 16,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                color: context.tibaneColors.warning,
                fontSize: 12,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
