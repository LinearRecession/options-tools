import '../config.dart';
import '../models.dart';

/// Result of matching a target strike against a single [ExpiryDistribution].
class StrikeMatchResult {
  final double? probabilityAbove;
  final bool isExact;
  final double? lowerStrike;
  final double? upperStrike;
  final Set<QualityFlag> qualityFlags;
  final String? diagnostic;

  StrikeMatchResult({
    this.probabilityAbove,
    required this.isExact,
    this.lowerStrike,
    this.upperStrike,
    Set<QualityFlag> qualityFlags = const {},
    this.diagnostic,
  }) : qualityFlags = Set<QualityFlag>.unmodifiable(qualityFlags) {
    if (probabilityAbove != null &&
        (!probabilityAbove!.isFinite ||
            probabilityAbove! < 0.0 ||
            probabilityAbove! > 1.0)) {
      throw ArgumentError.value(
        probabilityAbove,
        'probabilityAbove',
        'must be finite and in [0.0, 1.0]',
      );
    }
  }

  /// Whether a valid probability estimate was produced.
  bool get isAvailable => probabilityAbove != null;

  Map<String, Object?> toJson() => {
        'probabilityAbove': probabilityAbove,
        'isExact': isExact,
        'lowerStrike': lowerStrike,
        'upperStrike': upperStrike,
        'qualityFlags': (qualityFlags.map((f) => f.name).toList()..sort()),
        'diagnostic': diagnostic,
      };
}

/// Evaluates terminal survival probability P(S_T > K) for a target strike
/// against a single [ExpiryDistribution] without extrapolation.
class StrikeMatcher {
  /// Tolerance for treating a distribution strike as an exact match.
  static const double exactStrikeTolerance = 1e-9;

  /// Minimum number of distinct strike points required for a valid distribution.
  static const int minDistributionPoints = 3;

  const StrikeMatcher();

  /// Matches [strike] against [distribution] using exact lookup or linear
  /// interpolation between adjacent bracketing strikes.
  ///
  /// Fails closed when:
  /// - [distribution] has fewer than [minDistributionPoints] points
  ///   ([QualityFlag.missingOptionChain]);
  /// - [strike] lies outside `[points.first.strike, points.last.strike]`
  ///   ([QualityFlag.strikeOutsideDistribution]); or
  /// - the bracketing strike span `(K2 - K1) / strike` exceeds
  ///   [maxRelativeStrikeSpan] ([QualityFlag.strikeOutsideDistribution]).
  StrikeMatchResult match({
    required ExpiryDistribution distribution,
    required double strike,
    double maxRelativeStrikeSpan = 0.10,
  }) {
    if (!strike.isFinite || strike <= 0.0) {
      throw ArgumentError.value(strike, 'strike', 'must be finite and > 0');
    }
    if (!maxRelativeStrikeSpan.isFinite ||
        maxRelativeStrikeSpan <= 0.0 ||
        maxRelativeStrikeSpan > 1.0) {
      throw ArgumentError.value(
        maxRelativeStrikeSpan,
        'maxRelativeStrikeSpan',
        'must be finite and in (0.0, 1.0]',
      );
    }

    final points = distribution.points;
    if (points.length < minDistributionPoints) {
      return StrikeMatchResult(
        isExact: false,
        qualityFlags: const {QualityFlag.missingOptionChain},
        diagnostic:
            'Distribution for ${distribution.expiryUtc.toIso8601String()} has '
            '${points.length} point(s); at least $minDistributionPoints '
            'required.',
      );
    }

    // Check for an exact strike match within tolerance.
    for (final point in points) {
      if ((point.strike - strike).abs() <= exactStrikeTolerance) {
        return StrikeMatchResult(
          probabilityAbove: point.probabilityAbove,
          isExact: true,
          lowerStrike: point.strike,
          upperStrike: point.strike,
        );
      }
    }

    // Never extrapolate beyond the observed distribution domain.
    final minStrike = points.first.strike;
    final maxStrike = points.last.strike;
    if (strike < minStrike || strike > maxStrike) {
      return StrikeMatchResult(
        isExact: false,
        qualityFlags: const {QualityFlag.strikeOutsideDistribution},
        diagnostic: 'Target strike $strike is outside distribution domain '
            '[$minStrike, $maxStrike] for expiry '
            '${distribution.expiryUtc.toIso8601String()}.',
      );
    }

    // Binary search for the tightest bracketing pair K1 < strike < K2.
    var low = 0;
    var high = points.length - 1;
    while (high - low > 1) {
      final mid = low + ((high - low) >> 1);
      if (points[mid].strike < strike) {
        low = mid;
      } else {
        high = mid;
      }
    }

    final lower = points[low];
    final upper = points[high];
    final relativeSpan = (upper.strike - lower.strike) / strike;
    if (relativeSpan > maxRelativeStrikeSpan) {
      return StrikeMatchResult(
        isExact: false,
        lowerStrike: lower.strike,
        upperStrike: upper.strike,
        qualityFlags: const {QualityFlag.strikeOutsideDistribution},
        diagnostic:
            'Relative strike span ${(relativeSpan * 100).toStringAsFixed(2)}% '
            'between ${lower.strike} and ${upper.strike} exceeds max '
            '${(maxRelativeStrikeSpan * 100).toStringAsFixed(2)}% for target '
            'strike $strike.',
      );
    }

    final weight = (strike - lower.strike) / (upper.strike - lower.strike);
    final interpolated = (lower.probabilityAbove +
            weight * (upper.probabilityAbove - lower.probabilityAbove))
        .clamp(0.0, 1.0);

    return StrikeMatchResult(
      probabilityAbove: interpolated,
      isExact: false,
      lowerStrike: lower.strike,
      upperStrike: upper.strike,
    );
  }
}

/// Convenience evaluator that applies [StrikeMatcher] using [ScanConfig]
/// parameters.
class ProbabilitySurfaceEvaluator {
  final StrikeMatcher strikeMatcher;

  const ProbabilitySurfaceEvaluator({
    this.strikeMatcher = const StrikeMatcher(),
  });

  /// Evaluates [strike] on [distribution] using [config]'s
  /// [ScanConfig.maxRelativeStrikeSpan].
  StrikeMatchResult evaluateDistribution({
    required ExpiryDistribution distribution,
    required double strike,
    ScanConfig? config,
  }) {
    final effectiveConfig = config ?? ScanConfig();
    return strikeMatcher.match(
      distribution: distribution,
      strike: strike,
      maxRelativeStrikeSpan: effectiveConfig.maxRelativeStrikeSpan,
    );
  }
}
