import 'dart:convert';

import 'package:options_tools/screener/config.dart';
import 'package:options_tools/screener/models.dart';
import 'package:options_tools/screener/providers.dart';
import 'package:test/test.dart';

void main() {
  group('Enums and helpers', () {
    test('CryptoAsset helpers', () {
      expect(CryptoAsset.btc.symbol, 'BTC');
      expect(CryptoAsset.btc.binanceSymbol, 'BTCUSDT');
      expect(CryptoAsset.eth.symbol, 'ETH');
      expect(CryptoAsset.eth.binanceSymbol, 'ETHUSDT');
      expect(CryptoAsset.fromString('BTC'), CryptoAsset.btc);
      expect(CryptoAsset.fromString('eth'), CryptoAsset.eth);
      expect(() => CryptoAsset.fromString('SOL'), throwsArgumentError);
    });

    test('ContractType.isTouch', () {
      expect(ContractType.expiryAbove.isTouch, isFalse);
      expect(ContractType.expiryBelow.isTouch, isFalse);
      expect(ContractType.touchUp.isTouch, isTrue);
      expect(ContractType.touchDown.isTouch, isTrue);
    });

    test('PricingModel.modelId', () {
      expect(
        PricingModel.terminalDistribution.modelId,
        'terminal_distribution_v1',
      );
      expect(
        PricingModel.directionalReflectionHeuristic.modelId,
        'directional_reflection_heuristic_v1',
      );
    });

    test('ComparisonOperator.evaluate handles all operators and non-finite',
        () {
      expect(ComparisonOperator.greaterThan.evaluate(100.1, 100.0), isTrue);
      expect(ComparisonOperator.greaterThan.evaluate(100.0, 100.0), isFalse);

      expect(
        ComparisonOperator.greaterThanOrEqual.evaluate(100.0, 100.0),
        isTrue,
      );
      expect(
        ComparisonOperator.greaterThanOrEqual.evaluate(99.9, 100.0),
        isFalse,
      );

      expect(ComparisonOperator.lessThan.evaluate(99.9, 100.0), isTrue);
      expect(ComparisonOperator.lessThan.evaluate(100.0, 100.0), isFalse);

      expect(ComparisonOperator.lessThanOrEqual.evaluate(100.0, 100.0), isTrue);
      expect(
          ComparisonOperator.lessThanOrEqual.evaluate(100.1, 100.0), isFalse);

      expect(
        () => ComparisonOperator.greaterThan.evaluate(double.nan, 100.0),
        throwsArgumentError,
      );
      expect(
        () => ComparisonOperator.lessThan.evaluate(100.0, double.infinity),
        throwsArgumentError,
      );
    });
  });

  group('CryptoContract validation and UTC normalization', () {
    const longYesTokenId =
        '71321045679252212594626385532706912750332728571942532289631379312455583992563';
    const longNoTokenId =
        '52114319501245915516055106046884209969926127482827954674443846427813813222426';

    test('preserves long string token IDs and normalizes timestamps to UTC',
        () {
      final localExpiry = DateTime(2026, 6, 26, 12, 0);
      final contract = CryptoContract(
        marketId: 'mkt-1',
        conditionId: '0xabc',
        yesTokenId: longYesTokenId,
        noTokenId: longNoTokenId,
        eventSlug: 'btc-above-100k',
        marketSlug: 'btc-above-100k-june-26',
        question: 'Will BTC be above \$100,000 on June 26?',
        resolutionRules: 'Resolves Yes if Binance BTCUSDT close > 100000.',
        resolutionSource: 'https://www.binance.com/en/trade/BTC_USDT',
        asset: CryptoAsset.btc,
        type: ContractType.expiryAbove,
        comparison: ComparisonOperator.greaterThan,
        strike: 100000.0,
        expiryUtc: localExpiry,
      );

      expect(contract.yesTokenId, longYesTokenId);
      expect(contract.noTokenId, longNoTokenId);
      expect(contract.expiryUtc.isUtc, isTrue);
      expect(
        contract.toJson()['expiryUtc'],
        localExpiry.toUtc().toIso8601String(),
      );
    });

    test('requires observationStartUtc for touch contracts', () {
      expect(
        () => CryptoContract(
          marketId: 'mkt-touch',
          conditionId: '0xdef',
          yesTokenId: longYesTokenId,
          noTokenId: longNoTokenId,
          marketSlug: 'btc-touch-120k',
          question: 'Will BTC hit \$120k in June?',
          resolutionRules: 'Touches 120k high.',
          asset: CryptoAsset.btc,
          type: ContractType.touchUp,
          comparison: ComparisonOperator.greaterThanOrEqual,
          strike: 120000.0,
          expiryUtc: DateTime.utc(2026, 6, 30, 23, 59),
        ),
        throwsArgumentError,
      );

      final validTouch = CryptoContract(
        marketId: 'mkt-touch',
        conditionId: '0xdef',
        yesTokenId: longYesTokenId,
        noTokenId: longNoTokenId,
        marketSlug: 'btc-touch-120k',
        question: 'Will BTC hit \$120k in June?',
        resolutionRules: 'Touches 120k high.',
        asset: CryptoAsset.btc,
        type: ContractType.touchUp,
        comparison: ComparisonOperator.greaterThanOrEqual,
        strike: 120000.0,
        observationStartUtc: DateTime(2026, 6, 1),
        expiryUtc: DateTime.utc(2026, 6, 30, 23, 59),
      );
      expect(validTouch.observationStartUtc!.isUtc, isTrue);
    });

    test('rejects invalid strike and empty identifiers', () {
      expect(
        () => CryptoContract(
          marketId: '',
          conditionId: '0xabc',
          yesTokenId: '1',
          noTokenId: '2',
          marketSlug: 'slug',
          question: 'q',
          resolutionRules: 'r',
          asset: CryptoAsset.btc,
          type: ContractType.expiryAbove,
          comparison: ComparisonOperator.greaterThan,
          strike: 100000.0,
          expiryUtc: DateTime.utc(2026, 6, 26),
        ),
        throwsArgumentError,
      );

      for (final badStrike in [0.0, -100.0, double.nan, double.infinity]) {
        expect(
          () => CryptoContract(
            marketId: 'm1',
            conditionId: 'c1',
            yesTokenId: '1',
            noTokenId: '2',
            marketSlug: 'slug',
            question: 'q',
            resolutionRules: 'r',
            asset: CryptoAsset.btc,
            type: ContractType.expiryAbove,
            comparison: ComparisonOperator.greaterThan,
            strike: badStrike,
            expiryUtc: DateTime.utc(2026, 6, 26),
          ),
          throwsArgumentError,
        );
      }
    });
  });

  group('OrderBookLevel and OrderBookSnapshot', () {
    test('rejects invalid prices and sizes', () {
      for (final badPrice in [-0.01, 1.01, double.nan, double.infinity]) {
        expect(
          () => OrderBookLevel(price: badPrice, size: 10.0),
          throwsArgumentError,
        );
      }
      for (final badSize in [0.0, -5.0, double.nan, double.infinity]) {
        expect(
          () => OrderBookLevel(price: 0.5, size: badSize),
          throwsArgumentError,
        );
      }
    });

    test('sorts bids descending, asks ascending, and detects crossed books',
        () {
      final now = DateTime.utc(2026, 6, 1, 12, 0, 0);
      final validBook = OrderBookSnapshot(
        tokenId: '123456789012345678901234567890',
        exchangeTimestampUtc: now,
        receivedAtUtc: now,
        bids: [
          OrderBookLevel(price: 0.40, size: 50),
          OrderBookLevel(price: 0.45, size: 25),
        ],
        asks: [
          OrderBookLevel(price: 0.55, size: 40),
          OrderBookLevel(price: 0.48, size: 30),
        ],
      );

      expect(validBook.bestBid, 0.45);
      expect(validBook.bestAsk, 0.48);
      expect(validBook.isCrossed, isFalse);
      expect(validBook.isValid, isTrue);
      expect(() => validBook.bids.add(OrderBookLevel(price: 0.1, size: 1)),
          throwsUnsupportedError);

      final crossedBook = OrderBookSnapshot(
        tokenId: '123456789012345678901234567890',
        receivedAtUtc: now,
        bids: [OrderBookLevel(price: 0.52, size: 10)],
        asks: [OrderBookLevel(price: 0.50, size: 10)],
      );
      expect(crossedBook.isCrossed, isTrue);
      expect(crossedBook.isValid, isFalse);

      final emptyBook = OrderBookSnapshot(
        tokenId: '123456789012345678901234567890',
        receivedAtUtc: now,
        bids: const [],
        asks: const [],
      );
      expect(emptyBook.bestBid, isNull);
      expect(emptyBook.bestAsk, isNull);
      expect(emptyBook.isCrossed, isFalse);
      expect(emptyBook.isValid, isFalse);
    });
  });

  group('ExpiryDistribution and ProbabilityPoint', () {
    test('rejects invalid probability values', () {
      for (final badProb in [-0.001, 1.001, double.nan, double.infinity]) {
        expect(
          () => ProbabilityPoint(strike: 100000, probabilityAbove: badProb),
          throwsArgumentError,
        );
      }
    });

    test('validates strictly ascending strikes and non-increasing survival',
        () {
      final expiry = DateTime.utc(2026, 6, 26, 8, 0);
      final valid = ExpiryDistribution(
        expiryUtc: expiry,
        discountFactor: 0.995,
        medianStrike: 95000,
        points: [
          ProbabilityPoint(strike: 80000, probabilityAbove: 0.80),
          ProbabilityPoint(strike: 90000, probabilityAbove: 0.60),
          ProbabilityPoint(strike: 100000, probabilityAbove: 0.60),
          ProbabilityPoint(strike: 110000, probabilityAbove: 0.25),
        ],
      );
      expect(valid.points.length, 4);

      // Non-ascending strikes
      expect(
        () => ExpiryDistribution(
          expiryUtc: expiry,
          points: [
            ProbabilityPoint(strike: 90000, probabilityAbove: 0.60),
            ProbabilityPoint(strike: 90000, probabilityAbove: 0.50),
          ],
        ),
        throwsArgumentError,
      );

      // Increasing probabilityAbove beyond tolerance
      expect(
        () => ExpiryDistribution(
          expiryUtc: expiry,
          points: [
            ProbabilityPoint(strike: 80000, probabilityAbove: 0.50),
            ProbabilityPoint(strike: 90000, probabilityAbove: 0.55),
          ],
        ),
        throwsArgumentError,
      );
    });
  });

  group('Deterministic toJson and Clocks', () {
    test('ScanResult.toJson is deterministic and serializes UTC ISO-8601', () {
      final fixedTime = DateTime.utc(2026, 6, 1, 10, 30, 0);
      final clock = FixedClock(fixedTime);
      expect(clock.nowUtc(), fixedTime);
      expect(const SystemClock().nowUtc().isUtc, isTrue);

      final contract = CryptoContract(
        marketId: 'mkt-1',
        conditionId: '0x123',
        yesTokenId: '999999999999999999999999999999',
        noTokenId: '888888888888888888888888888888',
        marketSlug: 'btc-100k',
        question: 'Will BTC be above \$100k?',
        resolutionRules: 'Rules',
        asset: CryptoAsset.btc,
        type: ContractType.expiryAbove,
        comparison: ComparisonOperator.greaterThan,
        strike: 100000,
        expiryUtc: DateTime.utc(2026, 6, 26, 8, 0),
      );

      final estimate = PricingEstimate(
        model: PricingModel.terminalDistribution,
        matchType: MatchType.exact,
        probabilityYes: 0.42,
        terminalProbabilityAbove: 0.42,
        calculatedAtUtc: clock.nowUtc(),
        qualityFlags: {
          QualityFlag.interpolatedExpiry,
          QualityFlag.currencyBasisRisk,
        },
      );

      final row = ScreenerRow(
        contract: contract,
        barrierState: BarrierState.notApplicable,
        pricing: estimate,
        status: SignalStatus.noSignal,
        qualityFlags: {
          QualityFlag.staleDeribitQuotes,
          QualityFlag.ambiguousRules,
        },
        diagnostics: const ['example diagnostic'],
      );

      final scan = ScanResult(
        scannedAtUtc: clock.nowUtc(),
        config: ScanConfig(),
        rows: [row],
        rejectedMarkets: [
          RejectedMarket(
            marketId: 'mkt-bad',
            reason: '5-minute market unsupported',
            qualityFlags: {QualityFlag.ambiguousRules},
          ),
        ],
        diagnostics: const ['scan complete'],
        sourcesUsed: const ['deribit', 'polymarket'],
      );

      final json1 = jsonEncode(scan.toJson());
      final json2 = jsonEncode(scan.toJson());
      expect(json1, json2);
      expect(scan.toJson()['scannedAtUtc'], '2026-06-01T10:30:00.000Z');
      // Quality flags sorted deterministically by name
      expect(
        (scan.toJson()['rows'] as List).first['qualityFlags'],
        ['ambiguousRules', 'staleDeribitQuotes'],
      );
    });
  });

  group('ScanConfig defaults, JSON round-trip, and validation', () {
    test('defaults match Section 8 of V1_SPEC.md', () {
      final config = ScanConfig();
      expect(config.assets, {CryptoAsset.btc, CryptoAsset.eth});
      expect(config.maxContractDte, const Duration(days: 21));
      expect(config.minRemainingDuration, const Duration(minutes: 30));
      expect(config.marketDiscoveryRefresh, const Duration(seconds: 300));
      expect(config.priceRefresh, const Duration(seconds: 30));
      expect(config.maxDeribitQuoteAge, const Duration(seconds: 60));
      expect(config.maxPolymarketQuoteAge, const Duration(seconds: 60));
      expect(config.maxCrossSourceSkew, const Duration(seconds: 30));
      expect(config.maxExpiryBracketWidth, const Duration(hours: 72));
      expect(config.maxExpiryBracketDistance, const Duration(hours: 48));
      expect(config.maxRelativeStrikeSpan, 0.10);
      expect(config.maxSpotBasisDiff, 0.005);
      expect(config.minBufferedGap, 0.05);
      expect(config.terminalUncertaintyBuffer, 0.03);
      expect(config.touchUncertaintyBuffer, 0.08);
      expect(config.interpolatedExpiryExtraBuffer, 0.02);
      expect(config.targetEvaluationShares, 100.0);
      expect(config.maxConcurrentHttpCalls, 4);
      expect(config.requestTimeout, const Duration(seconds: 15));
      expect(config.maxRetries, 2);
    });

    test('fromJson / toJson round-trip and copyWith', () {
      final original = ScanConfig().copyWith(
        assets: {CryptoAsset.btc},
        minBufferedGap: 0.07,
        targetEvaluationShares: 250.0,
        maxRetries: 3,
      );
      final roundTripped = ScanConfig.fromJson(original.toJson());
      expect(roundTripped.toJson(), original.toJson());
    });

    test('rejects invalid configuration values', () {
      expect(() => ScanConfig(assets: const {}), throwsArgumentError);
      expect(
        () => ScanConfig(maxContractDte: Duration.zero),
        throwsArgumentError,
      );
      expect(
        () => ScanConfig(
          maxContractDte: const Duration(hours: 1),
          minRemainingDuration: const Duration(hours: 2),
        ),
        throwsArgumentError,
      );
      expect(
        () => ScanConfig(
          maxExpiryBracketWidth: const Duration(hours: 24),
          maxExpiryBracketDistance: const Duration(hours: 48),
        ),
        throwsArgumentError,
      );
      expect(
        () => ScanConfig(maxRelativeStrikeSpan: 0.0),
        throwsArgumentError,
      );
      expect(
        () => ScanConfig(minBufferedGap: 1.5),
        throwsArgumentError,
      );
      expect(
        () => ScanConfig(targetEvaluationShares: 0.0),
        throwsArgumentError,
      );
      expect(
        () => ScanConfig(maxConcurrentHttpCalls: 0),
        throwsArgumentError,
      );
      expect(
        () => ScanConfig(maxRetries: -1),
        throwsArgumentError,
      );
    });
  });
}
