import 'package:options_tools/screener/config.dart';
import 'package:options_tools/screener/models.dart';
import 'package:options_tools/screener/pricing/terminal_pricer.dart';
import 'package:options_tools/screener/pricing/touch_pricer.dart';
import 'package:test/test.dart';

void main() {
  final asOfUtc = DateTime.utc(2026, 6, 1, 12, 0, 0);
  final expiry1 = DateTime.utc(2026, 6, 5, 8, 0, 0);
  final expiry2 = DateTime.utc(2026, 6, 7, 8, 0, 0);
  final midpointExpiry = DateTime.utc(2026, 6, 6, 8, 0, 0);
  final obsStart = DateTime.utc(2026, 6, 1, 0, 0, 0);

  ExpiryDistribution makeDist(
    DateTime expiry,
    List<(double, double)> strikeProbs,
  ) =>
      ExpiryDistribution(
        expiryUtc: expiry,
        points: [
          for (final (k, q) in strikeProbs)
            ProbabilityPoint(strike: k, probabilityAbove: q),
        ],
      );

  ProbabilitySurface makeSurface({
    CryptoAsset asset = CryptoAsset.btc,
    double spotPrice = 100000.0,
    required List<ExpiryDistribution> distributions,
  }) =>
      ProbabilitySurface(
        asset: asset,
        observedAtUtc: asOfUtc,
        spotPrice: spotPrice,
        quoteCurrency: 'USDC',
        settlementCurrency: 'USDC',
        distributions: distributions,
      );

  CryptoContract makeContract({
    CryptoAsset asset = CryptoAsset.btc,
    required ContractType type,
    ComparisonOperator? comparison,
    required double strike,
    DateTime? expiryUtc,
    DateTime? observationStartUtc,
  }) {
    final effectiveComparison = comparison ??
        switch (type) {
          ContractType.expiryAbove => ComparisonOperator.greaterThan,
          ContractType.expiryBelow => ComparisonOperator.lessThan,
          ContractType.touchUp => ComparisonOperator.greaterThanOrEqual,
          ContractType.touchDown => ComparisonOperator.lessThanOrEqual,
        };
    return CryptoContract(
      marketId: 'mkt-1',
      conditionId: 'cond-1',
      yesTokenId: 'yes-1',
      noTokenId: 'no-1',
      marketSlug: 'btc-test-market',
      question: 'Test BTC contract',
      resolutionRules: 'Test rules',
      asset: asset,
      type: type,
      comparison: effectiveComparison,
      strike: strike,
      observationStartUtc:
          type.isTouch ? (observationStartUtc ?? obsStart) : null,
      expiryUtc: expiryUtc ?? expiry1,
    );
  }

  group('TerminalPricer', () {
    const pricer = TerminalPricer();

    final surface = makeSurface(
      distributions: [
        makeDist(expiry1, [
          (95000.0, 0.70),
          (100000.0, 0.50),
          (105000.0, 0.30),
          (110000.0, 0.15),
        ]),
        makeDist(expiry2, [
          (95000.0, 0.65),
          (100000.0, 0.50),
          (105000.0, 0.40),
          (110000.0, 0.25),
        ]),
      ],
    );

    test('expiryAbove with qAbove = 0.30 produces probabilityYes = 0.30', () {
      final contract = makeContract(
        type: ContractType.expiryAbove,
        strike: 105000.0,
        expiryUtc: expiry1,
      );

      final estimate = pricer.price(contract, surface, asOfUtc);
      expect(estimate, isNotNull);
      expect(estimate!.model, PricingModel.terminalDistribution);
      expect(estimate.matchType, MatchType.exact);
      expect(estimate.probabilityYes, closeTo(0.30, 1e-12));
      expect(estimate.terminalProbabilityAbove, closeTo(0.30, 1e-12));
      expect(estimate.calculatedAtUtc, asOfUtc);
      expect(estimate.qualityFlags, isEmpty);
    });

    test('expiryBelow with qAbove = 0.30 produces probabilityYes = 0.70', () {
      final contract = makeContract(
        type: ContractType.expiryBelow,
        strike: 105000.0,
        expiryUtc: expiry1,
      );

      final estimate = pricer.price(contract, surface, asOfUtc);
      expect(estimate, isNotNull);
      expect(estimate!.model, PricingModel.terminalDistribution);
      expect(estimate.matchType, MatchType.exact);
      expect(estimate.probabilityYes, closeTo(0.70, 1e-12));
      expect(estimate.terminalProbabilityAbove, closeTo(0.30, 1e-12));
      expect(estimate.calculatedAtUtc, asOfUtc);
      expect(estimate.qualityFlags, isEmpty);
    });

    test('interpolated expiry preserves bracketing metadata and flag', () {
      final contractAbove = makeContract(
        type: ContractType.expiryAbove,
        strike: 105000.0,
        expiryUtc: midpointExpiry,
      );
      final estimateAbove = pricer.price(contractAbove, surface, asOfUtc);
      expect(estimateAbove, isNotNull);
      expect(estimateAbove!.matchType, MatchType.interpolated);
      expect(estimateAbove.probabilityYes, closeTo(0.35, 1e-12));
      expect(estimateAbove.terminalProbabilityAbove, closeTo(0.35, 1e-12));
      expect(estimateAbove.lowerExpiryEstimate, closeTo(0.30, 1e-12));
      expect(estimateAbove.upperExpiryEstimate, closeTo(0.40, 1e-12));
      expect(estimateAbove.lowerExpiryUtc, expiry1);
      expect(estimateAbove.upperExpiryUtc, expiry2);
      expect(
        estimateAbove.qualityFlags,
        contains(QualityFlag.interpolatedExpiry),
      );

      final contractBelow = makeContract(
        type: ContractType.expiryBelow,
        strike: 105000.0,
        expiryUtc: midpointExpiry,
      );
      final estimateBelow = pricer.price(contractBelow, surface, asOfUtc);
      expect(estimateBelow, isNotNull);
      expect(estimateBelow!.matchType, MatchType.interpolated);
      expect(estimateBelow.probabilityYes, closeTo(0.65, 1e-12));
      expect(estimateBelow.terminalProbabilityAbove, closeTo(0.35, 1e-12));
      expect(estimateBelow.lowerExpiryEstimate, closeTo(0.70, 1e-12));
      expect(estimateBelow.upperExpiryEstimate, closeTo(0.60, 1e-12));
      expect(
        estimateBelow.qualityFlags,
        contains(QualityFlag.interpolatedExpiry),
      );
    });

    test('rejects touch contracts cleanly', () {
      final touchContract = makeContract(
        type: ContractType.touchUp,
        strike: 110000.0,
        expiryUtc: expiry1,
      );
      final diagnostics = <String>[];
      final estimate = pricer.price(
        touchContract,
        surface,
        asOfUtc,
        diagnostics: diagnostics,
      );
      expect(estimate, isNull);
      expect(diagnostics, isNotEmpty);

      final outcome = pricer.priceWithDiagnostics(
        contract: touchContract,
        surface: surface,
        asOfUtc: asOfUtc,
      );
      expect(outcome.isAvailable, isFalse);
      expect(outcome.estimate, isNull);
      expect(outcome.diagnostics, isNotEmpty);
    });

    test('fails closed on asset mismatch', () {
      final ethContract = makeContract(
        asset: CryptoAsset.eth,
        type: ContractType.expiryAbove,
        strike: 3500.0,
        expiryUtc: expiry1,
      );
      final outcome = pricer.priceWithDiagnostics(
        contract: ethContract,
        surface: surface,
        asOfUtc: asOfUtc,
      );
      expect(outcome.estimate, isNull);
      expect(outcome.qualityFlags, contains(QualityFlag.missingOptionChain));
      expect(outcome.diagnostics, isNotEmpty);
    });

    test('propagates matcher failure flags and diagnostics when unavailable',
        () {
      final outOfRangeContract = makeContract(
        type: ContractType.expiryAbove,
        strike: 150000.0,
        expiryUtc: expiry1,
      );
      final outcome = pricer.priceWithDiagnostics(
        contract: outOfRangeContract,
        surface: surface,
        asOfUtc: asOfUtc,
      );
      expect(outcome.estimate, isNull);
      expect(
        outcome.qualityFlags,
        contains(QualityFlag.strikeOutsideDistribution),
      );
      expect(outcome.diagnostics, isNotEmpty);
    });
  });

  group('TouchPricer', () {
    const pricer = TouchPricer();

    final surface = makeSurface(
      distributions: [
        makeDist(expiry1, [
          (90000.0, 0.80),
          (95000.0, 0.60),
          (100000.0, 0.40),
          (105000.0, 0.23),
          (110000.0, 0.20),
        ]),
        makeDist(expiry2, [
          (90000.0, 0.74),
          (95000.0, 0.56),
          (100000.0, 0.42),
          (105000.0, 0.27),
          (110000.0, 0.24),
        ]),
      ],
    );

    test('touchUp with qAbove = 0.20 => probabilityYes = 0.40 + heuristic flag',
        () {
      final contract = makeContract(
        type: ContractType.touchUp,
        strike: 110000.0,
        expiryUtc: expiry1,
      );

      final result = pricer.price(
        contract: contract,
        surface: surface,
        barrierState: BarrierState.untouched,
        resolutionSpotPrice: 100000.0,
        asOfUtc: asOfUtc,
      );

      expect(result.isAvailable, isTrue);
      expect(result.isAlreadyHit, isFalse);
      expect(result.isUnsupportedDirection, isFalse);
      expect(result.estimate, isNotNull);
      expect(
        result.estimate!.model,
        PricingModel.directionalReflectionHeuristic,
      );
      expect(result.estimate!.matchType, MatchType.exact);
      expect(result.estimate!.probabilityYes, closeTo(0.40, 1e-12));
      expect(result.estimate!.terminalProbabilityAbove, closeTo(0.20, 1e-12));
      expect(
        result.estimate!.qualityFlags,
        contains(QualityFlag.heuristicTouchModel),
      );
      expect(result.qualityFlags, contains(QualityFlag.heuristicTouchModel));
    });

    test(
        'touchDown with qAbove = 0.80 => directional tail 0.20 => '
        'probabilityYes = 0.40 + heuristic flag', () {
      final contract = makeContract(
        type: ContractType.touchDown,
        strike: 90000.0,
        expiryUtc: expiry1,
      );

      final result = pricer.price(
        contract: contract,
        surface: surface,
        barrierState: BarrierState.untouched,
        resolutionSpotPrice: 100000.0,
        asOfUtc: asOfUtc,
      );

      expect(result.isAvailable, isTrue);
      expect(result.estimate, isNotNull);
      expect(
        result.estimate!.model,
        PricingModel.directionalReflectionHeuristic,
      );
      expect(result.estimate!.probabilityYes, closeTo(0.40, 1e-12));
      expect(result.estimate!.terminalProbabilityAbove, closeTo(0.80, 1e-12));
      expect(
        result.estimate!.qualityFlags,
        contains(QualityFlag.heuristicTouchModel),
      );
    });

    test('touchUp with qAbove = 0.23 => probabilityYes = 0.46', () {
      final contract = makeContract(
        type: ContractType.touchUp,
        strike: 105000.0,
        expiryUtc: expiry1,
      );

      final result = pricer.price(
        contract: contract,
        surface: surface,
        barrierState: BarrierState.untouched,
        resolutionSpotPrice: 100000.0,
        asOfUtc: asOfUtc,
      );

      expect(result.isAvailable, isTrue);
      expect(result.estimate!.probabilityYes, closeTo(0.46, 1e-12));
      expect(
        result.estimate!.qualityFlags,
        contains(QualityFlag.heuristicTouchModel),
      );
    });

    test(
        'directional tail = 0.60 fails closed with unsupportedTouchDirection '
        '(never clamped to 1.0)', () {
      final contract = makeContract(
        type: ContractType.touchUp,
        strike: 95000.0,
        expiryUtc: expiry1,
      );

      // Spot is strictly below the 95,000 touchUp barrier, yet the options
      // surface implies P(S_T > 95,000) = 0.60 > 0.50.
      final result = pricer.price(
        contract: contract,
        surface: surface,
        barrierState: BarrierState.untouched,
        resolutionSpotPrice: 94000.0,
        asOfUtc: asOfUtc,
      );

      expect(result.estimate, isNull);
      expect(result.isUnsupportedDirection, isTrue);
      expect(
        result.qualityFlags,
        contains(QualityFlag.unsupportedTouchDirection),
      );
      expect(result.diagnostics, isNotEmpty);
    });

    test(
        'touchDown directional tail > 0.5 fails closed with '
        'unsupportedTouchDirection', () {
      final contract = makeContract(
        type: ContractType.touchDown,
        strike: 100000.0,
        expiryUtc: expiry1,
      );

      // Spot is strictly above 100,000, while P(S_T > 100,000) = 0.40 =>
      // downward directional tail = 0.60 > 0.50.
      final result = pricer.price(
        contract: contract,
        surface: surface,
        barrierState: BarrierState.untouched,
        resolutionSpotPrice: 101000.0,
        asOfUtc: asOfUtc,
      );

      expect(result.estimate, isNull);
      expect(result.isUnsupportedDirection, isTrue);
      expect(
        result.qualityFlags,
        contains(QualityFlag.unsupportedTouchDirection),
      );
    });

    test('barrierState == alreadyHit => estimate == null, isAlreadyHit == true',
        () {
      final contract = makeContract(
        type: ContractType.touchUp,
        strike: 110000.0,
        expiryUtc: expiry1,
      );

      final result = pricer.price(
        contract: contract,
        surface: surface,
        barrierState: BarrierState.alreadyHit,
        resolutionSpotPrice: 100000.0,
        asOfUtc: asOfUtc,
      );

      expect(result.estimate, isNull);
      expect(result.isAlreadyHit, isTrue);
      expect(result.isUnsupportedDirection, isFalse);
      expect(result.diagnostics, isNotEmpty);
    });

    test(
        'barrierState == unknown => estimate == null, '
        'QualityFlag.incompletePriceHistory', () {
      final contract = makeContract(
        type: ContractType.touchUp,
        strike: 110000.0,
        expiryUtc: expiry1,
      );

      final result = pricer.price(
        contract: contract,
        surface: surface,
        barrierState: BarrierState.unknown,
        resolutionSpotPrice: 100000.0,
        asOfUtc: asOfUtc,
      );

      expect(result.estimate, isNull);
      expect(result.isAlreadyHit, isFalse);
      expect(
        result.qualityFlags,
        contains(QualityFlag.incompletePriceHistory),
      );
    });

    test('missing or invalid resolutionSpotPrice fails closed', () {
      final contract = makeContract(
        type: ContractType.touchUp,
        strike: 110000.0,
        expiryUtc: expiry1,
      );

      for (final badSpot in [null, 0.0, -50.0, double.nan, double.infinity]) {
        final result = pricer.price(
          contract: contract,
          surface: surface,
          barrierState: BarrierState.untouched,
          resolutionSpotPrice: badSpot,
          asOfUtc: asOfUtc,
        );
        expect(result.estimate, isNull);
        expect(
          result.qualityFlags,
          contains(QualityFlag.incompletePriceHistory),
        );
      }
    });

    test('spot on wrong side of barrier fails closed', () {
      final upContract = makeContract(
        type: ContractType.touchUp,
        strike: 110000.0,
        expiryUtc: expiry1,
      );
      final upResult = pricer.price(
        contract: upContract,
        surface: surface,
        barrierState: BarrierState.untouched,
        resolutionSpotPrice: 110000.0,
        asOfUtc: asOfUtc,
      );
      expect(upResult.estimate, isNull);
      expect(upResult.isUnsupportedDirection, isTrue);
      expect(
        upResult.qualityFlags,
        contains(QualityFlag.unsupportedTouchDirection),
      );

      final downContract = makeContract(
        type: ContractType.touchDown,
        strike: 90000.0,
        expiryUtc: expiry1,
      );
      final downResult = pricer.price(
        contract: downContract,
        surface: surface,
        barrierState: BarrierState.untouched,
        resolutionSpotPrice: 89500.0,
        asOfUtc: asOfUtc,
      );
      expect(downResult.estimate, isNull);
      expect(downResult.isUnsupportedDirection, isTrue);
      expect(
        downResult.qualityFlags,
        contains(QualityFlag.unsupportedTouchDirection),
      );
    });

    test('interpolated expiry carries interpolatedExpiry + heuristicTouchModel',
        () {
      final contract = makeContract(
        type: ContractType.touchUp,
        strike: 110000.0,
        expiryUtc: midpointExpiry,
      );

      // qAbove at expiry1 = 0.20, at expiry2 = 0.24 => midpoint qAbove = 0.22
      // => qTouch = 0.44.
      final result = pricer.price(
        contract: contract,
        surface: surface,
        barrierState: BarrierState.untouched,
        resolutionSpotPrice: 100000.0,
        asOfUtc: asOfUtc,
        config: ScanConfig(),
      );

      expect(result.isAvailable, isTrue);
      expect(result.estimate!.matchType, MatchType.interpolated);
      expect(result.estimate!.probabilityYes, closeTo(0.44, 1e-12));
      expect(result.estimate!.terminalProbabilityAbove, closeTo(0.22, 1e-12));
      expect(result.estimate!.lowerExpiryEstimate, closeTo(0.40, 1e-12));
      expect(result.estimate!.upperExpiryEstimate, closeTo(0.48, 1e-12));
      expect(result.estimate!.lowerExpiryUtc, expiry1);
      expect(result.estimate!.upperExpiryUtc, expiry2);
      expect(
        result.estimate!.qualityFlags,
        containsAll([
          QualityFlag.interpolatedExpiry,
          QualityFlag.heuristicTouchModel,
        ]),
      );
    });

    test('rejects terminal contracts cleanly', () {
      final terminalContract = makeContract(
        type: ContractType.expiryAbove,
        strike: 110000.0,
        expiryUtc: expiry1,
      );
      final result = pricer.price(
        contract: terminalContract,
        surface: surface,
        barrierState: BarrierState.notApplicable,
        resolutionSpotPrice: 100000.0,
        asOfUtc: asOfUtc,
      );
      expect(result.estimate, isNull);
      expect(result.diagnostics, isNotEmpty);
    });
  });
}
