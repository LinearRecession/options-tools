import '../config.dart';
import '../models.dart';
import 'probability_surface.dart';

/// Result of matching a target contract expiration and strike against a
/// Deribit [ProbabilitySurface].
class ExpiryMatchResult {
  final MatchType matchType;
  final double? probabilityAbove;
  final double? lowerExpiryEstimate;
  final double? upperExpiryEstimate;
  final DateTime? lowerExpiryUtc;
  final DateTime? upperExpiryUtc;
  final Set<QualityFlag> qualityFlags;
  final List<String> diagnostics;

  ExpiryMatchResult({
    required this.matchType,
    this.probabilityAbove,
    this.lowerExpiryEstimate,
    this.upperExpiryEstimate,
    DateTime? lowerExpiryUtc,
    DateTime? upperExpiryUtc,
    Set<QualityFlag> qualityFlags = const {},
    List<String> diagnostics = const [],
  })  : lowerExpiryUtc = lowerExpiryUtc?.toUtc(),
        upperExpiryUtc = upperExpiryUtc?.toUtc(),
        qualityFlags = Set<QualityFlag>.unmodifiable(qualityFlags),
        diagnostics = List<String>.unmodifiable(diagnostics) {
    _validateProbability(probabilityAbove, 'probabilityAbove');
    _validateProbability(lowerExpiryEstimate, 'lowerExpiryEstimate');
    _validateProbability(upperExpiryEstimate, 'upperExpiryEstimate');
  }

  /// Whether a valid probability estimate was produced.
  bool get isAvailable =>
      matchType != MatchType.unavailable && probabilityAbove != null;

  /// Joined diagnostic message, or `null` if no diagnostics were recorded.
  String? get diagnostic => diagnostics.isEmpty ? null : diagnostics.join('; ');

  Map<String, Object?> toJson() => {
        'matchType': matchType.name,
        'probabilityAbove': probabilityAbove,
        'lowerExpiryEstimate': lowerExpiryEstimate,
        'upperExpiryEstimate': upperExpiryEstimate,
        'lowerExpiryUtc': lowerExpiryUtc?.toUtc().toIso8601String(),
        'upperExpiryUtc': upperExpiryUtc?.toUtc().toIso8601String(),
        'qualityFlags': (qualityFlags.map((f) => f.name).toList()..sort()),
        'diagnostics': diagnostics,
      };

  static void _validateProbability(double? value, String name) {
    if (value != null && (!value.isFinite || value < 0.0 || value > 1.0)) {
      throw ArgumentError.value(
        value,
        name,
        'must be finite and in [0.0, 1.0]',
      );
    }
  }
}

/// Matches a target contract expiration and strike against a
/// [ProbabilitySurface] using exact expiry lookup or time-linear interpolation
/// between tightest bracketing expiries.
class ExpirationMatcher {
  /// Maximum absolute difference from an option expiry treated as exact.
  static const Duration exactExpiryTolerance = Duration(seconds: 1);

  final StrikeMatcher strikeMatcher;

  const ExpirationMatcher({
    this.strikeMatcher = const StrikeMatcher(),
  });

  /// Evaluates P(S_T > [strike]) at [expiryUtc] on [surface] as of [asOfUtc].
  ///
  /// Fails closed with [MatchType.unavailable] when:
  /// - [expiryUtc] is not strictly after [asOfUtc];
  /// - [surface] has no expiry distributions;
  /// - [expiryUtc] is not matched within [exactExpiryTolerance] and is not
  ///   bracketed by `T1 < expiryUtc < T2` (never falls back to nearest expiry);
  /// - the bracket width `T2 - T1` exceeds [ScanConfig.maxExpiryBracketWidth];
  /// - the distance from [expiryUtc] to `T1` or `T2` exceeds
  ///   [ScanConfig.maxExpiryBracketDistance]; or
  /// - [strike] cannot be validly evaluated on the matched or bracketing
  ///   distributions.
  ExpiryMatchResult match({
    required ProbabilitySurface surface,
    required DateTime expiryUtc,
    required double strike,
    required DateTime asOfUtc,
    ScanConfig? config,
  }) {
    final effectiveConfig = config ?? ScanConfig();
    final targetExpiry = expiryUtc.toUtc();
    final now = asOfUtc.toUtc();

    if (!targetExpiry.isAfter(now)) {
      return ExpiryMatchResult(
        matchType: MatchType.unavailable,
        qualityFlags: const {QualityFlag.expiryOutsideDistribution},
        diagnostics: [
          'Target expiry ${targetExpiry.toIso8601String()} is not after '
              'asOfUtc ${now.toIso8601String()}.',
        ],
      );
    }

    final distributions = surface.distributions;
    if (distributions.isEmpty) {
      return ExpiryMatchResult(
        matchType: MatchType.unavailable,
        qualityFlags: const {QualityFlag.missingOptionChain},
        diagnostics: [
          'Probability surface for ${surface.asset.symbol} contains no '
              'expiry distributions.',
        ],
      );
    }

    // Check for an exact expiry match within tolerance.
    ExpiryDistribution? exactMatch;
    Duration? bestExactDiff;
    for (final dist in distributions) {
      final diff = dist.expiryUtc.difference(targetExpiry).abs();
      if (diff <= exactExpiryTolerance &&
          (bestExactDiff == null || diff < bestExactDiff)) {
        exactMatch = dist;
        bestExactDiff = diff;
      }
    }

    if (exactMatch != null) {
      final strikeResult = strikeMatcher.match(
        distribution: exactMatch,
        strike: strike,
        maxRelativeStrikeSpan: effectiveConfig.maxRelativeStrikeSpan,
      );
      if (!strikeResult.isAvailable) {
        return ExpiryMatchResult(
          matchType: MatchType.unavailable,
          qualityFlags: strikeResult.qualityFlags,
          diagnostics: [
            if (strikeResult.diagnostic != null) strikeResult.diagnostic!,
          ],
        );
      }
      return ExpiryMatchResult(
        matchType: MatchType.exact,
        probabilityAbove: strikeResult.probabilityAbove,
        qualityFlags: strikeResult.qualityFlags,
      );
    }

    // Find tightest bracketing expiries T1 < targetExpiry < T2.
    // ProbabilitySurface guarantees distributions are sorted ascending.
    ExpiryDistribution? lower;
    ExpiryDistribution? upper;
    for (final dist in distributions) {
      if (dist.expiryUtc.isBefore(targetExpiry)) {
        lower = dist;
      } else if (dist.expiryUtc.isAfter(targetExpiry)) {
        upper = dist;
        break;
      }
    }

    if (lower == null || upper == null) {
      return ExpiryMatchResult(
        matchType: MatchType.unavailable,
        lowerExpiryUtc: lower?.expiryUtc,
        upperExpiryUtc: upper?.expiryUtc,
        qualityFlags: const {QualityFlag.expiryOutsideDistribution},
        diagnostics: [
          'Target expiry ${targetExpiry.toIso8601String()} is not bracketed '
              'by surface expiries '
              '[${distributions.first.expiryUtc.toIso8601String()}, '
              '${distributions.last.expiryUtc.toIso8601String()}].',
        ],
      );
    }

    final bracketWidth = upper.expiryUtc.difference(lower.expiryUtc);
    if (bracketWidth > effectiveConfig.maxExpiryBracketWidth) {
      return ExpiryMatchResult(
        matchType: MatchType.unavailable,
        lowerExpiryUtc: lower.expiryUtc,
        upperExpiryUtc: upper.expiryUtc,
        qualityFlags: const {QualityFlag.excessiveExpiryGap},
        diagnostics: [
          'Expiry bracket width ${bracketWidth.inHours}h between '
              '${lower.expiryUtc.toIso8601String()} and '
              '${upper.expiryUtc.toIso8601String()} exceeds max '
              '${effectiveConfig.maxExpiryBracketWidth.inHours}h.',
        ],
      );
    }

    final distanceToLower = targetExpiry.difference(lower.expiryUtc);
    final distanceToUpper = upper.expiryUtc.difference(targetExpiry);
    if (distanceToLower > effectiveConfig.maxExpiryBracketDistance ||
        distanceToUpper > effectiveConfig.maxExpiryBracketDistance) {
      return ExpiryMatchResult(
        matchType: MatchType.unavailable,
        lowerExpiryUtc: lower.expiryUtc,
        upperExpiryUtc: upper.expiryUtc,
        qualityFlags: const {QualityFlag.excessiveExpiryGap},
        diagnostics: [
          'Distance to bracketing expiries '
              '(lower: ${distanceToLower.inHours}h, '
              'upper: ${distanceToUpper.inHours}h) exceeds max '
              '${effectiveConfig.maxExpiryBracketDistance.inHours}h.',
        ],
      );
    }

    final lowerStrikeResult = strikeMatcher.match(
      distribution: lower,
      strike: strike,
      maxRelativeStrikeSpan: effectiveConfig.maxRelativeStrikeSpan,
    );
    final upperStrikeResult = strikeMatcher.match(
      distribution: upper,
      strike: strike,
      maxRelativeStrikeSpan: effectiveConfig.maxRelativeStrikeSpan,
    );

    if (!lowerStrikeResult.isAvailable || !upperStrikeResult.isAvailable) {
      return ExpiryMatchResult(
        matchType: MatchType.unavailable,
        lowerExpiryEstimate: lowerStrikeResult.probabilityAbove,
        upperExpiryEstimate: upperStrikeResult.probabilityAbove,
        lowerExpiryUtc: lower.expiryUtc,
        upperExpiryUtc: upper.expiryUtc,
        qualityFlags: {
          ...lowerStrikeResult.qualityFlags,
          ...upperStrikeResult.qualityFlags,
        },
        diagnostics: [
          if (lowerStrikeResult.diagnostic != null)
            lowerStrikeResult.diagnostic!,
          if (upperStrikeResult.diagnostic != null)
            upperStrikeResult.diagnostic!,
        ],
      );
    }

    final totalMicros = bracketWidth.inMicroseconds;
    final elapsedMicros = distanceToLower.inMicroseconds;
    final weight = elapsedMicros / totalMicros;
    final q1 = lowerStrikeResult.probabilityAbove!;
    final q2 = upperStrikeResult.probabilityAbove!;
    final interpolated = ((1.0 - weight) * q1 + weight * q2).clamp(0.0, 1.0);

    return ExpiryMatchResult(
      matchType: MatchType.interpolated,
      probabilityAbove: interpolated,
      lowerExpiryEstimate: q1,
      upperExpiryEstimate: q2,
      lowerExpiryUtc: lower.expiryUtc,
      upperExpiryUtc: upper.expiryUtc,
      qualityFlags: {
        ...lowerStrikeResult.qualityFlags,
        ...upperStrikeResult.qualityFlags,
        QualityFlag.interpolatedExpiry,
      },
    );
  }
}
