import '../models.dart';
import '../providers.dart';

/// Result of evaluating a contract's touch barrier state against 1-minute
/// historical resolution candles.
class BarrierEvaluation {
  final BarrierState state;
  final Set<QualityFlag> qualityFlags;
  final List<String> diagnostics;
  final double? observedExtreme;
  final DateTime? hitAtUtc;
  final int evaluatedCandleCount;

  BarrierEvaluation({
    required this.state,
    Set<QualityFlag> qualityFlags = const {},
    List<String> diagnostics = const [],
    this.observedExtreme,
    DateTime? hitAtUtc,
    this.evaluatedCandleCount = 0,
  })  : qualityFlags = Set<QualityFlag>.unmodifiable(qualityFlags),
        diagnostics = List<String>.unmodifiable(diagnostics),
        hitAtUtc = hitAtUtc?.toUtc();
}

/// Evaluates whether a touch barrier contract has already been hit, remains
/// untouched, is not applicable, or has unknown state due to incomplete history.
///
/// Persists verified [BarrierState.alreadyHit] outcomes in memory keyed by
/// `conditionId` so once a touch barrier hit is verified it stays `alreadyHit`
/// without redundant re-fetching.
class BarrierStateService {
  static const int _oneMinuteMs = 60000;
  static const int _oneMinuteCloseOffsetMs = 59999;

  final Map<String, BarrierState> _verifiedHits = <String, BarrierState>{};

  /// Returns the persisted [BarrierState] for [conditionId] if verified hit.
  BarrierState? cachedState(String conditionId) => _verifiedHits[conditionId];

  /// Returns `true` if [conditionId] has already been verified as hit.
  bool isVerifiedHit(String conditionId) =>
      _verifiedHits[conditionId] == BarrierState.alreadyHit;

  /// Clears all persisted verified-hit entries.
  void clearCache() => _verifiedHits.clear();

  /// Evaluates [contract] using [priceProvider] to fetch 1-minute candles over
  /// `[observationStartUtc, min(asOfUtc, expiryUtc)]`.
  ///
  /// Skips candle fetching for non-touch contracts and contracts already
  /// persisted as [BarrierState.alreadyHit].
  Future<BarrierEvaluation> evaluateWithProvider({
    required CryptoContract contract,
    required ResolutionPriceProvider priceProvider,
    required DateTime asOfUtc,
  }) async {
    if (!contract.type.isTouch) {
      return BarrierEvaluation(state: BarrierState.notApplicable);
    }

    if (_verifiedHits[contract.conditionId] == BarrierState.alreadyHit) {
      return BarrierEvaluation(
        state: BarrierState.alreadyHit,
        diagnostics: const <String>[
          'Barrier hit previously verified and persisted.',
        ],
      );
    }

    final obsStart = contract.observationStartUtc;
    if (obsStart == null) {
      return BarrierEvaluation(
        state: BarrierState.unknown,
        qualityFlags: const <QualityFlag>{
          QualityFlag.missingObservationStart,
          QualityFlag.incompletePriceHistory,
        },
        diagnostics: const <String>[
          'Touch contract is missing observationStartUtc.',
        ],
      );
    }

    final asOf = asOfUtc.toUtc();
    final effectiveEnd =
        asOf.isBefore(contract.expiryUtc) ? asOf : contract.expiryUtc;

    if (effectiveEnd.isBefore(obsStart)) {
      return BarrierEvaluation(
        state: BarrierState.untouched,
        diagnostics: const <String>[
          'Observation window has not started yet as of evaluation timestamp.',
        ],
      );
    }

    final candles = await priceProvider.getCandles(
      contract.asset,
      obsStart,
      effectiveEnd,
    );

    return evaluate(
      contract: contract,
      candles: candles,
      asOfUtc: asOf,
    );
  }

  /// Evaluates [contract] against the provided 1-minute [candles] as of
  /// [asOfUtc].
  BarrierEvaluation evaluate({
    required CryptoContract contract,
    required List<PriceCandle> candles,
    required DateTime asOfUtc,
  }) {
    if (!contract.type.isTouch) {
      return BarrierEvaluation(state: BarrierState.notApplicable);
    }

    if (_verifiedHits[contract.conditionId] == BarrierState.alreadyHit) {
      return BarrierEvaluation(
        state: BarrierState.alreadyHit,
        diagnostics: const <String>[
          'Barrier hit previously verified and persisted.',
        ],
      );
    }

    final obsStart = contract.observationStartUtc;
    if (obsStart == null) {
      return BarrierEvaluation(
        state: BarrierState.unknown,
        qualityFlags: const <QualityFlag>{
          QualityFlag.missingObservationStart,
          QualityFlag.incompletePriceHistory,
        },
        diagnostics: const <String>[
          'Touch contract is missing observationStartUtc.',
        ],
      );
    }

    final asOf = asOfUtc.toUtc();
    final effectiveEnd =
        asOf.isBefore(contract.expiryUtc) ? asOf : contract.expiryUtc;

    if (effectiveEnd.isBefore(obsStart)) {
      return BarrierEvaluation(
        state: BarrierState.untouched,
        diagnostics: const <String>[
          'Observation window has not started yet as of evaluation timestamp.',
        ],
      );
    }

    final firstExpectedOpenMs =
        _ceilToMinuteMs(obsStart.millisecondsSinceEpoch);
    final effectiveEndMs = effectiveEnd.millisecondsSinceEpoch;
    if (effectiveEndMs < _oneMinuteCloseOffsetMs) {
      return BarrierEvaluation(state: BarrierState.untouched);
    }
    final lastExpectedOpenMs =
        ((effectiveEndMs - _oneMinuteCloseOffsetMs) ~/ _oneMinuteMs) *
            _oneMinuteMs;

    if (firstExpectedOpenMs > lastExpectedOpenMs) {
      return BarrierEvaluation(
        state: BarrierState.untouched,
        diagnostics: const <String>[
          'No completed 1-minute candles fall within the observation window yet.',
        ],
      );
    }

    // Filter strictly to completed 1m candles within [obsStart, effectiveEnd]
    // and check for duplicate conflicting candles.
    final byOpenMs = <int, PriceCandle>{};
    for (final candle in candles) {
      if (candle.openTimeUtc.isBefore(obsStart) ||
          candle.closeTimeUtc.isAfter(effectiveEnd)) {
        continue;
      }

      final durationMs = candle.closeTimeUtc.millisecondsSinceEpoch -
          candle.openTimeUtc.millisecondsSinceEpoch;
      if (durationMs < 59000 || durationMs > _oneMinuteMs) {
        return BarrierEvaluation(
          state: BarrierState.unknown,
          qualityFlags: const <QualityFlag>{
            QualityFlag.incompletePriceHistory,
          },
          diagnostics: <String>[
            'Unexpected candle interval (${durationMs}ms) at '
                '${candle.openTimeUtc.toIso8601String()}.',
          ],
        );
      }

      final openMs = candle.openTimeUtc.millisecondsSinceEpoch;
      final existing = byOpenMs[openMs];
      if (existing != null) {
        if (!_candlesEqual(existing, candle)) {
          return BarrierEvaluation(
            state: BarrierState.unknown,
            qualityFlags: const <QualityFlag>{
              QualityFlag.incompletePriceHistory,
            },
            diagnostics: <String>[
              'Duplicate conflicting 1m candle at '
                  '${candle.openTimeUtc.toIso8601String()}.',
            ],
          );
        }
        continue;
      }
      byOpenMs[openMs] = candle;
    }

    if (byOpenMs.isEmpty) {
      return BarrierEvaluation(
        state: BarrierState.unknown,
        qualityFlags: const <QualityFlag>{QualityFlag.incompletePriceHistory},
        diagnostics: const <String>[
          'No eligible completed 1m candles found within observation window.',
        ],
      );
    }

    final sortedOpenMs = byOpenMs.keys.toList()..sort();

    if (sortedOpenMs.first != firstExpectedOpenMs) {
      return BarrierEvaluation(
        state: BarrierState.unknown,
        qualityFlags: const <QualityFlag>{QualityFlag.incompletePriceHistory},
        diagnostics: <String>[
          'Missing start coverage: expected first candle at '
              '${DateTime.fromMillisecondsSinceEpoch(firstExpectedOpenMs, isUtc: true).toIso8601String()}, '
              'got ${DateTime.fromMillisecondsSinceEpoch(sortedOpenMs.first, isUtc: true).toIso8601String()}.',
        ],
      );
    }

    if (sortedOpenMs.last != lastExpectedOpenMs) {
      return BarrierEvaluation(
        state: BarrierState.unknown,
        qualityFlags: const <QualityFlag>{QualityFlag.incompletePriceHistory},
        diagnostics: <String>[
          'Missing end coverage: expected last candle at '
              '${DateTime.fromMillisecondsSinceEpoch(lastExpectedOpenMs, isUtc: true).toIso8601String()}, '
              'got ${DateTime.fromMillisecondsSinceEpoch(sortedOpenMs.last, isUtc: true).toIso8601String()}.',
        ],
      );
    }

    for (var i = 1; i < sortedOpenMs.length; i++) {
      final delta = sortedOpenMs[i] - sortedOpenMs[i - 1];
      if (delta != _oneMinuteMs) {
        final missingAt = DateTime.fromMillisecondsSinceEpoch(
          sortedOpenMs[i - 1] + _oneMinuteMs,
          isUtc: true,
        );
        return BarrierEvaluation(
          state: BarrierState.unknown,
          qualityFlags: const <QualityFlag>{
            QualityFlag.incompletePriceHistory,
          },
          diagnostics: <String>[
            'Missing 1m candle gap starting at ${missingAt.toIso8601String()}.',
          ],
        );
      }
    }

    // Complete, verified 1m history: evaluate barrier touch semantics.
    double? extreme;
    DateTime? firstHitAt;

    for (final openMs in sortedOpenMs) {
      final candle = byOpenMs[openMs]!;
      if (contract.type == ContractType.touchUp) {
        if (extreme == null || candle.high > extreme) {
          extreme = candle.high;
        }
        if (firstHitAt == null &&
            contract.comparison.evaluate(candle.high, contract.strike)) {
          firstHitAt = candle.openTimeUtc;
        }
      } else {
        // ContractType.touchDown
        if (extreme == null || candle.low < extreme) {
          extreme = candle.low;
        }
        if (firstHitAt == null &&
            contract.comparison.evaluate(candle.low, contract.strike)) {
          firstHitAt = candle.openTimeUtc;
        }
      }
    }

    if (firstHitAt != null) {
      _verifiedHits[contract.conditionId] = BarrierState.alreadyHit;
      return BarrierEvaluation(
        state: BarrierState.alreadyHit,
        observedExtreme: extreme,
        hitAtUtc: firstHitAt,
        evaluatedCandleCount: sortedOpenMs.length,
      );
    }

    return BarrierEvaluation(
      state: BarrierState.untouched,
      observedExtreme: extreme,
      evaluatedCandleCount: sortedOpenMs.length,
    );
  }

  static int _ceilToMinuteMs(int epochMs) {
    final remainder = epochMs % _oneMinuteMs;
    if (remainder == 0) {
      return epochMs;
    }
    return epochMs + (_oneMinuteMs - remainder);
  }

  static bool _candlesEqual(PriceCandle a, PriceCandle b) =>
      a.openTimeUtc.isAtSameMomentAs(b.openTimeUtc) &&
      a.closeTimeUtc.isAtSameMomentAs(b.closeTimeUtc) &&
      a.open == b.open &&
      a.high == b.high &&
      a.low == b.low &&
      a.close == b.close &&
      a.volume == b.volume;
}
