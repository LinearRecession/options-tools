import '../models.dart';
import 'expiration_parser.dart';

/// Deterministic parser that normalizes Polymarket Gamma markets into
/// verified [CryptoContract] instances or explicit [ParseResult.rejected]
/// diagnostics.
class ContractParser {
  final ExpirationParser _expirationParser;

  const ContractParser({
    ExpirationParser expirationParser = const ExpirationParser(),
  }) : _expirationParser = expirationParser;

  // Up/Down & short-interval disqualifiers.
  static final RegExp _upDownPhraseRegex = RegExp(
    r'\bup\s*(?:or|/|-)\s*down\b|\bup-or-down\b',
    caseSensitive: false,
  );
  static final RegExp _shortIntervalUpDownRegex = RegExp(
    r'\b(?:5|15)[-\s]?(?:m|min|minute|minutes)\b',
    caseSensitive: false,
  );

  // Range market disqualifiers.
  static final RegExp _betweenPriceRangeRegex = RegExp(
    r'\bbetween\s+(?:\$\s*(?:\d[\d,]*(?:\.\d+)?)\s*[kKmM]?|(?:\d[\d,]*(?:\.\d+)?)\s*(?:[kKmM]|USD|USDT))\s+and\s+(?:\$\s*(?:\d[\d,]*(?:\.\d+)?)\s*[kKmM]?|(?:\d[\d,]*(?:\.\d+)?)\s*(?:[kKmM]|USD|USDT))',
    caseSensitive: false,
  );
  static final RegExp _fromToPriceRangeRegex = RegExp(
    r'\bfrom\s+\$\s*\d[\d,]*(?:\.\d+)?\s*[kKmM]?\s+to\s+\$\s*\d[\d,]*(?:\.\d+)?\s*[kKmM]?',
    caseSensitive: false,
  );
  static final RegExp _dashPriceRangeRegex = RegExp(
    r'\$\s*\d[\d,]*(?:\.\d+)?\s*[kKmM]?\s*(?:-|–|—|to)\s*\$\s*\d[\d,]*(?:\.\d+)?\s*[kKmM]?',
    caseSensitive: false,
  );
  static final RegExp _slugRangeRegex = RegExp(
    r'\bbetween-[a-z0-9.]+-and-[a-z0-9.]+\b|price-range',
    caseSensitive: false,
  );
  static final RegExp _rangePhraseRegex = RegExp(
    r'\b(?:price\s+range|within\s+the\s+range|in\s+the\s+range)\b',
    caseSensitive: false,
  );

  // Multi-asset & non-BTC/ETH asset patterns.
  static final RegExp _multiAssetComparisonRegex = RegExp(
    r'\b(?:outperform|outperforms|outperforming|flip|flips|flippening|versus|vs\.?)\b|\b(?:btc[/_\s-]?eth|eth[/_\s-]?btc)\b',
    caseSensitive: false,
  );
  static final RegExp _compoundCryptoAliasRegex = RegExp(
    r'\b(?:bitcoin\s+cash|wrapped\s+bitcoin|ethereum\s+classic|staked\s+eth(?:er|ereum)?|lido\s+staked)\b',
    caseSensitive: false,
  );
  static final RegExp _unsupportedAssetNameRegex = RegExp(
    r'\b(?:solana|ripple|dogecoin|cardano|avalanche|chainlink|polkadot|litecoin|toncoin|polygon|arbitrum|optimism|aptos|shiba\s+inu|pepecoin|binance\s+coin|sui\s+network|near\s+protocol|tron)\b',
    caseSensitive: false,
  );
  static final RegExp _unsupportedDescriptionAssetNameRegex = RegExp(
    r'\b(?:solana|ripple|dogecoin|cardano|avalanche|polkadot|litecoin|toncoin|polygon|arbitrum|optimism|aptos|shiba\s+inu|pepecoin|binance\s+coin|sui\s+network|near\s+protocol|tron)\b',
    caseSensitive: false,
  );
  static final RegExp _unsupportedPairRegex = RegExp(
    r'\b(?:SOL|XRP|DOGE|ADA|AVAX|BNB|LINK|DOT|LTC|SUI|TON|MATIC|POL|BCH|ETC|TRX|SHIB|PEPE|ARB|OP|NEAR|APT|WBTC|STETH|CBETH)[/_-]?USDT?\b',
    caseSensitive: false,
  );
  static final RegExp _unsupportedTickerUpperRegex = RegExp(
    r'\b(?:SOL|XRP|DOGE|ADA|AVAX|BNB|LINK|DOT|LTC|SUI|MATIC|BCH|ETC|TRX|SHIB|PEPE|WBTC|STETH|CBETH)\b',
  );
  static final RegExp _unsupportedSlugTokenRegex = RegExp(
    r'(?:^|[-_/])(?:sol|xrp|doge|ada|avax|bnb|ltc|sui|bch|trx|shib|pepe|wbtc|steth|solana|ripple|dogecoin|cardano|avalanche|chainlink|polkadot|litecoin|toncoin)(?=$|[-_/])',
    caseSensitive: false,
  );

  static final RegExp _btcMentionRegex = RegExp(
    r'\b(?:bitcoin|btc|btcusdt|btc[/_\s-]?usdt)\b',
    caseSensitive: false,
  );
  static final RegExp _ethMentionRegex = RegExp(
    r'\b(?:ethereum|ether|eth|ethusdt|eth[/_\s-]?usdt)\b',
    caseSensitive: false,
  );

  // Resolution source & symbol verification.
  static final RegExp _unsupportedExchangeRegex = RegExp(
    r'\b(?:binance\.us|coinbase|chainlink|chain\.link|kraken|okx|bybit|bitstamp|gemini|kucoin|huobi|htx|gate\.io|coingecko|coinmarketcap|pyth|uniswap|deribit|cf\s+benchmarks|bitfinex|robinhood|yahoo)\b',
    caseSensitive: false,
  );
  static final RegExp _negatedExchangePhraseRegex = RegExp(
    r',?\s*\bnot\s+(?:according\s+to\s+|from\s+|on\s+)?(?:other\s+exchanges(?:\s+or\s+trading\s+pairs)?|[a-z0-9._-]+(?:\.[a-z]+)?)\b',
    caseSensitive: false,
  );
  static final RegExp _binanceUrlRegex = RegExp(
    r'https?://[^\s,;"\x27()]+',
    caseSensitive: false,
  );
  static final RegExp _binanceDomainRegex = RegExp(
    r'\bbinance\.com\b',
    caseSensitive: false,
  );
  static final RegExp _binanceWordRegex = RegExp(
    r'\bbinance\b',
    caseSensitive: false,
  );
  static final RegExp _btcUsdtPairRegex = RegExp(
    r'\b(?:BTC[/_\s-]?USDT|BTCUSDT)\b',
    caseSensitive: false,
  );
  static final RegExp _ethUsdtPairRegex = RegExp(
    r'\b(?:ETH[/_\s-]?USDT|ETHUSDT)\b',
    caseSensitive: false,
  );
  static final RegExp _unsupportedBtcEthPairRegex = RegExp(
    r'\b(?:BTC|ETH)[/_\s-]?(?:USD(?![TC])|USDC|FDUSD|BUSD|EUR|GBP|JPY)\b|\bBTC[/_\s-]?ETH\b|\bETH[/_\s-]?BTC\b',
    caseSensitive: false,
  );
  static final RegExp _oneMinuteIntervalRegex = RegExp(
    r'\b(?:1\s*m|1[-\s]?minutes?|one[-\s]?minutes?)\b',
    caseSensitive: false,
  );
  static final RegExp _conflictingIntervalRegex = RegExp(
    r'\b(?:(?:[2-9]|[1-9]\d+)\s*(?:m|min|minutes?)|(?:1|[2-9]|[1-9]\d+)\s*(?:h|hr|hrs|hours?|d|days?|w|weeks?)|hourly|daily|weekly)\b(?=\s*(?:candle|candles|chart|interval|bar))|"(?:5m|15m|30m|1h|4h|1d|1w)"',
    caseSensitive: false,
  );

  // Strike parsing helpers (date/time masking before bare numeric checks).
  static final RegExp _maskDatesRegex = RegExp(
    r'\b(?:20\d{2}-\d{2}-\d{2}(?:T\d{2}:\d{2}(?::\d{2})?(?:\.\d+)?(?:Z|[+-]\d{2}:?\d{2})?)?|\d{1,2}/\d{1,2}/20\d{2}|(?:January|Jan|February|Feb|March|Mar|April|Apr|May|June|Jun|July|Jul|August|Aug|September|Sept|Sep|October|Oct|November|Nov|December|Dec)\.?\s+\d{1,2}(?:st|nd|rd|th)?(?:\s*,?\s*20\d{2})?|\d{1,2}(?:st|nd|rd|th)?\s+(?:of\s+)?(?:January|Jan|February|Feb|March|Mar|April|Apr|May|June|Jun|July|Jul|August|Aug|September|Sept|Sep|October|Oct|November|Nov|December|Dec)\.?(?:\s*,?\s*20\d{2})?|(?:January|Jan|February|Feb|March|Mar|April|Apr|May|June|Jun|July|Jul|August|Aug|September|Sept|Sep|October|Oct|November|Nov|December|Dec)\.?\s+20\d{2})\b',
    caseSensitive: false,
  );
  static final RegExp _maskTimesRegex = RegExp(
    r'\b(?:\d{1,2}:\d{2}(?::\d{2})?\s*(?:AM|PM)?|\d{1,2}\s*(?:AM|PM))\s*(?:(?:in\s+the\s+)?(?:ET|EST|EDT|Eastern(?:\s+Time)?|UTC|GMT|PST|PDT|PT|CST|CDT|CT|MST|MDT|MT)(?:\s+timezone)?)?\b',
    caseSensitive: false,
  );
  static final RegExp _dollarStrikeRegex = RegExp(
    r'\$\s*((?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d+)?)\s*([kKmM])?(?![A-Za-z0-9_])',
  );
  static final RegExp _currencySuffixStrikeRegex = RegExp(
    r'(?<![\$\d.])((?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d+)?)\s*(?:([kK])\s*(?:USD|USDT)?|([mM])\s*(?:USD|USDT)|\s+(?:USD|USDT))(?![A-Za-z0-9_])',
  );
  static final RegExp _bareStrikeAfterVerbRegex = RegExp(
    r'\b(?:above|below|over|under|reach|hit|dip\s+to|drop\s+to|fall\s+to|exceed|at\s+least|at\s+most|greater\s+than|less\s+than|higher\s+than|lower\s+than)\s+((?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d+)?)\b',
    caseSensitive: false,
  );

  // Contract type & comparison cues.
  static final RegExp _yesClauseBoundaryRegex = RegExp(
    r'\bOtherwise\b|\bIf\s+not\b|\bThe\s+resolution\s+source\b|\bPlease\s+note\b',
    caseSensitive: false,
  );
  static final RegExp _touchCueRegex = RegExp(
    r'\bimmediately\s+resolve\b|\bat\s+any\s+time\b|\bany\s+Binance\b|\bany\s+1\s*[-]?\s*(?:m|min|minute)\b|\bduring\s+the\s+month\b|\bduring\s+the\s+(?:period|window)\b|\bHigh\s+price\b|\bLow\s+price\b',
    caseSensitive: false,
  );
  static final RegExp _highCueRegex = RegExp(
    r'\bHigh\s+price\b|\bHigh\b|\bfinal\s+High\b|\bcandle\s+High\b',
  );
  static final RegExp _lowCueRegex = RegExp(
    r'\bLow\s+price\b|\bLow\b|\bfinal\s+Low\b|\bcandle\s+Low\b',
  );
  static final RegExp _closeCueRegex = RegExp(
    r'"?Close"?\s+price|\bclosing\s+price\b|\bfinal\s+"?Close"?\b|\bclosing\s+at\b',
    caseSensitive: false,
  );
  static final RegExp _questionDownTouchRegex = RegExp(
    r'\b(?:dip|dips|dipping|drop|drops|dropping|fall|falls|falling|crash|crashes|crashing|sink|plunge)\b',
    caseSensitive: false,
  );
  static final RegExp _questionUpTouchOnlyRegex = RegExp(
    r'\b(?:surge|surges|climb|climbs|rally|rallies)\b',
    caseSensitive: false,
  );
  static final RegExp _questionAboveRegex = RegExp(
    r'\b(?:be\s+above|above|higher\s+than|greater\s+than|be\s+over)\b',
    caseSensitive: false,
  );
  static final RegExp _questionBelowRegex = RegExp(
    r'\b(?:be\s+below|below|lower\s+than|less\s+than|be\s+under)\b',
    caseSensitive: false,
  );

  static final RegExp _gteRegex = RegExp(
    r'equal\s+to\s+or\s+greater\s+than|greater\s+than\s+or\s+equal\s+to|equal\s+to\s+or\s+higher\s+than|higher\s+than\s+or\s+equal\s+to|at\s+or\s+above|at\s+least|>=',
    caseSensitive: false,
  );
  static final RegExp _lteRegex = RegExp(
    r'equal\s+to\s+or\s+less\s+than|less\s+than\s+or\s+equal\s+to|equal\s+to\s+or\s+lower\s+than|lower\s+than\s+or\s+equal\s+to|at\s+or\s+below|at\s+most|<=',
    caseSensitive: false,
  );
  static final RegExp _gtRegex = RegExp(
    r'\b(?:strictly\s+greater\s+than|strictly\s+higher\s+than|strictly\s+above|higher\s+than|greater\s+than|above|exceeds|exceed)\b|(?:price|close|closes|be)\s+over\b|(?<![<>=!])>(?!=)',
    caseSensitive: false,
  );
  static final RegExp _ltRegex = RegExp(
    r'\b(?:strictly\s+less\s+than|strictly\s+lower\s+than|strictly\s+below|lower\s+than|less\s+than|below)\b|(?:price|close|closes|be|falls?)\s+under\b|(?<!<)<(?![>=])',
    caseSensitive: false,
  );
  static final RegExp _touchVerbOperatorRegex = RegExp(
    r'\b(?:reaches|reach|hits|hit|touches|touch)\b',
    caseSensitive: false,
  );

  /// Deterministically parses and validates a [RawPolymarketMarket].
  ParseResult parse(RawPolymarketMarket market) {
    final tokenAssoc = _extractYesNoTokenIds(market);
    if (tokenAssoc.error != null) {
      return ParseResult.rejected(
        tokenAssoc.error!,
        qualityFlags: {QualityFlag.ambiguousRules},
      );
    }

    final question = market.question.trim();
    final description = market.description.trim();
    final slug = market.slug.trim();
    final eventSlug = _extractEventSlug(market);
    final resolutionSource = market.resolutionSource?.trim();

    if (question.isEmpty || description.isEmpty) {
      return ParseResult.rejected(
        'Market question and resolution description must both be non-empty',
        qualityFlags: {QualityFlag.ambiguousRules},
      );
    }

    // Reject 5-minute / 15-minute / Up-or-Down markets.
    if (_isUpOrDownMarket(
      market: market,
      question: question,
      description: description,
      slug: slug,
      eventSlug: eventSlug,
    )) {
      return ParseResult.rejected(
        'Short-interval or Up/Down markets are unsupported',
        qualityFlags: {QualityFlag.ambiguousRules},
      );
    }

    // Reject range markets.
    final yesClause = _extractYesClause(description);
    if (_isRangeMarket(
      question: question,
      yesClause: yesClause,
      slug: slug,
      eventSlug: eventSlug,
    )) {
      return ParseResult.rejected(
        'Range markets are unsupported',
        qualityFlags: {QualityFlag.ambiguousRules},
      );
    }

    // Verify single supported asset (BTC or ETH).
    final assetResult = _extractAndValidateAsset(
      question: question,
      description: description,
      slug: slug,
      eventSlug: eventSlug,
      resolutionSource: resolutionSource,
    );
    if (assetResult.error != null) {
      return ParseResult.rejected(
        assetResult.error!,
        qualityFlags: {QualityFlag.ambiguousRules},
      );
    }
    final asset = assetResult.asset!;

    // Verify Binance BTCUSDT/ETHUSDT resolution source and 1m interval.
    final sourceError = _validateResolutionSourceAndInterval(
      asset: asset,
      description: description,
      resolutionSource: resolutionSource,
    );
    if (sourceError != null) {
      return ParseResult.rejected(
        sourceError,
        qualityFlags: {QualityFlag.unsupportedResolutionSource},
      );
    }

    // Extract single unambiguous strike.
    final strikeResult = _extractSingleStrike(
      question: question,
      yesClause: yesClause,
    );
    if (strikeResult.error != null) {
      return ParseResult.rejected(
        strikeResult.error!,
        qualityFlags: {QualityFlag.ambiguousRules},
      );
    }
    final strike = strikeResult.strike!;

    // Determine contract type and comparison operator from rules + question.
    final semantics = _parseContractSemantics(
      question: question,
      yesClause: yesClause,
    );
    if (semantics.error != null) {
      return ParseResult.rejected(
        semantics.error!,
        qualityFlags: semantics.flags,
      );
    }
    final type = semantics.type!;
    final comparison = semantics.comparison!;

    // Parse expiration / observation window using IANA America/New_York.
    DateTime? observationStartUtc;
    DateTime expiryUtc;
    if (type.isTouch) {
      final windowRes = _expirationParser.parseTouchWindow(
        question: question,
        description: description,
        slug: slug,
        eventSlug: eventSlug,
        startDate: market.startDate,
        endDate: market.endDate,
      );
      if (!windowRes.isValid) {
        return ParseResult.rejected(
          windowRes.errorMessage ?? 'Unparseable touch observation window',
          qualityFlags: {_mapExpirationErrorFlag(windowRes.errorKind!)},
        );
      }
      observationStartUtc = windowRes.observationStartUtc!;
      expiryUtc = windowRes.expiryUtc!;
    } else {
      final deadlineRes = _expirationParser.parseExpiryDeadline(
        question: question,
        description: description,
        slug: slug,
        eventSlug: eventSlug,
        startDate: market.startDate,
        endDate: market.endDate,
      );
      if (!deadlineRes.isValid) {
        return ParseResult.rejected(
          deadlineRes.errorMessage ?? 'Missing or unparseable expiry deadline',
          qualityFlags: {_mapExpirationErrorFlag(deadlineRes.errorKind!)},
        );
      }
      expiryUtc = deadlineRes.expiryUtc!;
    }

    final contract = CryptoContract(
      marketId: market.id,
      conditionId: market.conditionId,
      yesTokenId: tokenAssoc.yesTokenId!,
      noTokenId: tokenAssoc.noTokenId!,
      eventSlug: eventSlug,
      marketSlug: market.slug,
      question: market.question,
      resolutionRules: market.description,
      resolutionSource: market.resolutionSource,
      asset: asset,
      type: type,
      comparison: comparison,
      strike: strike,
      observationStartUtc: observationStartUtc,
      expiryUtc: expiryUtc,
      resolutionSymbol: asset.binanceSymbol,
      observationInterval: '1m',
      acceptingOrders: market.acceptingOrders,
    );

    return ParseResult.supported(contract);
  }

  ({String? yesTokenId, String? noTokenId, String? error})
      _extractYesNoTokenIds(RawPolymarketMarket market) {
    if (market.outcomes.length != 2 ||
        market.clobTokenIds.length != market.outcomes.length) {
      return (
        yesTokenId: null,
        noTokenId: null,
        error: 'Market must have exactly 2 outcomes and matching clobTokenIds',
      );
    }

    int? yesIndex;
    int? noIndex;
    for (var i = 0; i < market.outcomes.length; i++) {
      final label = market.outcomes[i].trim().toLowerCase();
      if (label == 'yes') {
        if (yesIndex != null) {
          return (
            yesTokenId: null,
            noTokenId: null,
            error: 'Duplicate Yes outcome label',
          );
        }
        yesIndex = i;
      } else if (label == 'no') {
        if (noIndex != null) {
          return (
            yesTokenId: null,
            noTokenId: null,
            error: 'Duplicate No outcome label',
          );
        }
        noIndex = i;
      } else {
        return (
          yesTokenId: null,
          noTokenId: null,
          error: 'Unsupported outcome label "${market.outcomes[i]}" '
              '(expected Yes/No)',
        );
      }
    }

    if (yesIndex == null || noIndex == null) {
      return (
        yesTokenId: null,
        noTokenId: null,
        error: 'Missing Yes/No outcome labels',
      );
    }

    final yesTokenId = market.clobTokenIds[yesIndex].trim();
    final noTokenId = market.clobTokenIds[noIndex].trim();
    if (yesTokenId.isEmpty || noTokenId.isEmpty) {
      return (
        yesTokenId: null,
        noTokenId: null,
        error: 'Missing Yes or No token ID',
      );
    }
    if (yesTokenId == noTokenId) {
      return (
        yesTokenId: null,
        noTokenId: null,
        error: 'Yes and No token IDs must be distinct',
      );
    }

    return (yesTokenId: yesTokenId, noTokenId: noTokenId, error: null);
  }

  String? _extractEventSlug(RawPolymarketMarket market) {
    final direct = market.eventSlug?.trim();
    if (direct != null && direct.isNotEmpty) {
      return direct;
    }
    final events = market.rawJson['events'];
    if (events is List && events.isNotEmpty) {
      final first = events.first;
      if (first is Map) {
        final slug = first['slug'];
        if (slug is String && slug.trim().isNotEmpty) {
          return slug.trim();
        }
      }
    }
    return null;
  }

  bool _isUpOrDownMarket({
    required RawPolymarketMarket market,
    required String question,
    required String description,
    required String slug,
    required String? eventSlug,
  }) {
    final lowerOutcomes =
        market.outcomes.map((o) => o.trim().toLowerCase()).toSet();
    if (lowerOutcomes.contains('up') || lowerOutcomes.contains('down')) {
      return true;
    }
    for (final field in [question, description, slug, eventSlug]) {
      if (field == null || field.isEmpty) continue;
      if (_upDownPhraseRegex.hasMatch(field) ||
          _shortIntervalUpDownRegex.hasMatch(field)) {
        return true;
      }
    }
    return false;
  }

  bool _isRangeMarket({
    required String question,
    required String yesClause,
    required String slug,
    required String? eventSlug,
  }) {
    for (final field in [question, yesClause]) {
      if (_betweenPriceRangeRegex.hasMatch(field) ||
          _fromToPriceRangeRegex.hasMatch(field) ||
          _dashPriceRangeRegex.hasMatch(field) ||
          _rangePhraseRegex.hasMatch(field)) {
        return true;
      }
    }
    for (final s in [slug, eventSlug]) {
      if (s == null || s.isEmpty) continue;
      if (_slugRangeRegex.hasMatch(s)) {
        return true;
      }
    }
    return false;
  }

  ({CryptoAsset? asset, String? error}) _extractAndValidateAsset({
    required String question,
    required String description,
    required String slug,
    required String? eventSlug,
    required String? resolutionSource,
  }) {
    for (final field in [
      question,
      slug,
      if (eventSlug != null) eventSlug,
    ]) {
      if (_multiAssetComparisonRegex.hasMatch(field) ||
          _compoundCryptoAliasRegex.hasMatch(field) ||
          _unsupportedAssetNameRegex.hasMatch(field) ||
          _unsupportedPairRegex.hasMatch(field) ||
          _unsupportedTickerUpperRegex.hasMatch(field)) {
        return (
          asset: null,
          error: 'Multi-asset or non-BTC/ETH market is unsupported',
        );
      }
    }

    for (final field in [
      description,
      if (resolutionSource != null) resolutionSource,
    ]) {
      if (_multiAssetComparisonRegex.hasMatch(field) ||
          _compoundCryptoAliasRegex.hasMatch(field) ||
          _unsupportedDescriptionAssetNameRegex.hasMatch(field) ||
          _unsupportedPairRegex.hasMatch(field) ||
          _unsupportedTickerUpperRegex.hasMatch(field)) {
        return (
          asset: null,
          error: 'Multi-asset or non-BTC/ETH market is unsupported',
        );
      }
    }

    for (final slugField in [slug, if (eventSlug != null) eventSlug]) {
      if (_unsupportedSlugTokenRegex.hasMatch(slugField)) {
        return (
          asset: null,
          error: 'Unsupported asset detected in market slug',
        );
      }
    }

    final foundAssets = <CryptoAsset>{};
    CryptoAsset? questionAsset;
    CryptoAsset? descriptionAsset;

    for (final entry in [
      (label: 'question', text: question),
      (label: 'description', text: description),
      (label: 'slug', text: slug),
      if (eventSlug != null) (label: 'eventSlug', text: eventSlug),
      if (resolutionSource != null)
        (label: 'resolutionSource', text: resolutionSource),
    ]) {
      final hasBtc = _btcMentionRegex.hasMatch(entry.text);
      final hasEth = _ethMentionRegex.hasMatch(entry.text);
      if (hasBtc && hasEth) {
        return (
          asset: null,
          error: 'Multi-asset BTC/ETH market is unsupported',
        );
      }
      if (hasBtc) {
        foundAssets.add(CryptoAsset.btc);
        if (entry.label == 'question') questionAsset = CryptoAsset.btc;
        if (entry.label == 'description') descriptionAsset = CryptoAsset.btc;
      } else if (hasEth) {
        foundAssets.add(CryptoAsset.eth);
        if (entry.label == 'question') questionAsset = CryptoAsset.eth;
        if (entry.label == 'description') descriptionAsset = CryptoAsset.eth;
      }
    }

    if (foundAssets.length > 1) {
      return (
        asset: null,
        error: 'Conflicting underlying assets across market fields',
      );
    }
    if (foundAssets.isEmpty) {
      return (
        asset: null,
        error: 'Missing supported asset (BTC or ETH)',
      );
    }

    if (questionAsset != null &&
        descriptionAsset != null &&
        questionAsset != descriptionAsset) {
      return (
        asset: null,
        error: 'Question asset conflicts with resolution rules asset',
      );
    }

    return (asset: foundAssets.single, error: null);
  }

  String? _validateResolutionSourceAndInterval({
    required CryptoAsset asset,
    required String description,
    required String? resolutionSource,
  }) {
    if (resolutionSource != null && resolutionSource.isNotEmpty) {
      if (_unsupportedExchangeRegex.hasMatch(resolutionSource)) {
        return 'Unsupported resolutionSource exchange: "$resolutionSource"';
      }
      final uri = Uri.tryParse(resolutionSource);
      if (uri != null && uri.hasScheme && uri.host.isNotEmpty) {
        final host = uri.host.toLowerCase();
        if (host != 'binance.com' && !host.endsWith('.binance.com')) {
          return 'Unsupported resolutionSource host "$host" '
              '(expected binance.com)';
        }
        final pairError = _checkUrlTradingPair(uri, asset);
        if (pairError != null) {
          return pairError;
        }
      } else if (!_binanceWordRegex.hasMatch(resolutionSource)) {
        return 'Unsupported resolutionSource: "$resolutionSource"';
      }
    }

    // Inspect description for unsupported exchanges (stripping explicit
    // "not other exchanges / not Coinbase" disclaimers).
    final strippedDesc =
        description.replaceAll(_negatedExchangePhraseRegex, '');
    if (_unsupportedExchangeRegex.hasMatch(strippedDesc)) {
      return 'Unsupported exchange/oracle mentioned in resolution rules';
    }

    // Verify Binance.com URL(s) in description as well.
    var sawBinanceDomain = _binanceDomainRegex.hasMatch(description);
    if (resolutionSource != null &&
        _binanceDomainRegex.hasMatch(resolutionSource)) {
      sawBinanceDomain = true;
    }

    for (final urlMatch in _binanceUrlRegex.allMatches(description)) {
      final urlText = urlMatch.group(0)!.replaceAll(RegExp(r'[.,;)\]]+$'), '');
      final uri = Uri.tryParse(urlText);
      if (uri == null || uri.host.isEmpty) {
        continue;
      }
      final host = uri.host.toLowerCase();
      if (host != 'binance.com' && !host.endsWith('.binance.com')) {
        return 'Unsupported URL host "$host" in resolution rules';
      }
      sawBinanceDomain = true;
      final pairError = _checkUrlTradingPair(uri, asset);
      if (pairError != null) {
        return pairError;
      }
    }

    if (!sawBinanceDomain || !_binanceWordRegex.hasMatch(description)) {
      return 'Resolution rules must specify verified binance.com source';
    }

    // Verify expected trading pair and reject non-USDT / cross pairs.
    final combinedForPair = '${resolutionSource ?? ''} $description';
    if (_unsupportedBtcEthPairRegex.hasMatch(combinedForPair)) {
      return 'Unsupported trading pair in resolution source/rules '
          '(expected ${asset.binanceSymbol})';
    }

    final expectedPairRegex =
        asset == CryptoAsset.btc ? _btcUsdtPairRegex : _ethUsdtPairRegex;
    if (!expectedPairRegex.hasMatch(combinedForPair)) {
      return 'Missing verified ${asset.symbol}/USDT trading pair in '
          'resolution source/rules';
    }
    final wrongAssetPairRegex =
        asset == CryptoAsset.btc ? _ethUsdtPairRegex : _btcUsdtPairRegex;
    if (wrongAssetPairRegex.hasMatch(combinedForPair)) {
      return 'Conflicting trading pair in resolution source/rules';
    }

    // Verify 1m observation interval.
    if (_conflictingIntervalRegex.hasMatch(description)) {
      return 'Unsupported candle interval in resolution rules (expected 1m)';
    }
    if (!_oneMinuteIntervalRegex.hasMatch(description)) {
      return 'Missing 1m observation interval in resolution rules';
    }

    return null;
  }

  String? _checkUrlTradingPair(Uri uri, CryptoAsset asset) {
    final full = '${uri.path} ${uri.query}';
    final hasBtc = _btcUsdtPairRegex.hasMatch(full);
    final hasEth = _ethUsdtPairRegex.hasMatch(full);
    if (_unsupportedBtcEthPairRegex.hasMatch(full)) {
      return 'Unsupported trading pair in Binance URL "${uri.toString()}"';
    }
    if (asset == CryptoAsset.btc && hasEth) {
      return 'Binance URL pair ETH_USDT conflicts with BTC market';
    }
    if (asset == CryptoAsset.eth && hasBtc) {
      return 'Binance URL pair BTC_USDT conflicts with ETH market';
    }
    final tradeSegment = RegExp(
      r'(?:/trade/|/futures/|symbol=)([A-Z0-9]{2,10})[_-]?([A-Z0-9]{2,10})',
    ).firstMatch(full.toUpperCase());
    if (tradeSegment != null) {
      final pair = '${tradeSegment.group(1)}${tradeSegment.group(2)}';
      if (pair != asset.binanceSymbol) {
        return 'Unsupported Binance URL trading pair "$pair" '
            '(expected ${asset.binanceSymbol})';
      }
    }
    return null;
  }

  ({double? strike, String? error}) _extractSingleStrike({
    required String question,
    required String yesClause,
  }) {
    final qStrikes = _extractStrikesFromText(
      question,
      allowBareAfterVerb: true,
    );
    if (qStrikes.error != null) {
      return (strike: null, error: qStrikes.error);
    }

    final dStrikes = _extractStrikesFromText(
      yesClause,
      allowBareAfterVerb: false,
    );
    if (dStrikes.error != null) {
      return (strike: null, error: dStrikes.error);
    }

    if (qStrikes.values.length > 1) {
      return (
        strike: null,
        error: 'Ambiguous multi-strike question: ${qStrikes.values}',
      );
    }
    if (dStrikes.values.length > 1) {
      return (
        strike: null,
        error: 'Ambiguous multi-strike resolution rules: ${dStrikes.values}',
      );
    }

    if (qStrikes.values.isNotEmpty && dStrikes.values.isNotEmpty) {
      final q = qStrikes.values.single;
      final d = dStrikes.values.single;
      if ((q - d).abs() > 1e-6) {
        return (
          strike: null,
          error: 'Conflicting strikes between question ($q) and rules ($d)',
        );
      }
      return (strike: q, error: null);
    }

    if (qStrikes.values.length == 1) {
      return (strike: qStrikes.values.single, error: null);
    }
    if (dStrikes.values.length == 1) {
      return (strike: dStrikes.values.single, error: null);
    }

    return (
      strike: null,
      error: 'Missing unambiguous strike price in question/rules',
    );
  }

  ({List<double> values, String? error}) _extractStrikesFromText(
    String text, {
    required bool allowBareAfterVerb,
  }) {
    final masked = text
        .replaceAll(_maskDatesRegex, ' <DATE> ')
        .replaceAll(_maskTimesRegex, ' <TIME> ');

    final matches = <({int start, int end, double value})>[];

    void addMatch(int start, int end, String rawNum, String? suffix) {
      for (final existing in matches) {
        if (start < existing.end && end > existing.start) return;
      }
      final exponent = switch (suffix?.toLowerCase()) {
        'k' => 3,
        'm' => 6,
        _ => 0,
      };
      final parsed = _parseDecimalWithExponent(rawNum, exponent);
      if (parsed == null || !parsed.isFinite || parsed <= 0.0) {
        return;
      }
      matches.add((start: start, end: end, value: parsed));
    }

    for (final m in _dollarStrikeRegex.allMatches(masked)) {
      final rawNum = m.group(1)!;
      final suffix = m.group(2);
      final exponent = switch (suffix?.toLowerCase()) {
        'k' => 3,
        'm' => 6,
        _ => 0,
      };
      final parsed = _parseDecimalWithExponent(rawNum, exponent);
      if (parsed == null || !parsed.isFinite || parsed <= 0.0) {
        return (
          values: const [],
          error: 'Invalid non-positive strike "${m.group(0)}"',
        );
      }
      addMatch(m.start, m.end, rawNum, suffix);
    }

    for (final m in _currencySuffixStrikeRegex.allMatches(masked)) {
      addMatch(
        m.start,
        m.end,
        m.group(1)!,
        m.group(2) ?? m.group(3),
      );
    }

    if (matches.isEmpty && allowBareAfterVerb) {
      for (final m in _bareStrikeAfterVerbRegex.allMatches(masked)) {
        addMatch(m.start, m.end, m.group(1)!, null);
      }
    }

    return (
      values: matches.map((e) => e.value).toList(),
      error: null,
    );
  }

  double? _parseDecimalWithExponent(String rawNumber, int exponent) {
    final clean = rawNumber.replaceAll(',', '').trim();
    if (clean.isEmpty) return null;
    if (exponent == 0) {
      return double.tryParse(clean);
    }
    final dotIndex = clean.indexOf('.');
    if (dotIndex < 0) {
      return double.tryParse('$clean${'0' * exponent}');
    }
    final intPart = clean.substring(0, dotIndex);
    final fracPart = clean.substring(dotIndex + 1);
    if (exponent >= fracPart.length) {
      final zeros = '0' * (exponent - fracPart.length);
      return double.tryParse('$intPart$fracPart$zeros');
    }
    final shifted = '$intPart${fracPart.substring(0, exponent)}'
        '.${fracPart.substring(exponent)}';
    return double.tryParse(shifted);
  }

  String _extractYesClause(String description) {
    final boundaryMatch = _yesClauseBoundaryRegex.firstMatch(description);
    final head = boundaryMatch != null
        ? description.substring(0, boundaryMatch.start)
        : description;
    return head.trim();
  }

  ({
    ContractType? type,
    ComparisonOperator? comparison,
    String? error,
    Set<QualityFlag> flags,
  }) _parseContractSemantics({
    required String question,
    required String yesClause,
  }) {
    final hasTouchCue = _touchCueRegex.hasMatch(yesClause) ||
        _highCueRegex.hasMatch(yesClause) ||
        _lowCueRegex.hasMatch(yesClause);
    final hasHighCue = _highCueRegex.hasMatch(yesClause);
    final hasLowCue = _lowCueRegex.hasMatch(yesClause);
    final hasCloseCue = _closeCueRegex.hasMatch(yesClause);

    if (hasHighCue && hasLowCue) {
      return (
        type: null,
        comparison: null,
        error: 'Conflicting High and Low price references in resolution rules',
        flags: {QualityFlag.ambiguousRules},
      );
    }
    if ((hasHighCue || hasLowCue) && hasCloseCue) {
      return (
        type: null,
        comparison: null,
        error: 'Conflicting Close and High/Low price references in rules',
        flags: {QualityFlag.ambiguousRules},
      );
    }
    if (!hasTouchCue && !hasCloseCue) {
      return (
        type: null,
        comparison: null,
        error: 'Resolution rules do not specify Close, High, or Low evaluation',
        flags: {QualityFlag.ambiguousRules},
      );
    }

    final opRes = _extractComparisonOperator(
      yesClause: yesClause,
      isTouch: hasTouchCue,
      hasHighCue: hasHighCue,
      hasLowCue: hasLowCue,
    );
    if (opRes.error != null) {
      return (
        type: null,
        comparison: null,
        error: opRes.error,
        flags: {QualityFlag.ambiguousRules},
      );
    }
    final comparison = opRes.operator!;

    final qSaysAbove = _questionAboveRegex.hasMatch(question);
    final qSaysBelow = _questionBelowRegex.hasMatch(question);
    final qSaysDownTouch = _questionDownTouchRegex.hasMatch(question);
    final qSaysUpTouchOnly = _questionUpTouchOnlyRegex.hasMatch(question);
    final qSaysAnyTouch = _touchVerbOperatorRegex.hasMatch(question) ||
        qSaysDownTouch ||
        qSaysUpTouchOnly;

    if (qSaysAbove && qSaysBelow) {
      return (
        type: null,
        comparison: null,
        error: 'Conflicting above/below direction in question',
        flags: {QualityFlag.ambiguousRules},
      );
    }

    if (hasTouchCue) {
      if (hasHighCue) {
        if (comparison == ComparisonOperator.lessThan ||
            comparison == ComparisonOperator.lessThanOrEqual) {
          return (
            type: null,
            comparison: null,
            error: 'Unsupported downward comparison with High candle price',
            flags: {
              QualityFlag.unsupportedTouchDirection,
              QualityFlag.ambiguousRules,
            },
          );
        }
        if (qSaysDownTouch || qSaysBelow) {
          return (
            type: null,
            comparison: null,
            error: 'Question implies downward move while rules check High >=',
            flags: {QualityFlag.ambiguousRules},
          );
        }
        return (
          type: ContractType.touchUp,
          comparison: comparison,
          error: null,
          flags: const {},
        );
      }

      if (hasLowCue) {
        if (comparison == ComparisonOperator.greaterThan ||
            comparison == ComparisonOperator.greaterThanOrEqual) {
          return (
            type: null,
            comparison: null,
            error: 'Unsupported upward comparison with Low candle price',
            flags: {
              QualityFlag.unsupportedTouchDirection,
              QualityFlag.ambiguousRules,
            },
          );
        }
        if (qSaysUpTouchOnly || qSaysAbove) {
          return (
            type: null,
            comparison: null,
            error: 'Question implies upward move while rules check Low <=',
            flags: {QualityFlag.ambiguousRules},
          );
        }
        return (
          type: ContractType.touchDown,
          comparison: comparison,
          error: null,
          flags: const {},
        );
      }

      // Touch rule without explicit "High" or "Low" keyword.
      if (comparison == ComparisonOperator.greaterThan ||
          comparison == ComparisonOperator.greaterThanOrEqual) {
        if (qSaysDownTouch || qSaysBelow) {
          return (
            type: null,
            comparison: null,
            error: 'Conflicting downward question and upward touch rule',
            flags: {QualityFlag.ambiguousRules},
          );
        }
        return (
          type: ContractType.touchUp,
          comparison: comparison,
          error: null,
          flags: const {},
        );
      } else {
        if (qSaysUpTouchOnly || qSaysAbove) {
          return (
            type: null,
            comparison: null,
            error: 'Conflicting upward question and downward touch rule',
            flags: {QualityFlag.ambiguousRules},
          );
        }
        return (
          type: ContractType.touchDown,
          comparison: comparison,
          error: null,
          flags: const {},
        );
      }
    }

    // Terminal expiry contract (Close price).
    if (qSaysAnyTouch && !qSaysAbove && !qSaysBelow) {
      return (
        type: null,
        comparison: null,
        error: 'Touch question conflicts with terminal Close resolution rules',
        flags: {QualityFlag.ambiguousRules},
      );
    }

    if (comparison == ComparisonOperator.greaterThan ||
        comparison == ComparisonOperator.greaterThanOrEqual) {
      if (qSaysBelow) {
        return (
          type: null,
          comparison: null,
          error: 'Question asks "below" while rules require higher/greater',
          flags: {QualityFlag.ambiguousRules},
        );
      }
      return (
        type: ContractType.expiryAbove,
        comparison: comparison,
        error: null,
        flags: const {},
      );
    } else {
      if (qSaysAbove) {
        return (
          type: null,
          comparison: null,
          error: 'Question asks "above" while rules require lower/less',
          flags: {QualityFlag.ambiguousRules},
        );
      }
      return (
        type: ContractType.expiryBelow,
        comparison: comparison,
        error: null,
        flags: const {},
      );
    }
  }

  ({ComparisonOperator? operator, String? error}) _extractComparisonOperator({
    required String yesClause,
    required bool isTouch,
    required bool hasHighCue,
    required bool hasLowCue,
  }) {
    final matchedOps = <ComparisonOperator>{};

    // Match inclusive operators first and mask them before checking strict
    // operators so "equal to or greater than" does not also trigger ">".
    var remaining = yesClause;
    if (_gteRegex.hasMatch(remaining)) {
      matchedOps.add(ComparisonOperator.greaterThanOrEqual);
      remaining = remaining.replaceAll(_gteRegex, ' ');
    }
    if (_lteRegex.hasMatch(remaining)) {
      matchedOps.add(ComparisonOperator.lessThanOrEqual);
      remaining = remaining.replaceAll(_lteRegex, ' ');
    }
    if (_gtRegex.hasMatch(remaining)) {
      matchedOps.add(ComparisonOperator.greaterThan);
      remaining = remaining.replaceAll(_gtRegex, ' ');
    }
    if (_ltRegex.hasMatch(remaining)) {
      matchedOps.add(ComparisonOperator.lessThan);
    }

    if (matchedOps.length > 1) {
      return (
        operator: null,
        error: 'Conflicting comparison operators in resolution rules: '
            '${matchedOps.map((o) => o.name).toList()}',
      );
    }
    if (matchedOps.length == 1) {
      return (operator: matchedOps.single, error: null);
    }

    if (isTouch && _touchVerbOperatorRegex.hasMatch(yesClause)) {
      if (hasHighCue) {
        return (
          operator: ComparisonOperator.greaterThanOrEqual,
          error: null,
        );
      }
      if (hasLowCue) {
        return (
          operator: ComparisonOperator.lessThanOrEqual,
          error: null,
        );
      }
    }

    return (
      operator: null,
      error: 'Missing unambiguous comparison operator in resolution rules',
    );
  }

  QualityFlag _mapExpirationErrorFlag(ExpirationErrorKind kind) {
    return switch (kind) {
      ExpirationErrorKind.missingObservationStart =>
        QualityFlag.missingObservationStart,
      ExpirationErrorKind.conflictingDates ||
      ExpirationErrorKind.conflictingTimes ||
      ExpirationErrorKind.invalidWindowOrder ||
      ExpirationErrorKind.nonExistentDstTime ||
      ExpirationErrorKind.ambiguousDstTime ||
      ExpirationErrorKind.unsupportedTimezone =>
        QualityFlag.ambiguousRules,
      ExpirationErrorKind.missingDate ||
      ExpirationErrorKind.missingTime ||
      ExpirationErrorKind.missingYear ||
      ExpirationErrorKind.missingTimezone ||
      ExpirationErrorKind.invalidCalendarDate =>
        QualityFlag.missingExpiry,
    };
  }
}
