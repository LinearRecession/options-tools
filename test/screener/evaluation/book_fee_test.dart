import 'package:options_tools/screener/evaluation/fee_calculator.dart';
import 'package:options_tools/screener/evaluation/order_book_evaluator.dart';
import 'package:options_tools/screener/models.dart';
import 'package:test/test.dart';

OrderBookSnapshot _book({
  List<OrderBookLevel> bids = const [],
  List<OrderBookLevel> asks = const [],
  double? minimumOrderSize,
}) {
  return OrderBookSnapshot(
    tokenId: 'token-yes-1',
    receivedAtUtc: DateTime.utc(2026, 5, 1, 12, 0, 0),
    bids: bids,
    asks: asks,
    minimumOrderSize: minimumOrderSize,
  );
}

void main() {
  const evaluator = OrderBookEvaluator();
  const feeCalculator = FeeCalculator();

  group('OrderBookEvaluator', () {
    test(
        'spec fixture: 20 @ 0.30, 30 @ 0.31, 50 @ 0.33 => 100 shares, '
        'gross 31.80, VWAP 0.318', () {
      // Provide asks out of order to confirm ascending walk.
      final book = _book(
        bids: [OrderBookLevel(price: 0.29, size: 100)],
        asks: [
          OrderBookLevel(price: 0.33, size: 50),
          OrderBookLevel(price: 0.30, size: 20),
          OrderBookLevel(price: 0.31, size: 30),
        ],
      );

      final sim = evaluator.simulateBuy(
        book: book,
        side: OutcomeSide.yes,
        targetShares: 100,
      );

      expect(sim.side, OutcomeSide.yes);
      expect(sim.requestedShares, 100);
      expect(sim.filledShares, closeTo(100.0, 1e-12));
      expect(sim.totalGrossCost, closeTo(31.80, 1e-12));
      expect(sim.vwap, closeTo(0.318, 1e-12));
      expect(sim.bestAsk, closeTo(0.30, 1e-12));
      expect(sim.sufficientDepth, isTrue);
      expect(sim.fills, hasLength(3));
      expect(sim.fills[0].price, 0.30);
      expect(sim.fills[0].shares, 20);
      expect(sim.fills[0].notional, closeTo(6.0, 1e-12));
      expect(sim.fills[0].fee, isNull);
      expect(sim.fills[1].price, 0.31);
      expect(sim.fills[1].shares, 30);
      expect(sim.fills[1].notional, closeTo(9.3, 1e-12));
      expect(sim.fills[2].price, 0.33);
      expect(sim.fills[2].shares, 50);
      expect(sim.fills[2].notional, closeTo(16.5, 1e-12));
    });

    test('partial last level fill stops at exact targetShares', () {
      final book = _book(
        asks: [
          OrderBookLevel(price: 0.40, size: 60),
          OrderBookLevel(price: 0.45, size: 200),
        ],
      );

      final sim = evaluator.simulateBuy(
        book: book,
        side: OutcomeSide.no,
        targetShares: 100,
      );

      expect(sim.side, OutcomeSide.no);
      expect(sim.sufficientDepth, isTrue);
      expect(sim.filledShares, closeTo(100.0, 1e-12));
      expect(sim.totalGrossCost, closeTo(60 * 0.40 + 40 * 0.45, 1e-12));
      expect(sim.vwap, closeTo(0.42, 1e-12));
      expect(sim.fills, hasLength(2));
      expect(sim.fills[1].shares, closeTo(40.0, 1e-12));
    });

    test('attaches per-level fees when FeeSchedule is provided', () {
      final book = _book(
        asks: [OrderBookLevel(price: 0.40, size: 150)],
      );
      final schedule = FeeSchedule(
        feeType: 'crypto_fees_v2',
        rate: 0.01,
        exponent: 1,
        feesEnabled: true,
        isZeroVerified: false,
      );

      final sim = evaluator.simulateBuy(
        book: book,
        side: OutcomeSide.yes,
        targetShares: 100,
        feeSchedule: schedule,
      );

      expect(sim.sufficientDepth, isTrue);
      expect(sim.totalGrossCost, closeTo(40.00, 1e-12));
      expect(sim.fills, hasLength(1));
      expect(sim.fills.single.fee, closeTo(0.24, 1e-12));
      expect(
          sim.totalGrossCost! + sim.fills.single.fee!, closeTo(40.24, 1e-12));
    });

    test('insufficient depth returns partial fills with sufficientDepth=false',
        () {
      final book = _book(
        asks: [
          OrderBookLevel(price: 0.30, size: 20),
          OrderBookLevel(price: 0.32, size: 40),
        ],
      );

      final sim = evaluator.simulateBuy(
        book: book,
        side: OutcomeSide.yes,
        targetShares: 100,
      );

      expect(sim.sufficientDepth, isFalse);
      expect(sim.filledShares, closeTo(60.0, 1e-12));
      expect(sim.totalGrossCost, closeTo(20 * 0.30 + 40 * 0.32, 1e-12));
      expect(sim.vwap, closeTo((6.0 + 12.8) / 60.0, 1e-12));
      expect(sim.bestAsk, 0.30);
      expect(sim.fills, hasLength(2));
    });

    test('targetShares below minimumOrderSize marks sufficientDepth=false', () {
      final book = _book(
        asks: [OrderBookLevel(price: 0.50, size: 100)],
        minimumOrderSize: 5.0,
      );

      final belowMin = evaluator.simulateBuy(
        book: book,
        side: OutcomeSide.yes,
        targetShares: 4.0,
      );
      expect(belowMin.filledShares, closeTo(4.0, 1e-12));
      expect(belowMin.sufficientDepth, isFalse);

      final atMin = evaluator.simulateBuy(
        book: book,
        side: OutcomeSide.yes,
        targetShares: 5.0,
      );
      expect(atMin.sufficientDepth, isTrue);
    });

    test('crossed book is rejected safely', () {
      final book = _book(
        bids: [OrderBookLevel(price: 0.52, size: 100)],
        asks: [OrderBookLevel(price: 0.50, size: 100)],
      );
      expect(book.isCrossed, isTrue);
      expect(book.isValid, isFalse);

      final sim = evaluator.simulateBuy(
        book: book,
        side: OutcomeSide.yes,
        targetShares: 100,
      );

      expect(sim.sufficientDepth, isFalse);
      expect(sim.filledShares, 0.0);
      expect(sim.totalGrossCost, isNull);
      expect(sim.vwap, isNull);
      expect(sim.bestAsk, isNull);
      expect(sim.fills, isEmpty);
    });

    test('empty book and bids-only book are rejected safely', () {
      final emptyBook = _book();
      final emptySim = evaluator.simulateBuy(
        book: emptyBook,
        side: OutcomeSide.yes,
        targetShares: 100,
      );
      expect(emptySim.sufficientDepth, isFalse);
      expect(emptySim.filledShares, 0.0);
      expect(emptySim.totalGrossCost, isNull);
      expect(emptySim.vwap, isNull);
      expect(emptySim.bestAsk, isNull);
      expect(emptySim.fills, isEmpty);

      final bidsOnlyBook = _book(
        bids: [OrderBookLevel(price: 0.45, size: 200)],
      );
      final bidsOnlySim = evaluator.simulateBuy(
        book: bidsOnlyBook,
        side: OutcomeSide.no,
        targetShares: 100,
      );
      expect(bidsOnlySim.sufficientDepth, isFalse);
      expect(bidsOnlySim.filledShares, 0.0);
      expect(bidsOnlySim.totalGrossCost, isNull);
      expect(bidsOnlySim.vwap, isNull);
      expect(bidsOnlySim.bestAsk, isNull);
      expect(bidsOnlySim.fills, isEmpty);
    });

    test('invalid targetShares throws ArgumentError', () {
      final book = _book(asks: [OrderBookLevel(price: 0.50, size: 100)]);

      for (final bad in [0.0, -10.0, double.nan, double.infinity]) {
        expect(
          () => evaluator.simulateBuy(
            book: book,
            side: OutcomeSide.yes,
            targetShares: bad,
          ),
          throwsArgumentError,
        );
      }
    });
  });

  group('FeeCalculator', () {
    final cryptoV2 = FeeSchedule(
      feeType: 'crypto_fees_v2',
      rate: 0.01,
      exponent: 1,
      feesEnabled: true,
      isZeroVerified: false,
    );

    test(
        'spec fee fixture: 100 shares @ 0.40, r=0.01, exponent=1 => '
        'gross 40.00, fee 0.24, total 40.24', () {
      final fill = SimulatedFill(price: 0.40, shares: 100, notional: 40.00);

      final fillFee = feeCalculator.calculateFillFee(100, 0.40, cryptoV2);
      final totalFee = feeCalculator.calculateFee([fill], cryptoV2);
      final feePerShare = feeCalculator.calculateFeePerShare([fill], cryptoV2);

      expect(fillFee, closeTo(0.24, 1e-12));
      expect(totalFee, closeTo(0.24, 1e-12));
      expect(feePerShare, closeTo(0.0024, 1e-12));
      expect(fill.notional + totalFee, closeTo(40.24, 1e-12));
    });

    test(
        'spec discrepancy fee fixture: 100 shares @ 0.30, r=0.01 => '
        'fee/share 0.0021, total fee 0.21', () {
      final fill = SimulatedFill(price: 0.30, shares: 100, notional: 30.00);

      final totalFee = feeCalculator.calculateFee([fill], cryptoV2);
      final feePerShare = feeCalculator.calculateFeePerShare([fill], cryptoV2);

      expect(feePerShare, closeTo(0.0021, 1e-12));
      expect(totalFee, closeTo(0.21, 1e-12));
    });

    test('general exponent >= 1 computes r * (p * (1 - p))^exponent', () {
      final exp2 = FeeSchedule(
        feeType: 'custom_quadratic',
        rate: 0.25,
        exponent: 2,
        feesEnabled: true,
        isZeroVerified: false,
      );

      // At p = 0.50: p*(1-p) = 0.25; 0.25^2 = 0.0625; r * 0.0625 = 0.015625
      final fee = feeCalculator.calculateFillFee(100, 0.50, exp2);
      expect(fee, closeTo(1.5625, 1e-12));
    });

    test('multi-level fills compute volume-weighted fee per share', () {
      final fills = [
        SimulatedFill(price: 0.30, shares: 50, notional: 15.0),
        SimulatedFill(price: 0.40, shares: 50, notional: 20.0),
      ];

      // 50 * 0.0021 + 50 * 0.0024 = 0.105 + 0.12 = 0.225
      expect(
          feeCalculator.calculateFee(fills, cryptoV2), closeTo(0.225, 1e-12));
      expect(
        feeCalculator.calculateFeePerShare(fills, cryptoV2),
        closeTo(0.00225, 1e-12),
      );
    });

    test('zero-verified schedule returns 0.0', () {
      final zeroVerified = FeeSchedule(
        feesEnabled: false,
        isZeroVerified: true,
      );
      final fill = SimulatedFill(price: 0.50, shares: 100, notional: 50.0);

      expect(feeCalculator.calculateFillFee(100, 0.50, zeroVerified), 0.0);
      expect(feeCalculator.calculateFee([fill], zeroVerified), 0.0);
      expect(feeCalculator.calculateFeePerShare([fill], zeroVerified), 0.0);
    });

    test('unverified zero or contradictory schedule throws', () {
      final unverifiedZero = FeeSchedule(
        feesEnabled: false,
        isZeroVerified: false,
      );
      expect(
        () => feeCalculator.calculateFillFee(100, 0.50, unverifiedZero),
        throwsUnsupportedError,
      );

      final contradictory = FeeSchedule(
        rate: 0.01,
        exponent: 1,
        feesEnabled: true,
        isZeroVerified: true,
      );
      expect(
        () => feeCalculator.calculateFillFee(100, 0.50, contradictory),
        throwsArgumentError,
      );
    });

    test('invalid, missing, or negative rate / unsupported exponent throws',
        () {
      // Negative rate rejected by FeeSchedule model constructor.
      expect(
        () => FeeSchedule(
          rate: -0.01,
          exponent: 1,
          feesEnabled: true,
          isZeroVerified: false,
        ),
        throwsArgumentError,
      );

      // Rate > 1.0 rejected by FeeCalculator.
      final rateTooHigh = FeeSchedule(
        rate: 1.5,
        exponent: 1,
        feesEnabled: true,
        isZeroVerified: false,
      );
      expect(
        () => feeCalculator.calculateFillFee(100, 0.50, rateTooHigh),
        throwsArgumentError,
      );

      // Missing rate rejected.
      final missingRate = FeeSchedule(
        exponent: 1,
        feesEnabled: true,
        isZeroVerified: false,
      );
      expect(
        () => feeCalculator.calculateFillFee(100, 0.50, missingRate),
        throwsArgumentError,
      );

      // Missing or < 1 exponent rejected.
      final missingExponent = FeeSchedule(
        rate: 0.01,
        feesEnabled: true,
        isZeroVerified: false,
      );
      expect(
        () => feeCalculator.calculateFillFee(100, 0.50, missingExponent),
        throwsArgumentError,
      );

      final subOneExponent = FeeSchedule(
        rate: 0.01,
        exponent: 0.5,
        feesEnabled: true,
        isZeroVerified: false,
      );
      expect(
        () => feeCalculator.calculateFillFee(100, 0.50, subOneExponent),
        throwsArgumentError,
      );
    });
  });
}
