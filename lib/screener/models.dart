import 'config.dart';

void _requireFinite(double value, String name) {
  if (!value.isFinite) {
    throw ArgumentError.value(value, name, 'must be finite');
  }
}

void _requirePositiveFinite(double value, String name) {
  if (!value.isFinite || value <= 0.0) {
    throw ArgumentError.value(value, name, 'must be finite and > 0');
  }
}

void _requireNonNegativeFinite(double value, String name) {
  if (!value.isFinite || value < 0.0) {
    throw ArgumentError.value(value, name, 'must be finite and >= 0');
  }
}

void _requireProbability(double value, String name) {
  if (!value.isFinite || value < 0.0 || value > 1.0) {
    throw ArgumentError.value(value, name, 'must be finite and in [0.0, 1.0]');
  }
}

void _requireNonEmpty(String value, String name) {
  if (value.trim().isEmpty) {
    throw ArgumentError.value(value, name, 'must not be empty');
  }
}

String _utcIso(DateTime dt) => dt.toUtc().toIso8601String();

String? _nullableUtcIso(DateTime? dt) => dt?.toUtc().toIso8601String();

List<String> _sortedFlagNames(Set<QualityFlag> flags) {
  final names = flags.map((f) => f.name).toList()..sort();
  return names;
}

/// Supported underlying cryptocurrency assets.
enum CryptoAsset {
  btc,
  eth;

  String get symbol => name.toUpperCase();

  String get binanceSymbol => '${symbol}USDT';

  static CryptoAsset fromString(String value) {
    final normalized = value.trim().toLowerCase();
    for (final asset in CryptoAsset.values) {
      if (asset.name == normalized) {
        return asset;
      }
    }
    throw ArgumentError.value(value, 'value', 'Unsupported CryptoAsset');
  }
}

/// Supported Polymarket crypto contract payout structures.
enum ContractType {
  expiryAbove,
  expiryBelow,
  touchUp,
  touchDown;

  bool get isTouch => this == touchUp || this == touchDown;
}

/// Binary outcome side on Polymarket.
enum OutcomeSide { yes, no }

/// Comparison operator for strike/barrier resolution.
enum ComparisonOperator {
  greaterThan,
  greaterThanOrEqual,
  lessThan,
  lessThanOrEqual;

  bool evaluate(double value, double threshold) {
    _requireFinite(value, 'value');
    _requireFinite(threshold, 'threshold');
    return switch (this) {
      ComparisonOperator.greaterThan => value > threshold,
      ComparisonOperator.greaterThanOrEqual => value >= threshold,
      ComparisonOperator.lessThan => value < threshold,
      ComparisonOperator.lessThanOrEqual => value <= threshold,
    };
  }
}

/// Observed state of a touch barrier prior to or during evaluation.
enum BarrierState { notApplicable, untouched, alreadyHit, unknown }

/// How a contract's expiry matched the Deribit option surface.
enum MatchType { exact, interpolated, unavailable }

/// Pricing model used to compute implied YES probability.
enum PricingModel {
  terminalDistribution,
  directionalReflectionHeuristic;

  String get modelId => switch (this) {
        PricingModel.terminalDistribution => 'terminal_distribution_v1',
        PricingModel.directionalReflectionHeuristic =>
          'directional_reflection_heuristic_v1',
      };
}

/// Overall classification of a screened contract.
enum SignalStatus {
  researchSignal,
  noSignal,
  insufficientData,
  unsupported,
  stale,
  alreadyResolved,
}

/// Data quality, modelling, and risk flags attached to contracts and rows.
enum QualityFlag {
  ambiguousRules,
  unsupportedResolutionSource,
  missingExpiry,
  missingObservationStart,
  missingOptionChain,
  strikeOutsideDistribution,
  expiryOutsideDistribution,
  excessiveExpiryGap,
  settlementMismatch,
  currencyBasisRisk,
  staleDeribitQuotes,
  stalePolymarketQuotes,
  excessiveTimestampSkew,
  insufficientLiquidity,
  missingFeeSchedule,
  incompletePriceHistory,
  invalidOrderBook,
  heuristicTouchModel,
  interpolatedExpiry,
  unsupportedTouchDirection,
}

/// Normalized representation of a supported Polymarket crypto contract.
class CryptoContract {
  final String marketId;
  final String conditionId;
  final String yesTokenId;
  final String noTokenId;
  final String? eventSlug;
  final String marketSlug;
  final String question;
  final String resolutionRules;
  final String? resolutionSource;
  final CryptoAsset asset;
  final ContractType type;
  final ComparisonOperator comparison;
  final double strike;
  final DateTime? observationStartUtc;
  final DateTime expiryUtc;
  final String? resolutionSymbol;
  final String? observationInterval;
  final bool acceptingOrders;

  CryptoContract({
    required this.marketId,
    required this.conditionId,
    required this.yesTokenId,
    required this.noTokenId,
    this.eventSlug,
    required this.marketSlug,
    required this.question,
    required this.resolutionRules,
    this.resolutionSource,
    required this.asset,
    required this.type,
    required this.comparison,
    required this.strike,
    DateTime? observationStartUtc,
    required DateTime expiryUtc,
    this.resolutionSymbol,
    this.observationInterval,
    this.acceptingOrders = true,
  })  : observationStartUtc = observationStartUtc?.toUtc(),
        expiryUtc = expiryUtc.toUtc() {
    _requireNonEmpty(marketId, 'marketId');
    _requireNonEmpty(conditionId, 'conditionId');
    _requireNonEmpty(yesTokenId, 'yesTokenId');
    _requireNonEmpty(noTokenId, 'noTokenId');
    _requirePositiveFinite(strike, 'strike');
    if (type.isTouch && this.observationStartUtc == null) {
      throw ArgumentError.value(
        observationStartUtc,
        'observationStartUtc',
        'must not be null for touch contracts (${type.name})',
      );
    }
    if (this.observationStartUtc != null &&
        this.observationStartUtc!.isAfter(this.expiryUtc)) {
      throw ArgumentError(
        'observationStartUtc (${this.observationStartUtc}) '
        'must not be after expiryUtc (${this.expiryUtc})',
      );
    }
  }

  Map<String, Object?> toJson() => {
        'marketId': marketId,
        'conditionId': conditionId,
        'yesTokenId': yesTokenId,
        'noTokenId': noTokenId,
        'eventSlug': eventSlug,
        'marketSlug': marketSlug,
        'question': question,
        'resolutionRules': resolutionRules,
        'resolutionSource': resolutionSource,
        'asset': asset.name,
        'type': type.name,
        'comparison': comparison.name,
        'strike': strike,
        'observationStartUtc': _nullableUtcIso(observationStartUtc),
        'expiryUtc': _utcIso(expiryUtc),
        'resolutionSymbol': resolutionSymbol,
        'observationInterval': observationInterval,
        'acceptingOrders': acceptingOrders,
      };
}

/// Single price level in a Polymarket CLOB order book.
class OrderBookLevel {
  final double price;
  final double size;

  OrderBookLevel({
    required this.price,
    required this.size,
  }) {
    _requireProbability(price, 'price');
    _requirePositiveFinite(size, 'size');
  }

  Map<String, Object?> toJson() => {
        'price': price,
        'size': size,
      };
}

/// Immutable snapshot of a single outcome token's order book.
///
/// Bids are stored sorted descending by price; asks are stored sorted
/// ascending by price.
class OrderBookSnapshot {
  final String tokenId;
  final DateTime? exchangeTimestampUtc;
  final DateTime receivedAtUtc;
  final List<OrderBookLevel> bids;
  final List<OrderBookLevel> asks;
  final double? tickSize;
  final double? minimumOrderSize;

  OrderBookSnapshot({
    required this.tokenId,
    DateTime? exchangeTimestampUtc,
    required DateTime receivedAtUtc,
    required List<OrderBookLevel> bids,
    required List<OrderBookLevel> asks,
    this.tickSize,
    this.minimumOrderSize,
  })  : exchangeTimestampUtc = exchangeTimestampUtc?.toUtc(),
        receivedAtUtc = receivedAtUtc.toUtc(),
        bids = List<OrderBookLevel>.unmodifiable(
          List<OrderBookLevel>.from(bids)
            ..sort((a, b) => b.price.compareTo(a.price)),
        ),
        asks = List<OrderBookLevel>.unmodifiable(
          List<OrderBookLevel>.from(asks)
            ..sort((a, b) => a.price.compareTo(b.price)),
        ) {
    _requireNonEmpty(tokenId, 'tokenId');
    if (tickSize != null) {
      _requirePositiveFinite(tickSize!, 'tickSize');
    }
    if (minimumOrderSize != null) {
      _requirePositiveFinite(minimumOrderSize!, 'minimumOrderSize');
    }
  }

  double? get bestBid => bids.isEmpty ? null : bids.first.price;

  double? get bestAsk => asks.isEmpty ? null : asks.first.price;

  bool get isCrossed =>
      bestBid != null && bestAsk != null && bestBid! >= bestAsk!;

  bool get isValid => !isCrossed && (bids.isNotEmpty || asks.isNotEmpty);

  Map<String, Object?> toJson() => {
        'tokenId': tokenId,
        'exchangeTimestampUtc': _nullableUtcIso(exchangeTimestampUtc),
        'receivedAtUtc': _utcIso(receivedAtUtc),
        'bids': bids.map((l) => l.toJson()).toList(),
        'asks': asks.map((l) => l.toJson()).toList(),
        'tickSize': tickSize,
        'minimumOrderSize': minimumOrderSize,
        'bestBid': bestBid,
        'bestAsk': bestAsk,
        'isCrossed': isCrossed,
        'isValid': isValid,
      };
}

/// Single point on an option-implied survival distribution: P(S_T > strike).
class ProbabilityPoint {
  final double strike;
  final double probabilityAbove;

  ProbabilityPoint({
    required this.strike,
    required this.probabilityAbove,
  }) {
    _requirePositiveFinite(strike, 'strike');
    _requireProbability(probabilityAbove, 'probabilityAbove');
  }

  Map<String, Object?> toJson() => {
        'strike': strike,
        'probabilityAbove': probabilityAbove,
      };
}

/// Option-implied terminal distribution for a single Deribit expiry.
class ExpiryDistribution {
  static const double _monotonicityTolerance = 1e-12;

  final DateTime expiryUtc;
  final double? discountFactor;
  final double? medianStrike;
  final List<ProbabilityPoint> points;

  ExpiryDistribution({
    required DateTime expiryUtc,
    this.discountFactor,
    this.medianStrike,
    required List<ProbabilityPoint> points,
  })  : expiryUtc = expiryUtc.toUtc(),
        points = List<ProbabilityPoint>.unmodifiable(points) {
    if (discountFactor != null) {
      _requirePositiveFinite(discountFactor!, 'discountFactor');
    }
    if (medianStrike != null) {
      _requirePositiveFinite(medianStrike!, 'medianStrike');
    }
    for (var i = 1; i < this.points.length; i++) {
      final prev = this.points[i - 1];
      final curr = this.points[i];
      if (curr.strike <= prev.strike) {
        throw ArgumentError(
          'ExpiryDistribution strikes must be strictly ascending: '
          '${prev.strike} followed by ${curr.strike} at index $i',
        );
      }
      if (curr.probabilityAbove >
          prev.probabilityAbove + _monotonicityTolerance) {
        throw ArgumentError(
          'ExpiryDistribution probabilityAbove must be non-increasing: '
          '${prev.probabilityAbove} followed by ${curr.probabilityAbove} '
          'at index $i',
        );
      }
    }
  }

  Map<String, Object?> toJson() => {
        'expiryUtc': _utcIso(expiryUtc),
        'discountFactor': discountFactor,
        'medianStrike': medianStrike,
        'points': points.map((p) => p.toJson()).toList(),
      };
}

/// Collection of option-implied expiry distributions for one underlying asset.
class ProbabilitySurface {
  final CryptoAsset asset;
  final DateTime observedAtUtc;
  final double spotPrice;
  final String quoteCurrency;
  final String settlementCurrency;
  final List<ExpiryDistribution> distributions;

  ProbabilitySurface({
    required this.asset,
    required DateTime observedAtUtc,
    required this.spotPrice,
    required this.quoteCurrency,
    required this.settlementCurrency,
    required List<ExpiryDistribution> distributions,
  })  : observedAtUtc = observedAtUtc.toUtc(),
        distributions = List<ExpiryDistribution>.unmodifiable(
          List<ExpiryDistribution>.from(distributions)
            ..sort((a, b) => a.expiryUtc.compareTo(b.expiryUtc)),
        ) {
    _requirePositiveFinite(spotPrice, 'spotPrice');
    _requireNonEmpty(quoteCurrency, 'quoteCurrency');
    _requireNonEmpty(settlementCurrency, 'settlementCurrency');
    for (var i = 1; i < this.distributions.length; i++) {
      if (this
          .distributions[i]
          .expiryUtc
          .isAtSameMomentAs(this.distributions[i - 1].expiryUtc)) {
        throw ArgumentError(
          'ProbabilitySurface contains duplicate expiryUtc: '
          '${this.distributions[i].expiryUtc}',
        );
      }
    }
  }

  Map<String, Object?> toJson() => {
        'asset': asset.name,
        'observedAtUtc': _utcIso(observedAtUtc),
        'spotPrice': spotPrice,
        'quoteCurrency': quoteCurrency,
        'settlementCurrency': settlementCurrency,
        'distributions': distributions.map((d) => d.toJson()).toList(),
      };
}

/// Output of pricing a contract against a Deribit probability surface.
class PricingEstimate {
  final PricingModel? model;
  final MatchType matchType;
  final double? probabilityYes;
  final double? terminalProbabilityAbove;
  final double? lowerExpiryEstimate;
  final double? upperExpiryEstimate;
  final DateTime? lowerExpiryUtc;
  final DateTime? upperExpiryUtc;
  final DateTime calculatedAtUtc;
  final Set<QualityFlag> qualityFlags;

  PricingEstimate({
    this.model,
    required this.matchType,
    this.probabilityYes,
    this.terminalProbabilityAbove,
    this.lowerExpiryEstimate,
    this.upperExpiryEstimate,
    DateTime? lowerExpiryUtc,
    DateTime? upperExpiryUtc,
    required DateTime calculatedAtUtc,
    Set<QualityFlag> qualityFlags = const {},
  })  : lowerExpiryUtc = lowerExpiryUtc?.toUtc(),
        upperExpiryUtc = upperExpiryUtc?.toUtc(),
        calculatedAtUtc = calculatedAtUtc.toUtc(),
        qualityFlags = Set<QualityFlag>.unmodifiable(qualityFlags) {
    if (probabilityYes != null) {
      _requireProbability(probabilityYes!, 'probabilityYes');
    }
    if (terminalProbabilityAbove != null) {
      _requireProbability(
        terminalProbabilityAbove!,
        'terminalProbabilityAbove',
      );
    }
    if (lowerExpiryEstimate != null) {
      _requireProbability(lowerExpiryEstimate!, 'lowerExpiryEstimate');
    }
    if (upperExpiryEstimate != null) {
      _requireProbability(upperExpiryEstimate!, 'upperExpiryEstimate');
    }
  }

  Map<String, Object?> toJson() => {
        'model': model?.name,
        'modelId': model?.modelId,
        'matchType': matchType.name,
        'probabilityYes': probabilityYes,
        'terminalProbabilityAbove': terminalProbabilityAbove,
        'lowerExpiryEstimate': lowerExpiryEstimate,
        'upperExpiryEstimate': upperExpiryEstimate,
        'lowerExpiryUtc': _nullableUtcIso(lowerExpiryUtc),
        'upperExpiryUtc': _nullableUtcIso(upperExpiryUtc),
        'calculatedAtUtc': _utcIso(calculatedAtUtc),
        'qualityFlags': _sortedFlagNames(qualityFlags),
      };
}

/// Single fill level from walking an order book.
class SimulatedFill {
  final double price;
  final double shares;
  final double notional;
  final double? fee;

  SimulatedFill({
    required this.price,
    required this.shares,
    required this.notional,
    this.fee,
  }) {
    _requireProbability(price, 'price');
    _requirePositiveFinite(shares, 'shares');
    _requireNonNegativeFinite(notional, 'notional');
    if (fee != null) {
      _requireNonNegativeFinite(fee!, 'fee');
    }
  }

  Map<String, Object?> toJson() => {
        'price': price,
        'shares': shares,
        'notional': notional,
        'fee': fee,
      };
}

/// Result of simulating a market buy of [requestedShares] against asks.
class OrderBookSimulation {
  final OutcomeSide side;
  final double requestedShares;
  final double filledShares;
  final double? totalGrossCost;
  final double? vwap;
  final double? bestAsk;
  final List<SimulatedFill> fills;
  final bool sufficientDepth;

  OrderBookSimulation({
    required this.side,
    required this.requestedShares,
    required this.filledShares,
    this.totalGrossCost,
    this.vwap,
    this.bestAsk,
    required List<SimulatedFill> fills,
    required this.sufficientDepth,
  }) : fills = List<SimulatedFill>.unmodifiable(fills) {
    _requirePositiveFinite(requestedShares, 'requestedShares');
    _requireNonNegativeFinite(filledShares, 'filledShares');
    if (totalGrossCost != null) {
      _requireNonNegativeFinite(totalGrossCost!, 'totalGrossCost');
    }
    if (vwap != null) {
      _requireProbability(vwap!, 'vwap');
    }
    if (bestAsk != null) {
      _requireProbability(bestAsk!, 'bestAsk');
    }
  }

  Map<String, Object?> toJson() => {
        'side': side.name,
        'requestedShares': requestedShares,
        'filledShares': filledShares,
        'totalGrossCost': totalGrossCost,
        'vwap': vwap,
        'bestAsk': bestAsk,
        'fills': fills.map((f) => f.toJson()).toList(),
        'sufficientDepth': sufficientDepth,
      };
}

/// Fee schedule metadata for a Polymarket market/condition.
class FeeSchedule {
  final String? feeType;
  final double? rate;
  final double? exponent;
  final bool takerOnly;
  final double? rebateRate;
  final bool feesEnabled;
  final bool isZeroVerified;

  FeeSchedule({
    this.feeType,
    this.rate,
    this.exponent,
    this.takerOnly = true,
    this.rebateRate,
    required this.feesEnabled,
    required this.isZeroVerified,
  }) {
    if (rate != null) {
      _requireNonNegativeFinite(rate!, 'rate');
    }
    if (exponent != null) {
      _requireNonNegativeFinite(exponent!, 'exponent');
    }
    if (rebateRate != null) {
      _requireNonNegativeFinite(rebateRate!, 'rebateRate');
    }
  }

  Map<String, Object?> toJson() => {
        'feeType': feeType,
        'rate': rate,
        'exponent': exponent,
        'takerOnly': takerOnly,
        'rebateRate': rebateRate,
        'feesEnabled': feesEnabled,
        'isZeroVerified': isZeroVerified,
      };
}

/// Independent cost, fee, and discrepancy evaluation for one outcome side.
class OutcomeEvaluation {
  final OutcomeSide side;
  final double? modelProbability;
  final double? bestAsk;
  final double? executableAveragePrice;
  final double evaluatedShares;
  final double? feePerShare;
  final double? totalCostPerShare;
  final double? grossGap;
  final double? netGap;
  final double? bufferedGap;
  final double? uncertaintyBuffer;
  final double? modelImpliedReturn;

  OutcomeEvaluation({
    required this.side,
    this.modelProbability,
    this.bestAsk,
    this.executableAveragePrice,
    required this.evaluatedShares,
    this.feePerShare,
    this.totalCostPerShare,
    this.grossGap,
    this.netGap,
    this.bufferedGap,
    this.uncertaintyBuffer,
    this.modelImpliedReturn,
  }) {
    if (modelProbability != null) {
      _requireProbability(modelProbability!, 'modelProbability');
    }
    if (bestAsk != null) {
      _requireProbability(bestAsk!, 'bestAsk');
    }
    if (executableAveragePrice != null) {
      _requireProbability(executableAveragePrice!, 'executableAveragePrice');
    }
    _requireNonNegativeFinite(evaluatedShares, 'evaluatedShares');
    if (feePerShare != null) {
      _requireNonNegativeFinite(feePerShare!, 'feePerShare');
    }
    if (totalCostPerShare != null) {
      _requireNonNegativeFinite(totalCostPerShare!, 'totalCostPerShare');
    }
    if (grossGap != null) {
      _requireFinite(grossGap!, 'grossGap');
    }
    if (netGap != null) {
      _requireFinite(netGap!, 'netGap');
    }
    if (bufferedGap != null) {
      _requireFinite(bufferedGap!, 'bufferedGap');
    }
    if (uncertaintyBuffer != null) {
      _requireNonNegativeFinite(uncertaintyBuffer!, 'uncertaintyBuffer');
    }
    if (modelImpliedReturn != null) {
      _requireFinite(modelImpliedReturn!, 'modelImpliedReturn');
    }
  }

  Map<String, Object?> toJson() => {
        'side': side.name,
        'modelProbability': modelProbability,
        'bestAsk': bestAsk,
        'executableAveragePrice': executableAveragePrice,
        'evaluatedShares': evaluatedShares,
        'feePerShare': feePerShare,
        'totalCostPerShare': totalCostPerShare,
        'grossGap': grossGap,
        'netGap': netGap,
        'bufferedGap': bufferedGap,
        'uncertaintyBuffer': uncertaintyBuffer,
        'modelImpliedReturn': modelImpliedReturn,
      };
}

/// Complete screened row for a single normalized Polymarket contract.
class ScreenerRow {
  final CryptoContract contract;
  final BarrierState barrierState;
  final PricingEstimate? pricing;
  final OutcomeEvaluation? yes;
  final OutcomeEvaluation? no;
  final SignalStatus status;
  final Set<QualityFlag> qualityFlags;
  final List<String> diagnostics;
  final OrderBookSnapshot? yesOrderBook;
  final OrderBookSnapshot? noOrderBook;
  final DateTime? deribitObservedAtUtc;
  final double? spotPrice;

  ScreenerRow({
    required this.contract,
    required this.barrierState,
    this.pricing,
    this.yes,
    this.no,
    required this.status,
    Set<QualityFlag> qualityFlags = const {},
    List<String> diagnostics = const [],
    this.yesOrderBook,
    this.noOrderBook,
    DateTime? deribitObservedAtUtc,
    this.spotPrice,
  })  : qualityFlags = Set<QualityFlag>.unmodifiable(qualityFlags),
        diagnostics = List<String>.unmodifiable(diagnostics),
        deribitObservedAtUtc = deribitObservedAtUtc?.toUtc() {
    if (spotPrice != null) {
      _requirePositiveFinite(spotPrice!, 'spotPrice');
    }
  }

  Map<String, Object?> toJson() => {
        'contract': contract.toJson(),
        'barrierState': barrierState.name,
        'pricing': pricing?.toJson(),
        'yes': yes?.toJson(),
        'no': no?.toJson(),
        'status': status.name,
        'qualityFlags': _sortedFlagNames(qualityFlags),
        'diagnostics': diagnostics,
        'yesOrderBook': yesOrderBook?.toJson(),
        'noOrderBook': noOrderBook?.toJson(),
        'deribitObservedAtUtc': _nullableUtcIso(deribitObservedAtUtc),
        'spotPrice': spotPrice,
      };
}

/// Raw market metadata discovered from the Polymarket Gamma API.
class RawPolymarketMarket {
  final String id;
  final String conditionId;
  final String slug;
  final String? eventSlug;
  final String question;
  final String description;
  final String? resolutionSource;
  final DateTime? startDate;
  final DateTime? endDate;
  final List<String> outcomes;
  final List<String> clobTokenIds;
  final bool active;
  final bool closed;
  final bool acceptingOrders;
  final bool enableOrderBook;
  final bool? feesEnabled;
  final String? feeType;
  final Map<String, Object?>? feeSchedule;
  final Map<String, Object?> rawJson;

  RawPolymarketMarket({
    required this.id,
    required this.conditionId,
    required this.slug,
    this.eventSlug,
    required this.question,
    required this.description,
    this.resolutionSource,
    DateTime? startDate,
    DateTime? endDate,
    required List<String> outcomes,
    required List<String> clobTokenIds,
    required this.active,
    required this.closed,
    required this.acceptingOrders,
    required this.enableOrderBook,
    this.feesEnabled,
    this.feeType,
    Map<String, Object?>? feeSchedule,
    Map<String, Object?> rawJson = const {},
  })  : startDate = startDate?.toUtc(),
        endDate = endDate?.toUtc(),
        outcomes = List<String>.unmodifiable(outcomes),
        clobTokenIds = List<String>.unmodifiable(clobTokenIds),
        feeSchedule = feeSchedule == null
            ? null
            : Map<String, Object?>.unmodifiable(feeSchedule),
        rawJson = Map<String, Object?>.unmodifiable(rawJson) {
    _requireNonEmpty(id, 'id');
    _requireNonEmpty(conditionId, 'conditionId');
  }

  Map<String, Object?> toJson() => {
        'id': id,
        'conditionId': conditionId,
        'slug': slug,
        'eventSlug': eventSlug,
        'question': question,
        'description': description,
        'resolutionSource': resolutionSource,
        'startDate': _nullableUtcIso(startDate),
        'endDate': _nullableUtcIso(endDate),
        'outcomes': outcomes,
        'clobTokenIds': clobTokenIds,
        'active': active,
        'closed': closed,
        'acceptingOrders': acceptingOrders,
        'enableOrderBook': enableOrderBook,
        'feesEnabled': feesEnabled,
        'feeType': feeType,
        'feeSchedule': feeSchedule,
        'rawJson': rawJson,
      };
}

/// OHLCV candle used to evaluate touch barrier history.
class PriceCandle {
  final DateTime openTimeUtc;
  final DateTime closeTimeUtc;
  final double open;
  final double high;
  final double low;
  final double close;
  final double volume;

  PriceCandle({
    required DateTime openTimeUtc,
    required DateTime closeTimeUtc,
    required this.open,
    required this.high,
    required this.low,
    required this.close,
    required this.volume,
  })  : openTimeUtc = openTimeUtc.toUtc(),
        closeTimeUtc = closeTimeUtc.toUtc() {
    if (this.closeTimeUtc.isBefore(this.openTimeUtc)) {
      throw ArgumentError(
        'closeTimeUtc (${this.closeTimeUtc}) must not be before '
        'openTimeUtc (${this.openTimeUtc})',
      );
    }
    _requirePositiveFinite(open, 'open');
    _requirePositiveFinite(high, 'high');
    _requirePositiveFinite(low, 'low');
    _requirePositiveFinite(close, 'close');
    _requireNonNegativeFinite(volume, 'volume');
    if (high < low || high < open || high < close) {
      throw ArgumentError(
        'PriceCandle high ($high) must be >= open ($open), close ($close), and low ($low)',
      );
    }
    if (low > open || low > close) {
      throw ArgumentError(
        'PriceCandle low ($low) must be <= open ($open) and close ($close)',
      );
    }
  }

  Map<String, Object?> toJson() => {
        'openTimeUtc': _utcIso(openTimeUtc),
        'closeTimeUtc': _utcIso(closeTimeUtc),
        'open': open,
        'high': high,
        'low': low,
        'close': close,
        'volume': volume,
      };
}

/// Result of deterministic contract parsing for a raw Polymarket market.
class ParseResult {
  final CryptoContract? contract;
  final bool isSupported;
  final String? rejectionReason;
  final Set<QualityFlag> qualityFlags;

  ParseResult({
    this.contract,
    required this.isSupported,
    this.rejectionReason,
    Set<QualityFlag> qualityFlags = const {},
  }) : qualityFlags = Set<QualityFlag>.unmodifiable(qualityFlags) {
    if (isSupported && contract == null) {
      throw ArgumentError(
        'ParseResult with isSupported == true must include a contract',
      );
    }
    if (!isSupported && contract != null) {
      throw ArgumentError(
        'ParseResult with isSupported == false must not include a contract',
      );
    }
  }

  factory ParseResult.supported(
    CryptoContract contract, {
    Set<QualityFlag> qualityFlags = const {},
  }) =>
      ParseResult(
        contract: contract,
        isSupported: true,
        qualityFlags: qualityFlags,
      );

  factory ParseResult.rejected(
    String reason, {
    Set<QualityFlag> qualityFlags = const {},
  }) =>
      ParseResult(
        isSupported: false,
        rejectionReason: reason,
        qualityFlags: qualityFlags,
      );

  Map<String, Object?> toJson() => {
        'contract': contract?.toJson(),
        'isSupported': isSupported,
        'rejectionReason': rejectionReason,
        'qualityFlags': _sortedFlagNames(qualityFlags),
      };
}

/// Diagnostic record for a market rejected during discovery or parsing.
class RejectedMarket {
  final String marketId;
  final String? conditionId;
  final String? slug;
  final String? question;
  final String reason;
  final Set<QualityFlag> qualityFlags;

  RejectedMarket({
    required this.marketId,
    this.conditionId,
    this.slug,
    this.question,
    required this.reason,
    Set<QualityFlag> qualityFlags = const {},
  }) : qualityFlags = Set<QualityFlag>.unmodifiable(qualityFlags) {
    _requireNonEmpty(marketId, 'marketId');
    _requireNonEmpty(reason, 'reason');
  }

  Map<String, Object?> toJson() => {
        'marketId': marketId,
        'conditionId': conditionId,
        'slug': slug,
        'question': question,
        'reason': reason,
        'qualityFlags': _sortedFlagNames(qualityFlags),
      };
}

/// Top-level output of a full screener scan.
class ScanResult {
  final DateTime scannedAtUtc;
  final ScanConfig config;
  final List<ScreenerRow> rows;
  final List<RejectedMarket> rejectedMarkets;
  final List<String> diagnostics;
  final List<String> sourcesUsed;

  ScanResult({
    required DateTime scannedAtUtc,
    required this.config,
    required List<ScreenerRow> rows,
    List<RejectedMarket> rejectedMarkets = const [],
    List<String> diagnostics = const [],
    List<String> sourcesUsed = const [],
  })  : scannedAtUtc = scannedAtUtc.toUtc(),
        rows = List<ScreenerRow>.unmodifiable(rows),
        rejectedMarkets = List<RejectedMarket>.unmodifiable(rejectedMarkets),
        diagnostics = List<String>.unmodifiable(diagnostics),
        sourcesUsed = List<String>.unmodifiable(sourcesUsed);

  Map<String, Object?> toJson() => {
        'scannedAtUtc': _utcIso(scannedAtUtc),
        'config': config.toJson(),
        'rows': rows.map((r) => r.toJson()).toList(),
        'rejectedMarkets': rejectedMarkets.map((m) => m.toJson()).toList(),
        'diagnostics': diagnostics,
        'sourcesUsed': sourcesUsed,
      };
}
