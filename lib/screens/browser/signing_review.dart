part of 'approval_sheets.dart';

/// The controls stay in view so a long request can always be declined.
/// Re-evaluate the end after a resize or expansion of the raw details.
class _ReviewViewport extends StatefulWidget {
  const _ReviewViewport({
    required this.content,
    required this.actions,
    required this.canApprove,
    required this.requireReview,
  });

  final Widget content;
  final Widget Function(bool reviewed) actions;
  final bool canApprove;
  final bool requireReview;

  @override
  State<_ReviewViewport> createState() => _ReviewViewportState();
}

class _ReviewViewportState extends State<_ReviewViewport> {
  final _controller = ScrollController();
  bool _reviewed = false;

  @override
  void initState() {
    super.initState();
    if (widget.requireReview && widget.canApprove) {
      _controller.addListener(_measure);
      WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
    }
  }

  void _measure() {
    if (!mounted ||
        !widget.requireReview ||
        !widget.canApprove ||
        !_controller.hasClients) {
      return;
    }
    final reachedEnd = _controller.position.extentAfter < 1;
    if (_reviewed != reachedEnd) setState(() => _reviewed = reachedEnd);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: NotificationListener<ScrollMetricsNotification>(
            onNotification: (notification) {
              if (notification.depth == 0) _measure();
              return false;
            },
            child: SingleChildScrollView(
              controller: _controller,
              child: widget.content,
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(20, 8, 20, 20 + context.keyboardInset),
          child: Column(
            children: [
              if (widget.requireReview && widget.canApprove && !_reviewed)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    context.l10n.browserReviewScroll,
                    style: context.textTheme.bodySmall,
                    textAlign: TextAlign.center,
                  ),
                ),
              widget.actions(!widget.requireReview || _reviewed),
            ],
          ),
        ),
      ],
    );
  }
}

String? _scaledAmount(String units, int? decimals, String symbol) {
  final value = BigInt.tryParse(units);
  if (value == null ||
      decimals == null ||
      decimals < 0 ||
      decimals > 255 ||
      symbol.isEmpty) {
    return null;
  }
  return '${formatExactTokenAmount(value, decimals)} $symbol';
}

// Match libwallet's simulation rule for effectively unlimited ERC-20 approvals.
bool _unlimited(String amount) =>
    (BigInt.tryParse(amount) ?? BigInt.zero) >= (BigInt.one << 128);

String _time(String formatted, String seconds) =>
    formatted.isNotEmpty ? formatted : '$seconds (Unix)';

/// The summary is additive. The exact domain and message follow it even
/// when the library recognises a familiar permit or marketplace order.
class _TypedSummary extends StatelessWidget {
  const _TypedSummary(this.summary);
  final TypedDataSummary summary;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final order = summary.protocol == 'seaport_order';
    final transfer =
        summary.protocol == 'permit2_transfer_from' ||
        summary.protocol == 'permit2_batch_transfer_from';
    final grants = summary.tokens;
    final zero = grants.isNotEmpty && grants.every((t) => t.amount == '0');
    final deadline = summary.protocol == 'dai_permit' && summary.deadline == '0'
        ? l10n.browserReviewNever
        : _time(summary.deadlineTime, summary.deadline);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Divider(height: 24),
        Text(
          order ? l10n.browserReviewOrder : l10n.browserReviewGrant,
          style: context.textTheme.titleMedium,
        ),
        if (order) ...[
          if (summary.offerer.isNotEmpty)
            _KeyValue(l10n.browserReviewMaker, summary.offerer),
          _SectionLabel(l10n.browserReviewOffer),
          for (final item in summary.offer) _OrderItem(item),
          _SectionLabel(l10n.browserReviewPayment),
          for (final item in summary.consideration) _OrderItem(item),
        ] else ...[
          Text(
            transfer
                ? l10n.browserReviewPermitTransfer
                : zero
                ? l10n.browserReviewZero
                : l10n.browserReviewGrantBody,
          ),
          if (summary.owner.isNotEmpty)
            _KeyValue(l10n.labelFrom, summary.owner),
          if (summary.spenderLabel.isNotEmpty)
            _KeyValue(l10n.labelName, summary.spenderLabel),
          if (summary.spender.isNotEmpty)
            _KeyValue(l10n.browserReviewSpender, summary.spender),
          for (final token in grants) ...[
            const SizedBox(height: 10),
            if (token.unlimited || _unlimited(token.amount))
              _WarningRow(text: l10n.browserReviewUnlimited),
            if (token.tokenLabel.isNotEmpty)
              _KeyValue(l10n.browserReviewToken, token.tokenLabel),
            if (token.token.isNotEmpty)
              _KeyValue(l10n.labelContract, token.token),
            if (token.amount.isNotEmpty)
              _KeyValue(
                l10n.browserReviewAllowance,
                _tokenAmount(l10n, token, token.amount),
              ),
            if (token.expiration.isNotEmpty)
              _KeyValue(
                l10n.browserApprovalExpires,
                token.expiration == '0'
                    ? l10n.browserReviewCurrentBlock
                    : _time(token.expirationTime, token.expiration),
              ),
          ],
        ],
        if (summary.deadline.isNotEmpty)
          _KeyValue(
            order ? l10n.browserApprovalExpires : l10n.browserReviewDeadline,
            deadline,
          ),
        const Divider(height: 24),
      ],
    );
  }
}

String _tokenAmount(
  AppLocalizations l10n,
  TypedDataToken token,
  String units,
) =>
    _scaledAmount(units, token.decimals, token.symbol) ??
    '$units ${l10n.browserReviewBaseUnits}';

class _OrderItem extends StatelessWidget {
  const _OrderItem(this.item);
  final TypedDataToken item;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (item.itemType.isNotEmpty)
            _KeyValue(l10n.labelType, item.itemType),
          if (item.token.isNotEmpty) _KeyValue(l10n.labelContract, item.token),
          if (item.identifier.isNotEmpty)
            _KeyValue(l10n.browserApprovalTokenId, item.identifier),
          if (item.startAmount.isNotEmpty)
            _KeyValue(
              l10n.browserReviewStart,
              _tokenAmount(l10n, item, item.startAmount),
            ),
          if (item.endAmount.isNotEmpty)
            _KeyValue(
              l10n.browserReviewEnd,
              _tokenAmount(l10n, item, item.endAmount),
            ),
          if (item.recipient.isNotEmpty)
            _KeyValue(l10n.labelTo, item.recipient),
        ],
      ),
    );
  }
}

/// Resolve display metadata from the request's network and an exact asset
/// key. An unrelated token with the same ticker must never supply a quote.
class _ReviewAssets {
  _ReviewAssets(this.network, List<Asset> assets) {
    final net = network;
    if (net == null || net.chainId.isEmpty) return;
    final prefix = '${net.type.name}.${net.chainId}.';
    for (final asset in assets) {
      if (asset.key.startsWith(prefix) && asset.testNet == net.testNet) {
        _byAddress[_key(asset.key.substring(prefix.length))] = asset;
      }
    }
  }

  final Network? network;
  final _byAddress = <String, Asset>{};
  String _key(String address) =>
      network?.type == NetworkType.evm ? address.toLowerCase() : address;

  String? formattedAmount(String units, String token) {
    final asset = _byAddress[_key(token)];
    return token == 'NATIVE'
        ? _scaledAmount(
            units,
            network?.currencyDecimals,
            network?.currencySymbol ?? '',
          )
        : _scaledAmount(units, asset?.amount.exp, asset?.symbol ?? '');
  }

  Widget amount(
    AppLocalizations l10n,
    String units, {
    required String token,
    String? label,
    bool allowance = false,
  }) {
    final asset = _byAddress[_key(token)];
    final native = token == 'NATIVE';
    final decimals = native ? network?.currencyDecimals : asset?.amount.exp;
    final formatted = formattedAmount(units, token);
    if (formatted == null) {
      return label == null
          ? _KeyValue(l10n.browserBaseUnits, units)
          : _KeyValue(label, '$units ${l10n.browserReviewBaseUnits}');
    }
    final value = _KeyValue(label ?? l10n.activityAmount, formatted);
    final quote = asset?.fiatQuote;
    if (allowance ||
        network?.testNet != false ||
        asset?.fiatCurrency != 'USD' ||
        quote == null ||
        quote.price <= 0 ||
        quote.price.isNaN ||
        DateTime.now().difference(quote.lastUpdate).abs() >
            const Duration(minutes: 15)) {
      return value;
    }
    final usd =
        Amount(BigInt.parse(units), decimals!).toDouble().abs() * quote.price;
    if (!usd.isFinite || usd <= 0) return value;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        value,
        _KeyValue('USD', usd < 0.01 ? '< 0.01' : '≈ ${usd.toStringAsFixed(2)}'),
      ],
    );
  }
}

bool _isTransferEffect(TxSignEffect effect) =>
    effect.isNative ||
    effect.isSplTransfer ||
    effect.isErc20Transfer ||
    effect.isBitcoinOutput ||
    effect.type == 'nft_transfer';

bool _isReadableEffect(TxSignEffect effect) =>
    _isTransferEffect(effect) ||
    effect.isErc20Approve ||
    effect.type == 'nft_approve' ||
    effect.type == 'nft_approval_for_all';

Widget _transactionBody(
  BuildContext context,
  TransactionSignRequest req,
  Uint8List payload,
  String account,
) {
  final l10n = context.l10n;
  final network = req.network;
  final assets = _ReviewAssets(
    network,
    context.read<BalancesStore?>()?.assets ?? const [],
  );
  final effects = req.effects;
  final args = req.decodedArgs;
  // libwallet 0.5.19 puts gas estimates and NFT ids on the wire but has no
  // typed getters for them. Read only these fields from the same request.
  final raw = req.rawValue;
  final data = raw is Map ? raw : const {};
  final evm = data['evmTransaction'];
  final tx = evm is Map ? evm : const {};
  final rawEffects = data['effects'];
  final extra = rawEffects is List
      ? rawEffects.whereType<Map>().toList()
      : const [];
  final limit = tx['gasLimit'] ?? tx['gas'] ?? data['gasLimit'];
  final price = tx['maxFeePerGas'] ?? tx['gasPrice'] ?? data['gasPrice'];
  final priority = tx['maxPriorityFeePerGas'] ?? data['maxPriorityFeePerGas'];
  final capped =
      tx['maxFeePerGas'] != null ||
      tx['format'] == 'eip1559' ||
      priority != null;
  final fee = _scaledAmount(req.feeAmount, req.feeDecimals, req.feeSymbol);
  final details = <String, dynamic>{
    if (tx.isNotEmpty) 'evmTransaction': tx,
    if (args.isNotEmpty) 'decodedArgs': args,
    if (effects.any((effect) => !_isReadableEffect(effect)))
      'effects': rawEffects,
    if (req.effectsUnavailable.isNotEmpty)
      'effectsUnavailable': req.effectsUnavailable,
  };
  final showApproval =
      req.decodedMethod == 'erc20_approve' &&
      args['spender'] != null &&
      !effects.any(
        (effect) =>
            effect.isErc20Approve &&
            effect.to.toLowerCase() ==
                args['spender']?.toString().toLowerCase() &&
            effect.token.toLowerCase() ==
                args['token']?.toString().toLowerCase() &&
            effect.amount == args['amount'],
      );
  final nativeTransfer =
      req.decodedMethod == 'native_transfer' &&
      effects.any(
        (effect) =>
            effect.isNative &&
            effect.amount == tx['value'] &&
            effect.to.toLowerCase() == tx['to']?.toString().toLowerCase(),
      );
  // Say so when the effects are missing, partial or not shown above, and
  // open the raw details when nothing at all could be decoded.
  final unverified =
      effects.isEmpty ||
      req.effectsUnavailable.isNotEmpty ||
      effects.any((effect) => !_isReadableEffect(effect));
  final onlyEffect = effects.length == 1 ? effects.single : null;
  final summary =
      onlyEffect != null &&
          !showApproval &&
          !req.willRevert &&
          req.effectsUnavailable.isEmpty &&
          _isTransferEffect(onlyEffect) &&
          onlyEffect.type != 'nft_transfer' &&
          (_sameAddress(onlyEffect.from, account, network) !=
              _sameAddress(onlyEffect.to, account, network))
      ? assets.formattedAmount(
          onlyEffect.amount,
          onlyEffect.isNative || onlyEffect.isBitcoinOutput
              ? 'NATIVE'
              : onlyEffect.token,
        )
      : null;
  final networkName =
      network?.type == NetworkType.solana &&
          network?.chainId == 'mainnet' &&
          network?.testNet == false
      ? 'Solana Mainnet'
      : req.networkName.isNotEmpty
      ? req.networkName
      : network?.name.isNotEmpty == true
      ? network!.name
      : req.networkId;
  final networkIcon = network == null ? null : networkLogoAsset(network);
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (summary != null) ...[
        Text(
          _sameAddress(onlyEffect!.from, account, network)
              ? l10n.browserReviewOutgoing
              : l10n.browserReviewIncoming,
          textAlign: TextAlign.center,
          style: context.textTheme.titleMedium,
        ),
        const SizedBox(height: 4),
        Text(
          summary,
          textAlign: TextAlign.center,
          style: context.textTheme.headlineSmall,
        ),
        const Divider(height: 24),
      ],
      if (networkName.isNotEmpty)
        _TransactionReviewRow(
          l10n.labelNetwork,
          networkName,
          icon: networkIcon,
        ),
      _TransactionReviewRow(
        l10n.browserApprovalAccount,
        abbreviateAccountAddress(account),
        semanticsValue: account,
      ),
      _TransactionReviewRow(
        l10n.sendEstimatedNetworkFee,
        fee ?? l10n.sendFeeUnavailable,
      ),
      if (tx['to'] case final String to when to.isNotEmpty && !nativeTransfer)
        _KeyValue(l10n.labelTo, to),
      if (tx['value'] case final String value
          when value != '0' && !nativeTransfer)
        assets.amount(
          l10n,
          value,
          token: 'NATIVE',
          label: l10n.browserReviewCurrentValue,
        ),
      if (req.willRevert)
        _WarningRow(
          text: req.revertReason.isEmpty
              ? l10n.activityFailed
              : req.revertReason,
        ),
      for (final warning in req.warnings)
        _WarningRow(
          text: warning.message.isEmpty ? warning.code : warning.message,
        ),
      if (showApproval)
        _effectBody(
          context,
          assets,
          account,
          TxSignEffect(
            type: req.decodedMethod,
            token: args['token']?.toString() ?? '',
            to: args['spender']?.toString() ?? '',
            amount: args['amount']?.toString() ?? '',
          ),
          args,
        ),
      for (final (index, effect) in effects.indexed)
        if (_isReadableEffect(effect))
          _effectBody(
            context,
            assets,
            account,
            effect,
            index < extra.length ? extra[index] : const {},
            amountInSummary: index == 0 && summary != null,
          ),
      for (final change in req.balanceChanges)
        if (_sameAddress(change.address, account, network))
          assets.amount(
            l10n,
            change.delta,
            token: 'NATIVE',
            label: l10n.browserReviewDelta,
          ),
      const Divider(height: 24),
      _WarningRow(
        text: unverified
            ? l10n.browserUnknownEffects
            : l10n.browserApproveTrustedSite,
      ),
      const Divider(height: 24),
      ExpansionTile(
        initiallyExpanded: effects.isEmpty,
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(bottom: 8),
        expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
        title: Text(l10n.browserReviewTechnicalDetails),
        children: [
          _KeyValue(l10n.browserApprovalAccount, account),
          if (network != null && network.chainId.isNotEmpty)
            _KeyValue(l10n.browserApprovalChainId, network.chainId),
          if (req.decodedMethod.isNotEmpty && req.decodedMethod != 'unknown')
            _KeyValue(l10n.browserReviewMethod, req.decodedMethod),
          if (limit != null) _KeyValue(l10n.browserReviewGasLimit, '$limit'),
          if (price != null)
            _KeyValue(
              capped ? l10n.browserReviewGasCap : l10n.browserReviewGasRate,
              '$price',
            ),
          if (priority != null)
            _KeyValue(l10n.browserReviewGasTip, '$priority'),
          if (details.isNotEmpty) _StructBox(map: details),
          if (payload.isNotEmpty) ...[
            const SizedBox(height: 8),
            _SectionLabel(l10n.browserApprovalPayload),
            SelectableText(_previewPayload(payload, l10n)),
          ],
        ],
      ),
    ],
  );
}

class _TransactionReviewRow extends StatelessWidget {
  const _TransactionReviewRow(
    this.label,
    this.value, {
    this.icon,
    this.semanticsValue,
  });

  final String label;
  final String value;
  final String? icon;
  final String? semanticsValue;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(color: context.tibaneColors.textMuted),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (icon != null) ...[
                  Image.asset(icon!, width: 18, height: 18),
                  const SizedBox(width: 6),
                ],
                Flexible(
                  child: Text(
                    value,
                    textAlign: TextAlign.end,
                    semanticsLabel: semanticsValue,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

bool _sameAddress(String address, String account, Network? network) =>
    address.isNotEmpty &&
    (network?.type == NetworkType.evm
        ? address.toLowerCase() == account.toLowerCase()
        : address == account);

Widget _effectBody(
  BuildContext context,
  _ReviewAssets assets,
  String account,
  TxSignEffect effect,
  Map extra, {
  bool amountInSummary = false,
}) {
  final l10n = context.l10n;
  final approval = effect.isErc20Approve;
  final nftApproval =
      effect.type == 'nft_approve' || effect.type == 'nft_approval_for_all';
  final outgoing = _sameAddress(effect.from, account, assets.network);
  final incoming = _sameAddress(effect.to, account, assets.network);
  final title = switch (effect.type) {
    'erc20_approve' =>
      effect.amount == '0' ? l10n.browserReviewZero : l10n.browserReviewGrant,
    'nft_approval_for_all' when extra['approved'] == true =>
      l10n.browserReviewCollectionGrant,
    'nft_approval_for_all' when extra['approved'] == false =>
      l10n.browserReviewCollectionRevoke,
    'nft_approval_for_all' || 'nft_approve' => l10n.browserReviewNftApproval,
    _ when outgoing && !incoming => l10n.browserReviewOutgoing,
    _ when incoming && !outgoing => l10n.browserReviewIncoming,
    _ => l10n.browserReviewTransfer,
  };
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (!amountInSummary) ...[
        const Divider(height: 24),
        Text(title, style: context.textTheme.titleMedium),
      ],
      if (approval && effect.amount != '0') Text(l10n.browserReviewGrantBody),
      if (approval && _unlimited(effect.amount))
        _WarningRow(text: l10n.browserReviewUnlimited),
      if (effect.token.isNotEmpty) _KeyValue(l10n.labelContract, effect.token),
      if (extra['tokenId'] != null)
        _KeyValue(l10n.browserApprovalTokenId, extra['tokenId'].toString()),
      if (effect.amount.isNotEmpty && !amountInSummary)
        assets.amount(
          l10n,
          effect.amount,
          token: effect.isNative || effect.isBitcoinOutput
              ? 'NATIVE'
              : effect.token,
          label: approval ? l10n.browserReviewAllowance : null,
          allowance: approval,
        ),
      if (effect.from.isNotEmpty) _KeyValue(l10n.labelFrom, effect.from),
      if (effect.to.isNotEmpty)
        _KeyValue(
          approval || nftApproval ? l10n.browserReviewSpender : l10n.labelTo,
          effect.to,
        ),
    ],
  );
}
