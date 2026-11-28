import 'package:options_tools/screener/config.dart';
import 'package:options_tools/screener/evaluation/discrepancy_calculator.dart';
import 'package:options_tools/screener/evaluation/quality_validator.dart';
import 'package:options_tools/screener/models.dart';
import 'package:test/test.dart';

final DateTime _asOf = DateTime.utc(2026, 5, 1, 12, 0, 0);
final DateTime _expiry = DateTime.utc(2026, 5, 8, 8, 0, 0);
final DateTime _obsStart = DateTime.utc(2026, 5, 1, 0, 0, 0);

CryptoContract _contract({
  ContractType type = ContractType.touchUp,
  double strike = 100000.0,
  String? resolutionSymbol = 'BTCUSDT',
  String? resolutionSource = 'Binance BTCUSDT',
  bool acceptingOrders = true,
}) {
  return CryptoContract(
    marketId: 'mkt-1',
    conditionId: 'cond-1',
    yesTokenId: 'tok-yes-1',
    noTokenId: 'tok-no-1',
    marketSlug: 'btc-touch-100k',
    question: 'Will BTC reach 100k?',
    resolutionRules: 'Resolves Yes if Binance BTCUSDT touches 100,000.',
    resolutionSource: resolutionSource,
    asset: CryptoAsset.btc,
    type: type,
    comparison:
        type == ContractType.touchDown || type == ContractType.expiryBelow
            ? ComparisonOperator.lessThanOrEqual
            : ComparisonOperator.greaterThanOrEqual,
    strike: strike,
    observationStartUtc: type.isTouch ? _obsStart : null,
    expiryUtc: _expiry,
    resolutionSymbol: resolutionSymbol,
    acceptingOrders: acceptingOrders,
  );
}

ProbabilitySurface _surface({
  DateTime? observedAtUtc,
  double spotPrice = 90000.0,
  String settlementCurrency = 'USDC',
}) {
  return ProbabilitySurface(
    asset: CryptoAsset.btc,
    observedAtUtc: observedAtUtc ?? _asOf.subtract(const Duration(seconds: 5)),
    spotPrice: spotPrice,
    quoteCurrency: 'USD',
    settlementCurrency: settlementCurrency,
    distributions: [
      ExpiryDistribution(
        expiryUtc: _expiry,
        points: [
          ProbabilityPoint(strike: 80000, probabilityAbove: 0.80),
          ProbabilityPoint(strike: 90000, probabilityAbove: 0.50),
          ProbabilityPoint(strike: 100000, probabilityAbove: 0.23),
        ],
      ),
    ],
  );
}

OrderBookSnapshot _book({
  required String tokenId,
  DateTime? exchangeTimestampUtc,
  DateTime? receivedAtUtc,
  List<OrderBookLevel> bids = const [],
  List<OrderBookLevel> asks = const [],
}) {
  return OrderBookSnapshot(
    tokenId: tokenId,
    exchangeTimestampUtc:
        exchangeTimestampUtc ?? _asOf.subtract(const Duration(seconds: 4)),
    receivedAtUtc: receivedAtUtc ?? _asOf.subtract(const Duration(seconds: 3)),
    bids: bids,
    asks: asks,
  );
}

FeeSchedule _cryptoFeeSchedule({double rate = 0.01, double exponent = 1.0}) {
  return FeeSchedule(
    feeType: 'crypto_fees_v2',
    rate: rate,
    exponent: exponent,
    feesEnabled: true,
    isZeroVerified: false,
  );
}

PricingEstimate _touchPricing({
  double probabilityYes = 0.46,
  MatchType matchType = MatchType.exact,
  Set<QualityFlag> flags = const {QualityFlag.heuristicTouchModel},
}) {
  return PricingEstimate(
    model: PricingModel.directionalReflectionHeuristic,
    matchType: matchType,
    probabilityYes: probabilityYes,
    terminalProbabilityAbove: probabilityYes / 2.0,
    calculatedAtUtc: _asOf,
    qualityFlags: flags,
  );
}

void main() {
  final config = ScanConfig();
  const validator = QualityValidator();
  const calculator = DiscrepancyCalculator();

  group('QualityValidator.allowsSignal policy (V1_SPEC Section 19)', () {
    test('permits empty set and allowed research-only flags', () {
      expect(validator.allowsSignal(const {}), isTrue);
      expect(
        validator.allowsSignal(const {QualityFlag.heuristicTouchModel}),
        isTrue,
      );
      expect(
        validator.allowsSignal(const {QualityFlag.interpolatedExpiry}),
        isTrue,
      );
      expect(
        validator.allowsSignal(const {QualityFlag.settlementMismatch}),
        isTrue,
      );
      expect(
        validator.allowsSignal(const {
          QualityFlag.heuristicTouchModel,
          QualityFlag.interpolatedExpiry,
          QualityFlag.settlementMismatch,
        }),
        isTrue,
      );
    });

    test('suppresses signal for every non-allowed QualityFlag', () {
      for (final flag in QualityFlag.values) {
        final expectedAllowed =
            QualityValidator.signalAllowedFlags.contains(flag);
        expect(
          validator.allowsSignal({flag}),
          expectedAllowed,
          reason: 'Flag ${flag.name} should have allowsSignal=$expectedAllowed',
        );
      }
    });
  });

  group('DiscrepancyCalculator', () {
    test(
        'spec fixture: touch q=0.46, YES VWAP=0.30, r=0.01 => fee/share 0.0021, '
        'gross 0.16, net 0.1579, touch buffer 0.08, buffered 0.0779 => researchSignal',
        () {
      final row = calculator.evaluate(
        contract: _contract(type: ContractType.touchUp),
        barrierState: BarrierState.untouched,
        asOfUtc: _asOf,
        config: config,
        pricing: _touchPricing(probabilityYes: 0.46),
        surface: _surface(spotPrice: 90000.0, settlementCurrency: 'USDC'),
        yesOrderBook: _book(
          tokenId: 'tok-yes-1',
          bids: [OrderBookLevel(price: 0.29, size: 100)],
          asks: [OrderBookLevel(price: 0.30, size: 150)],
        ),
        noOrderBook: _book(
          tokenId: 'tok-no-1',
          bids: [OrderBookLevel(price: 0.69, size: 100)],
          asks: [OrderBookLevel(price: 0.72, size: 150)],
        ),
        feeSchedule: _cryptoFeeSchedule(rate: 0.01, exponent: 1.0),
        resolutionSpotPrice: 90100.0, // ~0.111% diff (< 0.5%)
      );

      expect(row.status, SignalStatus.researchSignal);
      expect(row.qualityFlags, contains(QualityFlag.heuristicTouchModel));
      expect(row.qualityFlags, contains(QualityFlag.settlementMismatch));
      expect(row.qualityFlags, isNot(contains(QualityFlag.currencyBasisRisk)));

      final yes = row.yes!;
      expect(yes.modelProbability, closeTo(0.46, 1e-12));
      expect(yes.bestAsk, closeTo(0.30, 1e-12));
      expect(yes.executableAveragePrice, closeTo(0.30, 1e-12));
      expect(yes.evaluatedShares, closeTo(100.0, 1e-12));
      expect(yes.feePerShare, closeTo(0.0021, 1e-12));
      expect(yes.totalCostPerShare, closeTo(0.3021, 1e-12));
      expect(yes.grossGap, closeTo(0.16, 1e-12));
      expect(yes.netGap, closeTo(0.1579, 1e-12));
      expect(yes.uncertaintyBuffer, closeTo(0.08, 1e-12));
      expect(yes.bufferedGap, closeTo(0.0779, 1e-12));
      expect(
        yes.modelImpliedReturn,
        closeTo(0.1579 / 0.3021, 1e-12),
      );

      // NO side evaluated independently: modelNo = 0.54, VWAP = 0.72.
      final no = row.no!;
      expect(no.modelProbability, closeTo(0.54, 1e-12));
      expect(no.executableAveragePrice, closeTo(0.72, 1e-12));
      expect(no.grossGap, closeTo(-0.18, 1e-12));
      expect(no.bufferedGap!, lessThan(0.0));
    });

    test(
        'interpolated expiry adds +0.02 buffer => bufferedGap 0.0579 => '
        'still researchSignal', () {
      final row = calculator.evaluate(
        contract: _contract(type: ContractType.touchUp),
        barrierState: BarrierState.untouched,
        asOfUtc: _asOf,
        config: config,
        pricing: _touchPricing(
          probabilityYes: 0.46,
          matchType: MatchType.interpolated,
          flags: const {
            QualityFlag.heuristicTouchModel,
            QualityFlag.interpolatedExpiry,
          },
        ),
        surface: _surface(),
        yesOrderBook: _book(
          tokenId: 'tok-yes-1',
          asks: [OrderBookLevel(price: 0.30, size: 150)],
        ),
        noOrderBook: _book(
          tokenId: 'tok-no-1',
          asks: [OrderBookLevel(price: 0.72, size: 150)],
        ),
        feeSchedule: _cryptoFeeSchedule(),
        resolutionSpotPrice: 90000.0,
      );

      expect(row.status, SignalStatus.researchSignal);
      expect(row.qualityFlags, contains(QualityFlag.interpolatedExpiry));
      expect(row.yes!.uncertaintyBuffer, closeTo(0.10, 1e-12));
      expect(row.yes!.bufferedGap, closeTo(0.0579, 1e-12));
    });

    test('stale Deribit quote suppresses signal with SignalStatus.stale', () {
      final row = calculator.evaluate(
        contract: _contract(),
        barrierState: BarrierState.untouched,
        asOfUtc: _asOf,
        config: config,
        pricing: _touchPricing(probabilityYes: 0.46),
        surface: _surface(
          observedAtUtc: _asOf.subtract(const Duration(seconds: 61)),
        ),
        yesOrderBook: _book(
          tokenId: 'tok-yes-1',
          asks: [OrderBookLevel(price: 0.30, size: 150)],
        ),
        feeSchedule: _cryptoFeeSchedule(),
        resolutionSpotPrice: 90000.0,
      );

      expect(row.status, SignalStatus.stale);
      expect(row.qualityFlags, contains(QualityFlag.staleDeribitQuotes));
    });

    test('stale Polymarket quote suppresses signal with SignalStatus.stale',
        () {
      final row = calculator.evaluate(
        contract: _contract(),
        barrierState: BarrierState.untouched,
        asOfUtc: _asOf,
        config: config,
        pricing: _touchPricing(probabilityYes: 0.46),
        surface: _surface(),
        yesOrderBook: _book(
          tokenId: 'tok-yes-1',
          exchangeTimestampUtc: _asOf.subtract(const Duration(seconds: 65)),
          asks: [OrderBookLevel(price: 0.30, size: 150)],
        ),
        feeSchedule: _cryptoFeeSchedule(),
        resolutionSpotPrice: 90000.0,
      );

      expect(row.status, SignalStatus.stale);
      expect(row.qualityFlags, contains(QualityFlag.stalePolymarketQuotes));
    });

    test('excessive cross-source timestamp skew suppresses signal as stale',
        () {
      // Both quotes are fresh (<= 60s), but 35s apart (> 30s max skew).
      final row = calculator.evaluate(
        contract: _contract(),
        barrierState: BarrierState.untouched,
        asOfUtc: _asOf,
        config: config,
        pricing: _touchPricing(probabilityYes: 0.46),
        surface: _surface(
          observedAtUtc: _asOf.subtract(const Duration(seconds: 40)),
        ),
        yesOrderBook: _book(
          tokenId: 'tok-yes-1',
          exchangeTimestampUtc: _asOf.subtract(const Duration(seconds: 5)),
          asks: [OrderBookLevel(price: 0.30, size: 150)],
        ),
        feeSchedule: _cryptoFeeSchedule(),
        resolutionSpotPrice: 90000.0,
      );

      expect(row.status, SignalStatus.stale);
      expect(row.qualityFlags, contains(QualityFlag.excessiveTimestampSkew));
      expect(row.qualityFlags, isNot(contains(QualityFlag.staleDeribitQuotes)));
      expect(
        row.qualityFlags,
        isNot(contains(QualityFlag.stalePolymarketQuotes)),
      );
    });

    test('missing fee schedule suppresses signal with missingFeeSchedule flag',
        () {
      final row = calculator.evaluate(
        contract: _contract(),
        barrierState: BarrierState.untouched,
        asOfUtc: _asOf,
        config: config,
        pricing: _touchPricing(probabilityYes: 0.46),
        surface: _surface(),
        yesOrderBook: _book(
          tokenId: 'tok-yes-1',
          asks: [OrderBookLevel(price: 0.30, size: 150)],
        ),
        feeSchedule: null,
        resolutionSpotPrice: 90000.0,
      );

      expect(row.status, SignalStatus.noSignal);
      expect(row.qualityFlags, contains(QualityFlag.missingFeeSchedule));
      expect(row.yes!.feePerShare, isNull);
      expect(row.yes!.netGap, isNull);
      expect(row.yes!.bufferedGap, isNull);
    });

    test(
        'excessive spot basis (>0.5%) suppresses signal with currencyBasisRisk',
        () {
      // |90600 - 90000| / 90600 = 0.0066225 > 0.005 (0.5%)
      final row = calculator.evaluate(
        contract: _contract(),
        barrierState: BarrierState.untouched,
        asOfUtc: _asOf,
        config: config,
        pricing: _touchPricing(probabilityYes: 0.46),
        surface: _surface(spotPrice: 90000.0, settlementCurrency: 'USDC'),
        yesOrderBook: _book(
          tokenId: 'tok-yes-1',
          asks: [OrderBookLevel(price: 0.30, size: 150)],
        ),
        feeSchedule: _cryptoFeeSchedule(),
        resolutionSpotPrice: 90600.0,
      );

      expect(row.status, SignalStatus.noSignal);
      expect(row.qualityFlags, contains(QualityFlag.currencyBasisRisk));
      expect(row.qualityFlags, contains(QualityFlag.settlementMismatch));
      expect(row.yes!.bufferedGap, closeTo(0.0779, 1e-12));
    });

    test('settlementMismatch alone does NOT suppress researchSignal', () {
      final row = calculator.evaluate(
        contract: _contract(
          type: ContractType.expiryAbove,
          resolutionSymbol: 'BTCUSDT',
        ),
        barrierState: BarrierState.notApplicable,
        asOfUtc: _asOf,
        config: config,
        pricing: PricingEstimate(
          model: PricingModel.terminalDistribution,
          matchType: MatchType.exact,
          probabilityYes: 0.45,
          terminalProbabilityAbove: 0.45,
          calculatedAtUtc: _asOf,
        ),
        surface: _surface(spotPrice: 90000.0, settlementCurrency: 'USDC'),
        yesOrderBook: _book(
          tokenId: 'tok-yes-1',
          asks: [OrderBookLevel(price: 0.30, size: 150)],
        ),
        feeSchedule: _cryptoFeeSchedule(),
        resolutionSpotPrice: 90100.0, // ~0.11% (< 0.5%)
      );

      expect(row.qualityFlags, contains(QualityFlag.settlementMismatch));
      expect(row.qualityFlags, isNot(contains(QualityFlag.currencyBasisRisk)));
      expect(row.status, SignalStatus.researchSignal);
      // Terminal buffer = 0.03: netGap = 0.45 - 0.3021 = 0.1479;
      // bufferedGap = 0.1179.
      expect(row.yes!.uncertaintyBuffer, closeTo(0.03, 1e-12));
      expect(row.yes!.bufferedGap, closeTo(0.1179, 1e-12));
    });

    test(
        'independent YES/NO evaluation: YES fails depth while NO succeeds and '
        'signals cleanly', () {
      // modelYes = 0.25 => modelNo = 0.75.
      // YES book has only 40 shares (< 100 target) => insufficientLiquidity.
      // NO book has 200 shares @ 0.60 => fee/share = 0.01 * 0.60 * 0.40 = 0.0024,
      // totalCost = 0.6024, netGap = 0.1476, terminal buffer = 0.03,
      // bufferedGap = 0.1176 >= 0.05 => researchSignal on NO side!
      final row = calculator.evaluate(
        contract: _contract(type: ContractType.expiryAbove),
        barrierState: BarrierState.notApplicable,
        asOfUtc: _asOf,
        config: config,
        pricing: PricingEstimate(
          model: PricingModel.terminalDistribution,
          matchType: MatchType.exact,
          probabilityYes: 0.25,
          terminalProbabilityAbove: 0.25,
          calculatedAtUtc: _asOf,
        ),
        surface: _surface(spotPrice: 90000.0, settlementCurrency: 'USDC'),
        yesOrderBook: _book(
          tokenId: 'tok-yes-1',
          asks: [OrderBookLevel(price: 0.20, size: 40)],
        ),
        noOrderBook: _book(
          tokenId: 'tok-no-1',
          asks: [OrderBookLevel(price: 0.60, size: 200)],
        ),
        feeSchedule: _cryptoFeeSchedule(),
        resolutionSpotPrice: 90000.0,
      );

      expect(row.status, SignalStatus.researchSignal);
      expect(row.qualityFlags, contains(QualityFlag.insufficientLiquidity));
      expect(row.yes!.evaluatedShares, closeTo(40.0, 1e-12));
      expect(row.yes!.bufferedGap, isNull);

      final no = row.no!;
      expect(no.modelProbability, closeTo(0.75, 1e-12));
      expect(no.executableAveragePrice, closeTo(0.60, 1e-12));
      expect(no.feePerShare, closeTo(0.0024, 1e-12));
      expect(no.totalCostPerShare, closeTo(0.6024, 1e-12));
      expect(no.grossGap, closeTo(0.15, 1e-12));
      expect(no.netGap, closeTo(0.1476, 1e-12));
      expect(no.bufferedGap, closeTo(0.1176, 1e-12));
    });

    test('already-hit barrier returns SignalStatus.alreadyResolved', () {
      final row = calculator.evaluate(
        contract: _contract(type: ContractType.touchUp),
        barrierState: BarrierState.alreadyHit,
        asOfUtc: _asOf,
        config: config,
        pricing: null,
        surface: _surface(),
        yesOrderBook: _book(
          tokenId: 'tok-yes-1',
          asks: [OrderBookLevel(price: 0.99, size: 200)],
        ),
        feeSchedule: _cryptoFeeSchedule(),
      );

      expect(row.status, SignalStatus.alreadyResolved);
      expect(row.barrierState, BarrierState.alreadyHit);
    });

    test('unknown barrier state or missing pricing returns insufficientData',
        () {
      final unknownBarrierRow = calculator.evaluate(
        contract: _contract(type: ContractType.touchUp),
        barrierState: BarrierState.unknown,
        asOfUtc: _asOf,
        config: config,
        pricing: _touchPricing(probabilityYes: 0.46),
        surface: _surface(),
        yesOrderBook: _book(
          tokenId: 'tok-yes-1',
          asks: [OrderBookLevel(price: 0.30, size: 150)],
        ),
        feeSchedule: _cryptoFeeSchedule(),
      );

      expect(unknownBarrierRow.status, SignalStatus.insufficientData);
      expect(
        unknownBarrierRow.qualityFlags,
        contains(QualityFlag.incompletePriceHistory),
      );

      final missingPricingRow = calculator.evaluate(
        contract: _contract(type: ContractType.expiryAbove),
        barrierState: BarrierState.notApplicable,
        asOfUtc: _asOf,
        config: config,
        pricing: null,
        surface: _surface(),
        yesOrderBook: _book(
          tokenId: 'tok-yes-1',
          asks: [OrderBookLevel(price: 0.30, size: 150)],
        ),
        feeSchedule: _cryptoFeeSchedule(),
      );

      expect(missingPricingRow.status, SignalStatus.insufficientData);
    });

    test('contract not accepting orders suppresses researchSignal', () {
      final row = calculator.evaluate(
        contract: _contract(acceptingOrders: false),
        barrierState: BarrierState.untouched,
        asOfUtc: _asOf,
        config: config,
        pricing: _touchPricing(probabilityYes: 0.46),
        surface: _surface(),
        yesOrderBook: _book(
          tokenId: 'tok-yes-1',
          asks: [OrderBookLevel(price: 0.30, size: 150)],
        ),
        feeSchedule: _cryptoFeeSchedule(),
        resolutionSpotPrice: 90000.0,
      );

      expect(row.status, SignalStatus.noSignal);
      expect(row.yes!.bufferedGap, closeTo(0.0779, 1e-12));
    });

    test('crossed order book sets invalidOrderBook and suppresses that side',
        () {
      final row = calculator.evaluate(
        contract: _contract(type: ContractType.expiryAbove),
        barrierState: BarrierState.notApplicable,
        asOfUtc: _asOf,
        config: config,
        pricing: PricingEstimate(
          model: PricingModel.terminalDistribution,
          matchType: MatchType.exact,
          probabilityYes: 0.60,
          terminalProbabilityAbove: 0.60,
          calculatedAtUtc: _asOf,
        ),
        surface: _surface(),
        yesOrderBook: _book(
          tokenId: 'tok-yes-1',
          bids: [OrderBookLevel(price: 0.45, size: 100)],
          asks: [OrderBookLevel(price: 0.40, size: 150)],
        ),
        feeSchedule: _cryptoFeeSchedule(),
        resolutionSpotPrice: 90000.0,
      );

      expect(row.status, SignalStatus.noSignal);
      expect(row.yes, isNull);
      expect(row.qualityFlags, contains(QualityFlag.invalidOrderBook));
    });

    test(
        'missing resolutionSpotPrice fails closed on terminal contracts '
        'and never emits researchSignal', () {
      final row = calculator.evaluate(
        contract: _contract(type: ContractType.expiryAbove),
        barrierState: BarrierState.notApplicable,
        asOfUtc: _asOf,
        config: config,
        pricing: PricingEstimate(
          model: PricingModel.terminalDistribution,
          matchType: MatchType.exact,
          probabilityYes: 0.60,
          terminalProbabilityAbove: 0.60,
          calculatedAtUtc: _asOf,
        ),
        surface: _surface(),
        yesOrderBook: _book(
          tokenId: 'tok-yes-1',
          asks: [OrderBookLevel(price: 0.30, size: 150)],
        ),
        feeSchedule: _cryptoFeeSchedule(),
        resolutionSpotPrice: null,
      );

      expect(row.status, isNot(SignalStatus.researchSignal));
      expect(row.spotPrice, isNull);
      expect(row.qualityFlags, contains(QualityFlag.incompletePriceHistory));
    });
  });
}
