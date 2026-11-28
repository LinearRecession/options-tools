import '../config.dart';
import '../models.dart';

/// Structured output of [QualityValidator.validate].
///
/// Distinguishes row-level [sharedFlags] from side-specific [yesFlags] and
/// [noFlags] so YES and NO outcomes can be gated independently when an order
/// book or liquidity issue affects only one side.
class QualityValidationResult {
  final Set<QualityFlag> sharedFlags;
  final Set<QualityFlag> yesFlags;
  final Set<QualityFlag> noFlags;
  final Set<QualityFlag> allFlags;
  final List<String> diagnostics;
  final double? spotBasisDiff;

  QualityValidationResult({
    Set<QualityFlag> sharedFlags = const {},
    Set<QualityFlag> yesFlags = const {},
    Set<QualityFlag> noFlags = const {},
    List<String> diagnostics = const [],
    this.spotBasisDiff,
  })  : sharedFlags = Set<QualityFlag>.unmodifiable(sharedFlags),
        yesFlags = Set<QualityFlag>.unmodifiable(yesFlags),
        noFlags = Set<QualityFlag>.unmodifiable(noFlags),
        allFlags = Set<QualityFlag>.unmodifiable({
          ...sharedFlags,
          ...yesFlags,
          ...noFlags,
        }),
        diagnostics = List<String>.unmodifiable(diagnostics);

  /// Returns the effective flags governing a specific outcome [side].
  Set<QualityFlag> flagsForSide(OutcomeSide side) => switch (side) {
        OutcomeSide.yes => Set<QualityFlag>.unmodifiable({
            ...sharedFlags,
            ...yesFlags,
          }),
        OutcomeSide.no => Set<QualityFlag>.unmodifiable({
            ...sharedFlags,
            ...noFlags,
          }),
      };
}

/// Pure data-quality and signal-suppression validator (V1_SPEC Section 19).
///
/// Evaluates quote freshness, cross-source timestamp skew, spot basis
/// divergence, settlement currency mismatch, fee schedule validity, order book
/// integrity, depth sufficiency, barrier completeness, and pricing quality
/// flags without performing I/O or reading the system clock.
class QualityValidator {
  /// Flags that are informational/research-only and do NOT suppress
  /// [SignalStatus.researchSignal] when their configured uncertainty buffers
  /// are applied (V1_SPEC Section 19).
  static const Set<QualityFlag> signalAllowedFlags = {
    QualityFlag.heuristicTouchModel,
    QualityFlag.interpolatedExpiry,
    QualityFlag.settlementMismatch,
  };

  /// Flags indicating stale or overly skewed market data.
  static const Set<QualityFlag> stalenessFlags = {
    QualityFlag.staleDeribitQuotes,
    QualityFlag.stalePolymarketQuotes,
    QualityFlag.excessiveTimestampSkew,
  };

  const QualityValidator();

  /// Returns `true` iff every flag in [flags] is permitted on a
  /// [SignalStatus.researchSignal].
  ///
  /// Fails closed: any flag outside [signalAllowedFlags] suppresses signals.
  bool allowsSignal(Set<QualityFlag> flags) {
    for (final flag in flags) {
      if (!signalAllowedFlags.contains(flag)) {
        return false;
      }
    }
    return true;
  }

  /// Returns `true` if [flags] contains any staleness or skew flag.
  bool hasStalenessFlag(Set<QualityFlag> flags) =>
      flags.any(stalenessFlags.contains);

  /// Returns `true` iff [schedule] is non-null and satisfies the invariants
  /// required by [FeeCalculator].
  bool isValidFeeSchedule(FeeSchedule? schedule) {
    if (schedule == null) {
      return false;
    }
    if (schedule.isZeroVerified) {
      return !schedule.feesEnabled;
    }
    if (!schedule.feesEnabled) {
      return false;
    }
    final rate = schedule.rate;
    final exponent = schedule.exponent;
    if (rate == null || !rate.isFinite || rate < 0.0 || rate > 1.0) {
      return false;
    }
    if (exponent == null || !exponent.isFinite || exponent < 1.0) {
      return false;
    }
    return true;
  }

  /// Runs all Section 19 quality gates for a contract evaluation.
  QualityValidationResult validate({
    required CryptoContract contract,
    required BarrierState barrierState,
    required DateTime asOfUtc,
    required ScanConfig config,
    ProbabilitySurface? surface,
    PricingEstimate? pricing,
    OrderBookSnapshot? yesOrderBook,
    OrderBookSnapshot? noOrderBook,
    OrderBookSimulation? yesSimulation,
    OrderBookSimulation? noSimulation,
    FeeSchedule? feeSchedule,
    double? resolutionSpotPrice,
    Set<QualityFlag> additionalFlags = const {},
    List<String> additionalDiagnostics = const [],
  }) {
    final nowUtc = asOfUtc.toUtc();
    final sharedFlags = <QualityFlag>{...additionalFlags};
    final yesFlags = <QualityFlag>{};
    final noFlags = <QualityFlag>{};
    final diagnostics = <String>[...additionalDiagnostics];

    // 1. Pricing & barrier quality flags.
    if (pricing != null) {
      sharedFlags.addAll(pricing.qualityFlags);
      if (pricing.matchType == MatchType.interpolated) {
        sharedFlags.add(QualityFlag.interpolatedExpiry);
      }
      if (pricing.model == PricingModel.directionalReflectionHeuristic) {
        sharedFlags.add(QualityFlag.heuristicTouchModel);
      }
    }

    if (barrierState == BarrierState.unknown) {
      sharedFlags.add(QualityFlag.incompletePriceHistory);
      diagnostics.add(
        'Touch barrier state is unknown due to incomplete price history.',
      );
    }

    // 2. Deribit surface availability, freshness, settlement mismatch, and
    //    spot basis check.
    double? spotBasisDiff;
    if (surface == null) {
      sharedFlags.add(QualityFlag.missingOptionChain);
      diagnostics.add(
        'Missing Deribit option probability surface for '
        '${contract.asset.symbol}.',
      );
    } else {
      final deribitAge = nowUtc.difference(surface.observedAtUtc);
      if (deribitAge > config.maxDeribitQuoteAge) {
        sharedFlags.add(QualityFlag.staleDeribitQuotes);
        diagnostics.add(
          'Deribit surface is stale: age ${deribitAge.inSeconds}s exceeds '
          'max ${config.maxDeribitQuoteAge.inSeconds}s.',
        );
      }

      // Settlement currency mismatch (informational / research-only per Sec 19).
      final resolutionQuote = _inferResolutionQuoteCurrency(contract);
      final deribitSettlement = surface.settlementCurrency.trim().toUpperCase();
      if (resolutionQuote != null && deribitSettlement != resolutionQuote) {
        sharedFlags.add(QualityFlag.settlementMismatch);
        diagnostics.add(
          'Settlement currency mismatch (research-only): Deribit settles in '
          '$deribitSettlement while contract resolves in $resolutionQuote.',
        );
      }

      // Spot basis divergence check (fail closed when resolution spot is missing).
      if (resolutionSpotPrice == null ||
          !resolutionSpotPrice.isFinite ||
          resolutionSpotPrice <= 0.0) {
        sharedFlags.add(QualityFlag.incompletePriceHistory);
        diagnostics.add(
          'Resolution spot price is unavailable; cross-source spot basis '
          'cannot be verified (signal suppressed).',
        );
      } else if (surface.spotPrice > 0.0) {
        spotBasisDiff = (resolutionSpotPrice - surface.spotPrice).abs() /
            resolutionSpotPrice;
        if (spotBasisDiff > config.maxSpotBasisDiff) {
          sharedFlags.add(QualityFlag.currencyBasisRisk);
          diagnostics.add(
            'Excessive spot basis difference: '
            '${(spotBasisDiff * 100.0).toStringAsFixed(3)}% exceeds max '
            '${(config.maxSpotBasisDiff * 100.0).toStringAsFixed(3)}% '
            '(resolution=$resolutionSpotPrice, deribit=${surface.spotPrice}).',
          );
        }
      }
    }

    // 3. Fee schedule check.
    if (!isValidFeeSchedule(feeSchedule)) {
      sharedFlags.add(QualityFlag.missingFeeSchedule);
      if (feeSchedule == null) {
        diagnostics.add(
          'Missing Polymarket fee schedule; signal suppressed.',
        );
      } else {
        diagnostics.add(
          'Invalid or unverified Polymarket fee schedule; signal suppressed.',
        );
      }
    }

    // 4. Independent YES / NO order book freshness, skew, validity, and depth.
    _validateBookSide(
      side: OutcomeSide.yes,
      book: yesOrderBook,
      simulation: yesSimulation,
      asOfUtc: nowUtc,
      deribitObservedAtUtc: surface?.observedAtUtc,
      config: config,
      sideFlags: yesFlags,
      diagnostics: diagnostics,
    );

    _validateBookSide(
      side: OutcomeSide.no,
      book: noOrderBook,
      simulation: noSimulation,
      asOfUtc: nowUtc,
      deribitObservedAtUtc: surface?.observedAtUtc,
      config: config,
      sideFlags: noFlags,
      diagnostics: diagnostics,
    );

    return QualityValidationResult(
      sharedFlags: sharedFlags,
      yesFlags: yesFlags,
      noFlags: noFlags,
      diagnostics: diagnostics,
      spotBasisDiff: spotBasisDiff,
    );
  }

  void _validateBookSide({
    required OutcomeSide side,
    required OrderBookSnapshot? book,
    required OrderBookSimulation? simulation,
    required DateTime asOfUtc,
    required DateTime? deribitObservedAtUtc,
    required ScanConfig config,
    required Set<QualityFlag> sideFlags,
    required List<String> diagnostics,
  }) {
    final sideLabel = side.name.toUpperCase();
    if (book == null) {
      return;
    }

    // Quote freshness: prefer exchange timestamp, fall back to receivedAtUtc.
    final polyTs = book.exchangeTimestampUtc ?? book.receivedAtUtc;
    final polyAge = asOfUtc.difference(polyTs);
    if (polyAge > config.maxPolymarketQuoteAge) {
      sideFlags.add(QualityFlag.stalePolymarketQuotes);
      diagnostics.add(
        'Polymarket $sideLabel order book is stale: age '
        '${polyAge.inSeconds}s exceeds max '
        '${config.maxPolymarketQuoteAge.inSeconds}s.',
      );
    }

    // Cross-source timestamp skew against Deribit surface.
    if (deribitObservedAtUtc != null) {
      final skew = deribitObservedAtUtc.difference(polyTs).abs();
      if (skew > config.maxCrossSourceSkew) {
        sideFlags.add(QualityFlag.excessiveTimestampSkew);
        diagnostics.add(
          'Excessive timestamp skew on $sideLabel book: ${skew.inSeconds}s '
          'exceeds max ${config.maxCrossSourceSkew.inSeconds}s.',
        );
      }
    }

    // Order book validity (empty or crossed).
    if (!book.isValid || book.isCrossed) {
      sideFlags.add(QualityFlag.invalidOrderBook);
      diagnostics.add(
        'Invalid or crossed Polymarket $sideLabel order book.',
      );
      return;
    }

    // Depth sufficiency check.
    if (simulation != null && !simulation.sufficientDepth) {
      sideFlags.add(QualityFlag.insufficientLiquidity);
      diagnostics.add(
        'Insufficient $sideLabel ask liquidity: filled '
        '${simulation.filledShares} of ${simulation.requestedShares} shares.',
      );
    }
  }

  String? _inferResolutionQuoteCurrency(CryptoContract contract) {
    final symbol = contract.resolutionSymbol?.trim().toUpperCase();
    if (symbol != null && symbol.isNotEmpty) {
      if (symbol.endsWith('USDT')) return 'USDT';
      if (symbol.endsWith('USDC')) return 'USDC';
      if (symbol.endsWith('USD')) return 'USD';
    }

    final source = contract.resolutionSource?.toLowerCase();
    if (source != null && source.isNotEmpty) {
      if (source.contains('usdt') || source.contains('binance')) return 'USDT';
      if (source.contains('usdc')) return 'USDC';
    }

    return null;
  }
}
