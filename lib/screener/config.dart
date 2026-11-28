import 'models.dart';

/// Configuration parameters and V1 defaults for the Deribit x Polymarket
/// screener (Section 8 of V1_SPEC.md).
class ScanConfig {
  final Set<CryptoAsset> assets;
  final Duration maxContractDte;
  final Duration minRemainingDuration;
  final Duration marketDiscoveryRefresh;
  final Duration priceRefresh;
  final Duration maxDeribitQuoteAge;
  final Duration maxPolymarketQuoteAge;
  final Duration maxCrossSourceSkew;
  final Duration maxExpiryBracketWidth;
  final Duration maxExpiryBracketDistance;
  final double maxRelativeStrikeSpan;
  final double maxSpotBasisDiff;
  final double minBufferedGap;
  final double terminalUncertaintyBuffer;
  final double touchUncertaintyBuffer;
  final double interpolatedExpiryExtraBuffer;
  final double targetEvaluationShares;
  final int maxConcurrentHttpCalls;
  final Duration requestTimeout;
  final int maxRetries;

  ScanConfig({
    Set<CryptoAsset> assets = const {CryptoAsset.btc, CryptoAsset.eth},
    this.maxContractDte = const Duration(days: 21),
    this.minRemainingDuration = const Duration(minutes: 30),
    this.marketDiscoveryRefresh = const Duration(seconds: 300),
    this.priceRefresh = const Duration(seconds: 30),
    this.maxDeribitQuoteAge = const Duration(seconds: 60),
    this.maxPolymarketQuoteAge = const Duration(seconds: 60),
    this.maxCrossSourceSkew = const Duration(seconds: 30),
    this.maxExpiryBracketWidth = const Duration(hours: 72),
    this.maxExpiryBracketDistance = const Duration(hours: 48),
    this.maxRelativeStrikeSpan = 0.10,
    this.maxSpotBasisDiff = 0.005,
    this.minBufferedGap = 0.05,
    this.terminalUncertaintyBuffer = 0.03,
    this.touchUncertaintyBuffer = 0.08,
    this.interpolatedExpiryExtraBuffer = 0.02,
    this.targetEvaluationShares = 100.0,
    this.maxConcurrentHttpCalls = 4,
    this.requestTimeout = const Duration(seconds: 15),
    this.maxRetries = 2,
  }) : assets = Set<CryptoAsset>.unmodifiable(assets) {
    validate();
  }

  /// Validates all configuration invariants and throws [ArgumentError] on any
  /// invalid value.
  void validate() {
    if (assets.isEmpty) {
      throw ArgumentError.value(assets, 'assets', 'must not be empty');
    }
    _requirePositiveDuration(maxContractDte, 'maxContractDte');
    _requireNonNegativeDuration(minRemainingDuration, 'minRemainingDuration');
    if (minRemainingDuration >= maxContractDte) {
      throw ArgumentError(
        'minRemainingDuration ($minRemainingDuration) must be < '
        'maxContractDte ($maxContractDte)',
      );
    }
    _requirePositiveDuration(marketDiscoveryRefresh, 'marketDiscoveryRefresh');
    _requirePositiveDuration(priceRefresh, 'priceRefresh');
    _requirePositiveDuration(maxDeribitQuoteAge, 'maxDeribitQuoteAge');
    _requirePositiveDuration(maxPolymarketQuoteAge, 'maxPolymarketQuoteAge');
    _requireNonNegativeDuration(maxCrossSourceSkew, 'maxCrossSourceSkew');
    _requirePositiveDuration(maxExpiryBracketWidth, 'maxExpiryBracketWidth');
    _requirePositiveDuration(
      maxExpiryBracketDistance,
      'maxExpiryBracketDistance',
    );
    if (maxExpiryBracketDistance > maxExpiryBracketWidth) {
      throw ArgumentError(
        'maxExpiryBracketDistance ($maxExpiryBracketDistance) must be <= '
        'maxExpiryBracketWidth ($maxExpiryBracketWidth)',
      );
    }
    _requireUnitRange(
      maxRelativeStrikeSpan,
      'maxRelativeStrikeSpan',
      allowZero: false,
    );
    _requireUnitRange(maxSpotBasisDiff, 'maxSpotBasisDiff');
    _requireUnitRange(minBufferedGap, 'minBufferedGap');
    _requireUnitRange(
      terminalUncertaintyBuffer,
      'terminalUncertaintyBuffer',
    );
    _requireUnitRange(touchUncertaintyBuffer, 'touchUncertaintyBuffer');
    _requireUnitRange(
      interpolatedExpiryExtraBuffer,
      'interpolatedExpiryExtraBuffer',
    );
    if (!targetEvaluationShares.isFinite || targetEvaluationShares <= 0.0) {
      throw ArgumentError.value(
        targetEvaluationShares,
        'targetEvaluationShares',
        'must be finite and > 0',
      );
    }
    if (maxConcurrentHttpCalls <= 0) {
      throw ArgumentError.value(
        maxConcurrentHttpCalls,
        'maxConcurrentHttpCalls',
        'must be > 0',
      );
    }
    _requirePositiveDuration(requestTimeout, 'requestTimeout');
    if (maxRetries < 0) {
      throw ArgumentError.value(maxRetries, 'maxRetries', 'must be >= 0');
    }
  }

  ScanConfig copyWith({
    Set<CryptoAsset>? assets,
    Duration? maxContractDte,
    Duration? minRemainingDuration,
    Duration? marketDiscoveryRefresh,
    Duration? priceRefresh,
    Duration? maxDeribitQuoteAge,
    Duration? maxPolymarketQuoteAge,
    Duration? maxCrossSourceSkew,
    Duration? maxExpiryBracketWidth,
    Duration? maxExpiryBracketDistance,
    double? maxRelativeStrikeSpan,
    double? maxSpotBasisDiff,
    double? minBufferedGap,
    double? terminalUncertaintyBuffer,
    double? touchUncertaintyBuffer,
    double? interpolatedExpiryExtraBuffer,
    double? targetEvaluationShares,
    int? maxConcurrentHttpCalls,
    Duration? requestTimeout,
    int? maxRetries,
  }) =>
      ScanConfig(
        assets: assets ?? this.assets,
        maxContractDte: maxContractDte ?? this.maxContractDte,
        minRemainingDuration: minRemainingDuration ?? this.minRemainingDuration,
        marketDiscoveryRefresh:
            marketDiscoveryRefresh ?? this.marketDiscoveryRefresh,
        priceRefresh: priceRefresh ?? this.priceRefresh,
        maxDeribitQuoteAge: maxDeribitQuoteAge ?? this.maxDeribitQuoteAge,
        maxPolymarketQuoteAge:
            maxPolymarketQuoteAge ?? this.maxPolymarketQuoteAge,
        maxCrossSourceSkew: maxCrossSourceSkew ?? this.maxCrossSourceSkew,
        maxExpiryBracketWidth:
            maxExpiryBracketWidth ?? this.maxExpiryBracketWidth,
        maxExpiryBracketDistance:
            maxExpiryBracketDistance ?? this.maxExpiryBracketDistance,
        maxRelativeStrikeSpan:
            maxRelativeStrikeSpan ?? this.maxRelativeStrikeSpan,
        maxSpotBasisDiff: maxSpotBasisDiff ?? this.maxSpotBasisDiff,
        minBufferedGap: minBufferedGap ?? this.minBufferedGap,
        terminalUncertaintyBuffer:
            terminalUncertaintyBuffer ?? this.terminalUncertaintyBuffer,
        touchUncertaintyBuffer:
            touchUncertaintyBuffer ?? this.touchUncertaintyBuffer,
        interpolatedExpiryExtraBuffer:
            interpolatedExpiryExtraBuffer ?? this.interpolatedExpiryExtraBuffer,
        targetEvaluationShares:
            targetEvaluationShares ?? this.targetEvaluationShares,
        maxConcurrentHttpCalls:
            maxConcurrentHttpCalls ?? this.maxConcurrentHttpCalls,
        requestTimeout: requestTimeout ?? this.requestTimeout,
        maxRetries: maxRetries ?? this.maxRetries,
      );

  Map<String, Object?> toJson() {
    final sortedAssets = assets.map((a) => a.name).toList()..sort();
    return {
      'assets': sortedAssets,
      'maxContractDteSeconds': maxContractDte.inSeconds,
      'minRemainingDurationSeconds': minRemainingDuration.inSeconds,
      'marketDiscoveryRefreshSeconds': marketDiscoveryRefresh.inSeconds,
      'priceRefreshSeconds': priceRefresh.inSeconds,
      'maxDeribitQuoteAgeSeconds': maxDeribitQuoteAge.inSeconds,
      'maxPolymarketQuoteAgeSeconds': maxPolymarketQuoteAge.inSeconds,
      'maxCrossSourceSkewSeconds': maxCrossSourceSkew.inSeconds,
      'maxExpiryBracketWidthSeconds': maxExpiryBracketWidth.inSeconds,
      'maxExpiryBracketDistanceSeconds': maxExpiryBracketDistance.inSeconds,
      'maxRelativeStrikeSpan': maxRelativeStrikeSpan,
      'maxSpotBasisDiff': maxSpotBasisDiff,
      'minBufferedGap': minBufferedGap,
      'terminalUncertaintyBuffer': terminalUncertaintyBuffer,
      'touchUncertaintyBuffer': touchUncertaintyBuffer,
      'interpolatedExpiryExtraBuffer': interpolatedExpiryExtraBuffer,
      'targetEvaluationShares': targetEvaluationShares,
      'maxConcurrentHttpCalls': maxConcurrentHttpCalls,
      'requestTimeoutSeconds': requestTimeout.inSeconds,
      'maxRetries': maxRetries,
    };
  }

  factory ScanConfig.fromJson(Map<String, Object?> json) {
    final defaults = ScanConfig();
    Set<CryptoAsset> parsedAssets = defaults.assets;
    if (json.containsKey('assets') && json['assets'] != null) {
      final rawAssets = json['assets'];
      if (rawAssets is! List) {
        throw ArgumentError.value(rawAssets, 'assets', 'must be a List');
      }
      parsedAssets =
          rawAssets.map((e) => CryptoAsset.fromString(e.toString())).toSet();
    }

    Duration parseDurationSeconds(String key, Duration fallback) {
      final raw = json[key];
      if (raw == null) return fallback;
      if (raw is int) return Duration(seconds: raw);
      if (raw is num) return Duration(seconds: raw.toInt());
      throw ArgumentError.value(
          raw, key, 'must be an integer number of seconds');
    }

    double parseDouble(String key, double fallback) {
      final raw = json[key];
      if (raw == null) return fallback;
      if (raw is num) return raw.toDouble();
      throw ArgumentError.value(raw, key, 'must be a number');
    }

    int parseInt(String key, int fallback) {
      final raw = json[key];
      if (raw == null) return fallback;
      if (raw is int) return raw;
      throw ArgumentError.value(raw, key, 'must be an integer');
    }

    return ScanConfig(
      assets: parsedAssets,
      maxContractDte: parseDurationSeconds(
        'maxContractDteSeconds',
        defaults.maxContractDte,
      ),
      minRemainingDuration: parseDurationSeconds(
        'minRemainingDurationSeconds',
        defaults.minRemainingDuration,
      ),
      marketDiscoveryRefresh: parseDurationSeconds(
        'marketDiscoveryRefreshSeconds',
        defaults.marketDiscoveryRefresh,
      ),
      priceRefresh: parseDurationSeconds(
        'priceRefreshSeconds',
        defaults.priceRefresh,
      ),
      maxDeribitQuoteAge: parseDurationSeconds(
        'maxDeribitQuoteAgeSeconds',
        defaults.maxDeribitQuoteAge,
      ),
      maxPolymarketQuoteAge: parseDurationSeconds(
        'maxPolymarketQuoteAgeSeconds',
        defaults.maxPolymarketQuoteAge,
      ),
      maxCrossSourceSkew: parseDurationSeconds(
        'maxCrossSourceSkewSeconds',
        defaults.maxCrossSourceSkew,
      ),
      maxExpiryBracketWidth: parseDurationSeconds(
        'maxExpiryBracketWidthSeconds',
        defaults.maxExpiryBracketWidth,
      ),
      maxExpiryBracketDistance: parseDurationSeconds(
        'maxExpiryBracketDistanceSeconds',
        defaults.maxExpiryBracketDistance,
      ),
      maxRelativeStrikeSpan: parseDouble(
        'maxRelativeStrikeSpan',
        defaults.maxRelativeStrikeSpan,
      ),
      maxSpotBasisDiff: parseDouble(
        'maxSpotBasisDiff',
        defaults.maxSpotBasisDiff,
      ),
      minBufferedGap: parseDouble('minBufferedGap', defaults.minBufferedGap),
      terminalUncertaintyBuffer: parseDouble(
        'terminalUncertaintyBuffer',
        defaults.terminalUncertaintyBuffer,
      ),
      touchUncertaintyBuffer: parseDouble(
        'touchUncertaintyBuffer',
        defaults.touchUncertaintyBuffer,
      ),
      interpolatedExpiryExtraBuffer: parseDouble(
        'interpolatedExpiryExtraBuffer',
        defaults.interpolatedExpiryExtraBuffer,
      ),
      targetEvaluationShares: parseDouble(
        'targetEvaluationShares',
        defaults.targetEvaluationShares,
      ),
      maxConcurrentHttpCalls: parseInt(
        'maxConcurrentHttpCalls',
        defaults.maxConcurrentHttpCalls,
      ),
      requestTimeout: parseDurationSeconds(
        'requestTimeoutSeconds',
        defaults.requestTimeout,
      ),
      maxRetries: parseInt('maxRetries', defaults.maxRetries),
    );
  }

  static void _requirePositiveDuration(Duration d, String name) {
    if (d <= Duration.zero) {
      throw ArgumentError.value(d, name, 'must be > Duration.zero');
    }
  }

  static void _requireNonNegativeDuration(Duration d, String name) {
    if (d < Duration.zero) {
      throw ArgumentError.value(d, name, 'must be >= Duration.zero');
    }
  }

  static void _requireUnitRange(
    double value,
    String name, {
    bool allowZero = true,
  }) {
    if (!value.isFinite ||
        value > 1.0 ||
        (allowZero ? value < 0.0 : value <= 0.0)) {
      final range = allowZero ? '[0.0, 1.0]' : '(0.0, 1.0]';
      throw ArgumentError.value(value, name, 'must be finite and in $range');
    }
  }
}
