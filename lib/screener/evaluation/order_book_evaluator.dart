import '../models.dart';
import 'fee_calculator.dart';

/// Pure order-book execution simulator for Polymarket CLOB snapshots.
///
/// Walks the ask side of a single outcome token's order book in ascending
/// price order to simulate a market buy of a target share count. Never uses
/// midpoint as an executable purchase price and never derives NO asks from
/// YES asks.
class OrderBookEvaluator {
  static const double _fillStopTolerance = 1e-12;
  static const double _depthTolerance = 1e-9;

  final FeeCalculator _feeCalculator;

  const OrderBookEvaluator({
    FeeCalculator feeCalculator = const FeeCalculator(),
  }) : _feeCalculator = feeCalculator;

  /// Simulates buying [targetShares] of [side] by crossing [book]'s asks.
  ///
  /// - Throws [ArgumentError] if [targetShares] is not finite and `> 0`.
  /// - Returns an empty simulation with `sufficientDepth: false` and
  ///   `filledShares: 0.0` if [book] is invalid, crossed, or has no asks.
  /// - Sets per-fill `fee` using [FeeCalculator] when [feeSchedule] is
  ///   provided, or leaves `fee` as `null` when [feeSchedule] is omitted
  ///   (never inventing a zero fee for an unverified/missing schedule).
  /// - Marks `sufficientDepth` as `true` only when:
  ///   1. `filledShares >= targetShares - 1e-9`, AND
  ///   2. `book.minimumOrderSize == null` or
  ///      `targetShares >= book.minimumOrderSize! - 1e-9`.
  OrderBookSimulation simulateBuy({
    required OrderBookSnapshot book,
    required OutcomeSide side,
    required double targetShares,
    FeeSchedule? feeSchedule,
  }) {
    if (!targetShares.isFinite || targetShares <= 0.0) {
      throw ArgumentError.value(
        targetShares,
        'targetShares',
        'must be finite and > 0',
      );
    }

    if (!book.isValid || book.isCrossed || book.asks.isEmpty) {
      return OrderBookSimulation(
        side: side,
        requestedShares: targetShares,
        filledShares: 0.0,
        totalGrossCost: null,
        vwap: null,
        bestAsk: null,
        fills: const [],
        sufficientDepth: false,
      );
    }

    var remaining = targetShares;
    var filledShares = 0.0;
    var totalGrossCost = 0.0;
    final fills = <SimulatedFill>[];

    // OrderBookSnapshot guarantees asks are sorted ascending by price.
    for (final level in book.asks) {
      if (remaining <= _fillStopTolerance) {
        break;
      }

      final take = remaining < level.size ? remaining : level.size;
      final notional = take * level.price;
      final fee = feeSchedule == null
          ? null
          : _feeCalculator.calculateFillFee(take, level.price, feeSchedule);

      fills.add(
        SimulatedFill(
          price: level.price,
          shares: take,
          notional: notional,
          fee: fee,
        ),
      );

      filledShares += take;
      totalGrossCost += notional;
      remaining -= take;
    }

    final vwap = filledShares > 0.0
        ? (totalGrossCost / filledShares).clamp(0.0, 1.0).toDouble()
        : null;

    final meetsMinimumOrderSize = book.minimumOrderSize == null ||
        targetShares >= book.minimumOrderSize! - _depthTolerance;

    final sufficientDepth =
        filledShares >= targetShares - _depthTolerance && meetsMinimumOrderSize;

    return OrderBookSimulation(
      side: side,
      requestedShares: targetShares,
      filledShares: filledShares,
      totalGrossCost: filledShares > 0.0 ? totalGrossCost : null,
      vwap: vwap,
      bestAsk: book.bestAsk,
      fills: fills,
      sufficientDepth: sufficientDepth,
    );
  }
}
