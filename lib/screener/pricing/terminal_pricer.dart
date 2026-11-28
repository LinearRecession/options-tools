import '../config.dart';
import '../models.dart';
import 'expiration_matcher.dart';

/// Structured result from [TerminalPricer.priceWithDiagnostics].
class PricingOutcome {
  final PricingEstimate? estimate;
  final Set<QualityFlag> qualityFlags;
  final List<String> diagnostics;

  PricingOutcome({
    this.estimate,
    Set<QualityFlag> qualityFlags = const {},
    List<String> diagnostics = const [],
  })  : qualityFlags = Set<QualityFlag>.unmodifiable(qualityFlags),
        diagnostics = List<String>.unmodifiable(diagnostics);

  /// Whether a valid terminal pricing estimate was produced.
  bool get isAvailable => estimate != null;

  Map<String, Object?> toJson() => {
        'estimate': estimate?.toJson(),
        'qualityFlags': (qualityFlags.map((f) => f.name).toList()..sort()),
        'diagnostics': diagnostics,
      };
}

/// Prices terminal digital contracts ([ContractType.expiryAbove] and
/// [ContractType.expiryBelow]) against a Deribit [ProbabilitySurface].
///
/// Pure Dart implementation: performs no network I/O and does not read the
/// system clock.
class TerminalPricer {
  final ExpirationMatcher expirationMatcher;

  const TerminalPricer({
    this.expirationMatcher = const ExpirationMatcher(),
  });

  /// Computes a [PricingEstimate] for a terminal contract, returning `null`
  /// when pricing fails closed.
  ///
  /// If [diagnostics] is provided, any diagnostic messages produced during
  /// pricing are appended to it.
  PricingEstimate? price(
    CryptoContract contract,
    ProbabilitySurface surface,
    DateTime asOfUtc, {
    ScanConfig? config,
    List<String>? diagnostics,
  }) {
    final outcome = priceWithDiagnostics(
      contract: contract,
      surface: surface,
      asOfUtc: asOfUtc,
      config: config,
    );
    if (diagnostics != null && outcome.diagnostics.isNotEmpty) {
      diagnostics.addAll(outcome.diagnostics);
    }
    return outcome.estimate;
  }

  /// Computes a [PricingOutcome] containing the [PricingEstimate] (or `null`
  /// on fail-closed), [QualityFlag]s, and structured diagnostics.
  ///
  /// For [ContractType.expiryAbove], `probabilityYes = q(S_T > K)`.
  /// For [ContractType.expiryBelow], `probabilityYes = 1.0 - q(S_T > K)`.
  ///
  /// When the expiry is interpolated, `lowerExpiryEstimate` and
  /// `upperExpiryEstimate` represent the bracketing expiry YES probabilities
  /// (i.e. `q` for [ContractType.expiryAbove] and `1.0 - q` for
  /// [ContractType.expiryBelow]), while `terminalProbabilityAbove` preserves
  /// `q(S_T > K)`.
  PricingOutcome priceWithDiagnostics({
    required CryptoContract contract,
    required ProbabilitySurface surface,
    required DateTime asOfUtc,
    ScanConfig? config,
  }) {
    if (contract.type != ContractType.expiryAbove &&
        contract.type != ContractType.expiryBelow) {
      return PricingOutcome(
        diagnostics: [
          'TerminalPricer only supports expiryAbove and expiryBelow contracts; '
              'received ${contract.type.name}.',
        ],
      );
    }

    if (contract.asset != surface.asset) {
      return PricingOutcome(
        qualityFlags: const {QualityFlag.missingOptionChain},
        diagnostics: [
          'Contract asset ${contract.asset.symbol} does not match probability '
              'surface asset ${surface.asset.symbol}.',
        ],
      );
    }

    final effectiveConfig = config ?? ScanConfig();
    final match = expirationMatcher.match(
      surface: surface,
      expiryUtc: contract.expiryUtc,
      strike: contract.strike,
      asOfUtc: asOfUtc,
      config: effectiveConfig,
    );

    if (!match.isAvailable) {
      return PricingOutcome(
        qualityFlags: match.qualityFlags,
        diagnostics: match.diagnostics,
      );
    }

    final qAbove = match.probabilityAbove!;
    final isAbove = contract.type == ContractType.expiryAbove;
    final probabilityYes = isAbove ? qAbove : (1.0 - qAbove).clamp(0.0, 1.0);

    final lowerEstimate = match.lowerExpiryEstimate == null
        ? null
        : (isAbove
            ? match.lowerExpiryEstimate!
            : (1.0 - match.lowerExpiryEstimate!).clamp(0.0, 1.0));
    final upperEstimate = match.upperExpiryEstimate == null
        ? null
        : (isAbove
            ? match.upperExpiryEstimate!
            : (1.0 - match.upperExpiryEstimate!).clamp(0.0, 1.0));

    final estimate = PricingEstimate(
      model: PricingModel.terminalDistribution,
      matchType: match.matchType,
      probabilityYes: probabilityYes,
      terminalProbabilityAbove: qAbove,
      lowerExpiryEstimate: lowerEstimate,
      upperExpiryEstimate: upperEstimate,
      lowerExpiryUtc: match.lowerExpiryUtc,
      upperExpiryUtc: match.upperExpiryUtc,
      calculatedAtUtc: asOfUtc.toUtc(),
      qualityFlags: match.qualityFlags,
    );

    return PricingOutcome(
      estimate: estimate,
      qualityFlags: estimate.qualityFlags,
      diagnostics: match.diagnostics,
    );
  }
}
