import 'dart:math' as math;

import '../models.dart';

/// Pure Polymarket taker fee calculator.
///
/// Implements the fee curve from V1_SPEC Section 17 and Polymarket's
/// `crypto_fees_v2` schedule:
/// - For `exponent == 1`: `f(p) = r * p * (1 - p)` per share.
/// - For general `exponent >= 1`: `f(p) = r * (p * (1 - p))^exponent` per share.
/// - Over a sequence of fills: `F = sum(n_i * f(p_i))`.
///
/// Fails closed on missing, unverified, or out-of-range fee schedules.
/// Never invents a fee when a [FeeSchedule] is absent; callers must suppress
/// signals when no [FeeSchedule] is available.
class FeeCalculator {
  const FeeCalculator();

  /// Calculates the total fee for a single fill of [shares] at [price] under
  /// [schedule].
  double calculateFillFee(double shares, double price, FeeSchedule schedule) {
    if (!shares.isFinite || shares < 0.0) {
      throw ArgumentError.value(shares, 'shares', 'must be finite and >= 0');
    }
    if (!price.isFinite || price < 0.0 || price > 1.0) {
      throw ArgumentError.value(
        price,
        'price',
        'must be finite and in [0.0, 1.0]',
      );
    }

    _validateSchedule(schedule);
    if (schedule.isZeroVerified || shares == 0.0) {
      return 0.0;
    }

    final rate = schedule.rate!;
    final exponent = schedule.exponent!;
    final perShare = _feePerShareAtPrice(price, rate, exponent);
    return shares * perShare;
  }

  /// Calculates the total fee across all [fills] under [schedule].
  double calculateFee(List<SimulatedFill> fills, FeeSchedule schedule) {
    _validateSchedule(schedule);
    if (fills.isEmpty || schedule.isZeroVerified) {
      return 0.0;
    }

    final rate = schedule.rate!;
    final exponent = schedule.exponent!;
    var totalFee = 0.0;
    for (final fill in fills) {
      totalFee += fill.shares * _feePerShareAtPrice(fill.price, rate, exponent);
    }
    return totalFee;
  }

  /// Calculates the volume-weighted fee per share across [fills] under
  /// [schedule].
  ///
  /// Returns `0.0` if [fills] is empty (after validating [schedule]).
  double calculateFeePerShare(List<SimulatedFill> fills, FeeSchedule schedule) {
    _validateSchedule(schedule);
    if (fills.isEmpty) {
      return 0.0;
    }
    if (schedule.isZeroVerified) {
      return 0.0;
    }

    var totalShares = 0.0;
    var totalFee = 0.0;
    final rate = schedule.rate!;
    final exponent = schedule.exponent!;
    for (final fill in fills) {
      totalShares += fill.shares;
      totalFee += fill.shares * _feePerShareAtPrice(fill.price, rate, exponent);
    }
    if (totalShares <= 0.0) {
      return 0.0;
    }
    return totalFee / totalShares;
  }

  double _feePerShareAtPrice(double price, double rate, double exponent) {
    final base = price * (1.0 - price);
    if (base <= 0.0 || rate == 0.0) {
      return 0.0;
    }
    if (exponent == 1.0) {
      return rate * base;
    }
    return rate * math.pow(base, exponent).toDouble();
  }

  void _validateSchedule(FeeSchedule schedule) {
    if (schedule.isZeroVerified) {
      if (schedule.feesEnabled) {
        throw ArgumentError(
          'FeeSchedule cannot have both feesEnabled=true and '
          'isZeroVerified=true',
        );
      }
      return;
    }

    if (!schedule.feesEnabled) {
      throw UnsupportedError(
        'FeeSchedule has feesEnabled=false but isZeroVerified=false; '
        'zero fee cannot be assumed without verification',
      );
    }

    final rate = schedule.rate;
    if (rate == null || !rate.isFinite || rate < 0.0 || rate > 1.0) {
      throw ArgumentError.value(
        rate,
        'schedule.rate',
        'must be non-null, finite, and in [0.0, 1.0]',
      );
    }

    final exponent = schedule.exponent;
    if (exponent == null || !exponent.isFinite || exponent < 1.0) {
      throw ArgumentError.value(
        exponent,
        'schedule.exponent',
        'must be non-null, finite, and >= 1',
      );
    }
  }
}
