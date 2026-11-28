import '../config.dart';
import '../models.dart';
import 'expiration_matcher.dart';

/// Structured result from [TouchPricer.price].
class TouchPricingResult {
  final PricingEstimate? estimate;
  final Set<QualityFlag> qualityFlags;
  final List<String> diagnostics;
  final bool isUnsupportedDirection;
  final bool isAlreadyHit;

  TouchPricingResult({
    this.estimate,
    Set<QualityFlag> qualityFlags = const {},
    List<String> diagnostics = const [],
    this.isUnsupportedDirection = false,
    this.isAlreadyHit = false,
  })  : qualityFlags = Set<QualityFlag>.unmodifiable(qualityFlags),
        diagnostics = List<String>.unmodifiable(diagnostics);

  /// Whether a valid heuristic touch estimate was produced.
  bool get isAvailable => estimate != null;

  Map<String, Object?> toJson() => {
        'estimate': estimate?.toJson(),
        'qualityFlags': (qualityFlags.map((f) => f.name).toList()..sort()),
        'diagnostics': diagnostics,
        'isUnsupportedDirection': isUnsupportedDirection,
        'isAlreadyHit': isAlreadyHit,
      };
}

/// Prices one-touch barrier contracts ([ContractType.touchUp] and
/// [ContractType.touchDown]) using the V1 directional reflection heuristic
/// (`directional_reflection_heuristic_v1`).
///
/// Pure Dart implementation: performs no network I/O and does not read the
/// system clock. Always fails closed when barrier state, spot side, option
/// surface match, or directional tail validity preconditions are not met.
class TouchPricer {
  final ExpirationMatcher expirationMatcher;

  const TouchPricer({
    this.expirationMatcher = const ExpirationMatcher(),
  });

  /// Computes a heuristic touch probability estimate for [contract] against
  /// [surface].
  ///
  /// Uses the contract's declared direction (`touchUp` => `q(S_T > K)`,
  /// `touchDown` => `1.0 - q(S_T > K)`) and scales by 2 when the directional
  /// tail is `<= 0.5`. Never infers direction from an options-implied median
  /// and never clamps an unsupported (`> 0.5`) directional tail to `1.0`.
  TouchPricingResult price({
    required CryptoContract contract,
    required ProbabilitySurface surface,
    required BarrierState barrierState,
    required double? resolutionSpotPrice,
    required DateTime asOfUtc,
    ScanConfig? config,
  }) {
    if (contract.type != ContractType.touchUp &&
        contract.type != ContractType.touchDown) {
      return TouchPricingResult(
        diagnostics: [
          'TouchPricer only supports touchUp and touchDown contracts; '
              'received ${contract.type.name}.',
        ],
      );
    }

    if (contract.asset != surface.asset) {
      return TouchPricingResult(
        qualityFlags: const {QualityFlag.missingOptionChain},
        diagnostics: [
          'Contract asset ${contract.asset.symbol} does not match probability '
              'surface asset ${surface.asset.symbol}.',
        ],
      );
    }

    // 1. Already-hit barrier is an observed event, not a heuristic estimate.
    if (barrierState == BarrierState.alreadyHit) {
      return TouchPricingResult(
        isAlreadyHit: true,
        diagnostics: [
          'Barrier at ${contract.strike} for ${contract.asset.symbol} was '
              'already hit; skipping heuristic touch pricing.',
        ],
      );
    }

    // 2. Any barrier state other than confirmed untouched fails closed.
    if (barrierState != BarrierState.untouched) {
      return TouchPricingResult(
        qualityFlags: const {QualityFlag.incompletePriceHistory},
        diagnostics: [
          'Barrier state is ${barrierState.name}; confirmed untouched history '
              'is required for touch pricing.',
        ],
      );
    }

    // 3. Resolution spot price must be present, finite, and strictly positive.
    if (resolutionSpotPrice == null ||
        !resolutionSpotPrice.isFinite ||
        resolutionSpotPrice <= 0.0) {
      return TouchPricingResult(
        qualityFlags: const {QualityFlag.incompletePriceHistory},
        diagnostics: [
          'Valid positive finite resolutionSpotPrice is required for touch '
              'pricing; received $resolutionSpotPrice.',
        ],
      );
    }

    // 4. Spot must be on the untouched side of the barrier.
    final isTouchUp = contract.type == ContractType.touchUp;
    final spotTriggered = contract.comparison.evaluate(
      resolutionSpotPrice,
      contract.strike,
    );
    final spotOnWrongSide = spotTriggered ||
        (isTouchUp
            ? resolutionSpotPrice >= contract.strike
            : resolutionSpotPrice <= contract.strike);
    if (spotOnWrongSide) {
      return TouchPricingResult(
        qualityFlags: const {QualityFlag.unsupportedTouchDirection},
        isUnsupportedDirection: true,
        diagnostics: [
          'Resolution spot price $resolutionSpotPrice is not on the untouched '
              'side of ${contract.type.name} barrier ${contract.strike}.',
        ],
      );
    }

    // 5. Match terminal expiry and strike against the Deribit surface.
    final effectiveConfig = config ?? ScanConfig();
    final match = expirationMatcher.match(
      surface: surface,
      expiryUtc: contract.expiryUtc,
      strike: contract.strike,
      asOfUtc: asOfUtc,
      config: effectiveConfig,
    );

    if (!match.isAvailable) {
      return TouchPricingResult(
        qualityFlags: match.qualityFlags,
        diagnostics: match.diagnostics,
      );
    }

    // 6. Respect the contract's declared direction; never infer from median.
    final qAbove = match.probabilityAbove!;
    final directionalTail = isTouchUp ? qAbove : (1.0 - qAbove).clamp(0.0, 1.0);

    // 7. Fail closed when directional tail exceeds 0.5 rather than clamping.
    if (directionalTail > 0.5) {
      return TouchPricingResult(
        qualityFlags: {
          ...match.qualityFlags,
          QualityFlag.unsupportedTouchDirection,
        },
        isUnsupportedDirection: true,
        diagnostics: [
          'Directional tail probability ${directionalTail.toStringAsFixed(4)} '
              'exceeds 0.5 for ${contract.type.name} at strike '
              '${contract.strike}; reflection heuristic is not applicable.',
        ],
      );
    }

    final qTouch = (2.0 * directionalTail).clamp(0.0, 1.0);

    final lowerEstimate = _bracketingTouchEstimate(
      match.lowerExpiryEstimate,
      isTouchUp: isTouchUp,
    );
    final upperEstimate = _bracketingTouchEstimate(
      match.upperExpiryEstimate,
      isTouchUp: isTouchUp,
    );

    final flags = <QualityFlag>{
      ...match.qualityFlags,
      QualityFlag.heuristicTouchModel,
    };

    final estimate = PricingEstimate(
      model: PricingModel.directionalReflectionHeuristic,
      matchType: match.matchType,
      probabilityYes: qTouch,
      terminalProbabilityAbove: qAbove,
      lowerExpiryEstimate: lowerEstimate,
      upperExpiryEstimate: upperEstimate,
      lowerExpiryUtc: match.lowerExpiryUtc,
      upperExpiryUtc: match.upperExpiryUtc,
      calculatedAtUtc: asOfUtc.toUtc(),
      qualityFlags: flags,
    );

    return TouchPricingResult(
      estimate: estimate,
      qualityFlags: estimate.qualityFlags,
      diagnostics: match.diagnostics,
    );
  }

  static double? _bracketingTouchEstimate(
    double? qAbove, {
    required bool isTouchUp,
  }) {
    if (qAbove == null) return null;
    final tail = isTouchUp ? qAbove : (1.0 - qAbove).clamp(0.0, 1.0);
    return (2.0 * tail).clamp(0.0, 1.0);
  }
}
