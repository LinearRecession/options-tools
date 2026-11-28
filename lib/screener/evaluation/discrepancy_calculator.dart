import '../config.dart';
import '../models.dart';
import 'fee_calculator.dart';
import 'order_book_evaluator.dart';
import 'quality_validator.dart';

/// Pure discrepancy and signal evaluator for Polymarket crypto contracts.
///
/// Combines [OrderBookEvaluator], [FeeCalculator], and [QualityValidator] to
/// evaluate YES and NO outcome books independently, compute cost- and
/// buffer-adjusted gaps, and produce a [ScreenerRow] with deterministic
/// [SignalStatus] classification.
class DiscrepancyCalculator {
  static const double _gapComparisonTolerance = 1e-12;

  final OrderBookEvaluator _orderBookEvaluator;
  final FeeCalculator _feeCalculator;
  final QualityValidator _qualityValidator;

  const DiscrepancyCalculator({
    OrderBookEvaluator orderBookEvaluator = const OrderBookEvaluator(),
    FeeCalculator feeCalculator = const FeeCalculator(),
    QualityValidator qualityValidator = const QualityValidator(),
  })  : _orderBookEvaluator = orderBookEvaluator,
        _feeCalculator = feeCalculator,
        _qualityValidator = qualityValidator;

  /// Computes the total uncertainty buffer for [contract] and [pricing].
  double computeUncertaintyBuffer({
    required CryptoContract contract,
    required ScanConfig config,
    PricingEstimate? pricing,
  }) {
    final baseBuffer = contract.type.isTouch
        ? config.touchUncertaintyBuffer
        : config.terminalUncertaintyBuffer;
    final isInterpolated = pricing != null &&
        (pricing.matchType == MatchType.interpolated ||
            pricing.qualityFlags.contains(QualityFlag.interpolatedExpiry));
    return baseBuffer +
        (isInterpolated ? config.interpolatedExpiryExtraBuffer : 0.0);
  }

  /// Evaluates a single normalized [contract] and produces a complete
  /// [ScreenerRow].
  ///
  /// YES and NO sides are always evaluated independently from their own
  /// [OrderBookSnapshot]s; NO asks are never derived from YES asks.
  ScreenerRow evaluate({
    required CryptoContract contract,
    required BarrierState barrierState,
    required DateTime asOfUtc,
    required ScanConfig config,
    PricingEstimate? pricing,
    ProbabilitySurface? surface,
    OrderBookSnapshot? yesOrderBook,
    OrderBookSnapshot? noOrderBook,
    FeeSchedule? feeSchedule,
    double? resolutionSpotPrice,
    Set<QualityFlag> additionalFlags = const {},
    List<String> additionalDiagnostics = const [],
  }) {
    final nowUtc = asOfUtc.toUtc();
    final hasValidFeeSchedule =
        _qualityValidator.isValidFeeSchedule(feeSchedule);
    final uncertaintyBuffer = computeUncertaintyBuffer(
      contract: contract,
      config: config,
      pricing: pricing,
    );

    final modelYes = pricing?.probabilityYes;
    final modelNo =
        modelYes == null ? null : (1.0 - modelYes).clamp(0.0, 1.0).toDouble();

    final yesResult = _evaluateSide(
      side: OutcomeSide.yes,
      book: yesOrderBook,
      modelProbability: modelYes,
      feeSchedule: hasValidFeeSchedule ? feeSchedule : null,
      targetShares: config.targetEvaluationShares,
      uncertaintyBuffer: uncertaintyBuffer,
    );

    final noResult = _evaluateSide(
      side: OutcomeSide.no,
      book: noOrderBook,
      modelProbability: modelNo,
      feeSchedule: hasValidFeeSchedule ? feeSchedule : null,
      targetShares: config.targetEvaluationShares,
      uncertaintyBuffer: uncertaintyBuffer,
    );

    final validation = _qualityValidator.validate(
      contract: contract,
      barrierState: barrierState,
      asOfUtc: nowUtc,
      config: config,
      surface: surface,
      pricing: pricing,
      yesOrderBook: yesOrderBook,
      noOrderBook: noOrderBook,
      yesSimulation: yesResult.simulation,
      noSimulation: noResult.simulation,
      feeSchedule: feeSchedule,
      resolutionSpotPrice: resolutionSpotPrice,
      additionalFlags: additionalFlags,
      additionalDiagnostics: additionalDiagnostics,
    );

    final diagnostics = <String>[...validation.diagnostics];
    if (!contract.acceptingOrders) {
      diagnostics.add('Contract is not currently accepting orders.');
    }

    final status = _classifyStatus(
      contract: contract,
      barrierState: barrierState,
      pricing: pricing,
      yesOrderBook: yesOrderBook,
      noOrderBook: noOrderBook,
      yesEvaluation: yesResult.evaluation,
      noEvaluation: noResult.evaluation,
      validation: validation,
      config: config,
    );

    return ScreenerRow(
      contract: contract,
      barrierState: barrierState,
      pricing: pricing,
      yes: yesResult.evaluation,
      no: noResult.evaluation,
      status: status,
      qualityFlags: validation.allFlags,
      diagnostics: diagnostics,
      yesOrderBook: yesOrderBook,
      noOrderBook: noOrderBook,
      deribitObservedAtUtc: surface?.observedAtUtc,
      spotPrice: resolutionSpotPrice,
    );
  }

  _SideEvaluationResult _evaluateSide({
    required OutcomeSide side,
    required OrderBookSnapshot? book,
    required double? modelProbability,
    required FeeSchedule? feeSchedule,
    required double targetShares,
    required double uncertaintyBuffer,
  }) {
    if (book == null) {
      return const _SideEvaluationResult(evaluation: null, simulation: null);
    }

    if (!book.isValid || book.isCrossed) {
      final sim = _orderBookEvaluator.simulateBuy(
        book: book,
        side: side,
        targetShares: targetShares,
        feeSchedule: null,
      );
      return _SideEvaluationResult(evaluation: null, simulation: sim);
    }

    final sim = _orderBookEvaluator.simulateBuy(
      book: book,
      side: side,
      targetShares: targetShares,
      feeSchedule: feeSchedule,
    );

    if (!sim.sufficientDepth || sim.vwap == null || sim.filledShares <= 0.0) {
      return _SideEvaluationResult(
        evaluation: OutcomeEvaluation(
          side: side,
          modelProbability: modelProbability,
          bestAsk: sim.bestAsk,
          executableAveragePrice: sim.vwap,
          evaluatedShares: sim.filledShares,
          uncertaintyBuffer: uncertaintyBuffer,
        ),
        simulation: sim,
      );
    }

    final vwap = sim.vwap!;
    final grossGap = modelProbability == null ? null : modelProbability - vwap;

    if (feeSchedule == null) {
      return _SideEvaluationResult(
        evaluation: OutcomeEvaluation(
          side: side,
          modelProbability: modelProbability,
          bestAsk: sim.bestAsk,
          executableAveragePrice: vwap,
          evaluatedShares: sim.filledShares,
          grossGap: grossGap,
          uncertaintyBuffer: uncertaintyBuffer,
        ),
        simulation: sim,
      );
    }

    final totalFee = _feeCalculator.calculateFee(sim.fills, feeSchedule);
    final feePerShare = totalFee / sim.filledShares;
    final totalCostPerShare = vwap + feePerShare;

    double? netGap;
    double? bufferedGap;
    double? modelImpliedReturn;
    if (modelProbability != null) {
      netGap = modelProbability - totalCostPerShare;
      bufferedGap = netGap - uncertaintyBuffer;
      modelImpliedReturn = totalCostPerShare > 0.0
          ? (modelProbability - totalCostPerShare) / totalCostPerShare
          : 0.0;
    }

    return _SideEvaluationResult(
      evaluation: OutcomeEvaluation(
        side: side,
        modelProbability: modelProbability,
        bestAsk: sim.bestAsk,
        executableAveragePrice: vwap,
        evaluatedShares: sim.filledShares,
        feePerShare: feePerShare,
        totalCostPerShare: totalCostPerShare,
        grossGap: grossGap,
        netGap: netGap,
        bufferedGap: bufferedGap,
        uncertaintyBuffer: uncertaintyBuffer,
        modelImpliedReturn: modelImpliedReturn,
      ),
      simulation: sim,
    );
  }

  SignalStatus _classifyStatus({
    required CryptoContract contract,
    required BarrierState barrierState,
    required PricingEstimate? pricing,
    required OrderBookSnapshot? yesOrderBook,
    required OrderBookSnapshot? noOrderBook,
    required OutcomeEvaluation? yesEvaluation,
    required OutcomeEvaluation? noEvaluation,
    required QualityValidationResult validation,
    required ScanConfig config,
  }) {
    if (barrierState == BarrierState.alreadyHit) {
      return SignalStatus.alreadyResolved;
    }

    if (pricing == null ||
        pricing.probabilityYes == null ||
        pricing.matchType == MatchType.unavailable ||
        barrierState == BarrierState.unknown ||
        (yesOrderBook == null && noOrderBook == null)) {
      return SignalStatus.insufficientData;
    }

    if (_qualityValidator.hasStalenessFlag(validation.allFlags)) {
      return SignalStatus.stale;
    }

    if (contract.acceptingOrders) {
      final yesSignals = _sideSignals(
        evaluation: yesEvaluation,
        sideFlags: validation.flagsForSide(OutcomeSide.yes),
        config: config,
      );
      final noSignals = _sideSignals(
        evaluation: noEvaluation,
        sideFlags: validation.flagsForSide(OutcomeSide.no),
        config: config,
      );
      if (yesSignals || noSignals) {
        return SignalStatus.researchSignal;
      }
    }

    return SignalStatus.noSignal;
  }

  bool _sideSignals({
    required OutcomeEvaluation? evaluation,
    required Set<QualityFlag> sideFlags,
    required ScanConfig config,
  }) {
    if (evaluation == null || evaluation.bufferedGap == null) {
      return false;
    }
    if (!_qualityValidator.allowsSignal(sideFlags)) {
      return false;
    }
    return evaluation.bufferedGap! >=
        config.minBufferedGap - _gapComparisonTolerance;
  }
}

class _SideEvaluationResult {
  final OutcomeEvaluation? evaluation;
  final OrderBookSimulation? simulation;

  const _SideEvaluationResult({
    required this.evaluation,
    required this.simulation,
  });
}
