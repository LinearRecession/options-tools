import 'package:options_tools/screener/config.dart';
import 'package:options_tools/screener/models.dart';
import 'package:options_tools/screener/pricing/expiration_matcher.dart';
import 'package:options_tools/screener/pricing/probability_surface.dart';
import 'package:test/test.dart';

ExpiryDistribution _buildDistribution(
  DateTime expiryUtc,
  Map<double, double> strikeToProb,
) {
  final entries = strikeToProb.entries.toList()
    ..sort((a, b) => a.key.compareTo(b.key));
  return ExpiryDistribution(
    expiryUtc: expiryUtc,
    points: [
      for (final e in entries)
        ProbabilityPoint(strike: e.key, probabilityAbove: e.value),
    ],
  );
}

ProbabilitySurface _buildSurface({
  required DateTime observedAtUtc,
  required List<ExpiryDistribution> distributions,
  double spotPrice = 61000.0,
}) {
  return ProbabilitySurface(
    asset: CryptoAsset.btc,
    observedAtUtc: observedAtUtc,
    spotPrice: spotPrice,
    quoteCurrency: 'USD',
    settlementCurrency: 'USDC',
    distributions: distributions,
  );
}

void main() {
  group('StrikeMatcher', () {
    const matcher = StrikeMatcher();
    final expiry = DateTime.utc(2026, 11, 30, 8, 0);

    test('spec fixture: 60,000 -> 0.60 and 62,000 -> 0.40 gives 61,000 -> 0.50',
        () {
      final dist = _buildDistribution(expiry, {
        58000: 0.80,
        60000: 0.60,
        62000: 0.40,
        64000: 0.20,
      });

      final result = matcher.match(distribution: dist, strike: 61000);

      expect(result.isAvailable, isTrue);
      expect(result.isExact, isFalse);
      expect(result.probabilityAbove, closeTo(0.50, 1e-12));
      expect(result.lowerStrike, equals(60000));
      expect(result.upperStrike, equals(62000));
      expect(result.qualityFlags, isEmpty);
      expect(result.diagnostic, isNull);
    });

    test('returns exact probability for exact strike match and within 1e-9',
        () {
      final dist = _buildDistribution(expiry, {
        58000: 0.80,
        60000: 0.60,
        62000: 0.40,
      });

      final exact = matcher.match(distribution: dist, strike: 60000);
      expect(exact.isAvailable, isTrue);
      expect(exact.isExact, isTrue);
      expect(exact.probabilityAbove, equals(0.60));
      expect(exact.lowerStrike, equals(60000));
      expect(exact.upperStrike, equals(60000));
      expect(exact.qualityFlags, isEmpty);

      final nearExact = matcher.match(
        distribution: dist,
        strike: 60000 + 5e-10,
      );
      expect(nearExact.isAvailable, isTrue);
      expect(nearExact.isExact, isTrue);
      expect(nearExact.probabilityAbove, equals(0.60));
    });

    test('rejects distribution with fewer than 3 points', () {
      final twoPoints = _buildDistribution(expiry, {
        60000: 0.60,
        62000: 0.40,
      });

      final result = matcher.match(distribution: twoPoints, strike: 61000);

      expect(result.isAvailable, isFalse);
      expect(result.probabilityAbove, isNull);
      expect(result.isExact, isFalse);
      expect(result.qualityFlags, contains(QualityFlag.missingOptionChain));
      expect(result.diagnostic, isNotNull);
    });

    test('rejects extrapolation below min strike and above max strike', () {
      final dist = _buildDistribution(expiry, {
        58000: 0.80,
        60000: 0.60,
        62000: 0.40,
      });

      final below = matcher.match(distribution: dist, strike: 57999);
      expect(below.isAvailable, isFalse);
      expect(below.probabilityAbove, isNull);
      expect(
        below.qualityFlags,
        contains(QualityFlag.strikeOutsideDistribution),
      );
      expect(below.diagnostic, isNotNull);

      final above = matcher.match(distribution: dist, strike: 62001);
      expect(above.isAvailable, isFalse);
      expect(above.probabilityAbove, isNull);
      expect(
        above.qualityFlags,
        contains(QualityFlag.strikeOutsideDistribution),
      );
      expect(above.diagnostic, isNotNull);
    });

    test('rejects excessive relative strike span (> 10%)', () {
      final dist = _buildDistribution(expiry, {
        50000: 0.85,
        60000: 0.60,
        70000: 0.30,
      });

      // Span is (60000 - 50000) / 55000 = 18.18% > 10%.
      final rejected = matcher.match(distribution: dist, strike: 55000);
      expect(rejected.isAvailable, isFalse);
      expect(rejected.probabilityAbove, isNull);
      expect(rejected.lowerStrike, equals(50000));
      expect(rejected.upperStrike, equals(60000));
      expect(
        rejected.qualityFlags,
        contains(QualityFlag.strikeOutsideDistribution),
      );
      expect(rejected.diagnostic, isNotNull);

      // Exact boundary: (63000 - 57000) / 60000 = 10.0% is allowed.
      final boundaryDist = _buildDistribution(expiry, {
        54000: 0.80,
        57000: 0.65,
        63000: 0.35,
      });
      final allowed = matcher.match(distribution: boundaryDist, strike: 60000);
      expect(allowed.isAvailable, isTrue);
      expect(allowed.probabilityAbove, closeTo(0.50, 1e-12));
    });

    test('ProbabilitySurfaceEvaluator delegates using ScanConfig', () {
      const evaluator = ProbabilitySurfaceEvaluator();
      final dist = _buildDistribution(expiry, {
        50000: 0.85,
        60000: 0.60,
        70000: 0.30,
      });

      final wideConfig = ScanConfig(maxRelativeStrikeSpan: 0.20);
      final result = evaluator.evaluateDistribution(
        distribution: dist,
        strike: 55000,
        config: wideConfig,
      );

      expect(result.isAvailable, isTrue);
      expect(result.probabilityAbove, closeTo(0.725, 1e-12));
    });
  });

  group('ExpirationMatcher', () {
    const matcher = ExpirationMatcher();
    final asOf = DateTime.utc(2026, 11, 29, 12, 0);
    final nov30 = DateTime.utc(2026, 11, 30, 8, 0);
    final dec1 = DateTime.utc(2026, 12, 1, 8, 0);

    test(
      'spec fixture: Nov 30 08:00 -> 0.30, Dec 1 08:00 -> 0.50, '
      'target Nov 30 17:00 UTC -> 0.375',
      () {
        final surface = _buildSurface(
          observedAtUtc: asOf,
          distributions: [
            _buildDistribution(nov30, {
              60000: 0.50,
              62000: 0.30,
              64000: 0.15,
            }),
            _buildDistribution(dec1, {
              60000: 0.70,
              62000: 0.50,
              64000: 0.35,
            }),
          ],
        );

        final targetExpiry = DateTime.utc(2026, 11, 30, 17, 0);
        final result = matcher.match(
          surface: surface,
          expiryUtc: targetExpiry,
          strike: 62000,
          asOfUtc: asOf,
        );

        expect(result.isAvailable, isTrue);
        expect(result.matchType, equals(MatchType.interpolated));
        expect(result.probabilityAbove, closeTo(0.375, 1e-12));
        expect(result.lowerExpiryEstimate, closeTo(0.30, 1e-12));
        expect(result.upperExpiryEstimate, closeTo(0.50, 1e-12));
        expect(result.lowerExpiryUtc, equals(nov30));
        expect(result.upperExpiryUtc, equals(dec1));
        expect(result.qualityFlags, contains(QualityFlag.interpolatedExpiry));
      },
    );

    test('matches exact expiry and expiry within 1 second tolerance', () {
      final surface = _buildSurface(
        observedAtUtc: asOf,
        distributions: [
          _buildDistribution(nov30, {
            60000: 0.60,
            62000: 0.40,
            64000: 0.20,
          }),
          _buildDistribution(dec1, {
            60000: 0.70,
            62000: 0.50,
            64000: 0.30,
          }),
        ],
      );

      final exact = matcher.match(
        surface: surface,
        expiryUtc: nov30,
        strike: 61000,
        asOfUtc: asOf,
      );
      expect(exact.isAvailable, isTrue);
      expect(exact.matchType, equals(MatchType.exact));
      expect(exact.probabilityAbove, closeTo(0.50, 1e-12));
      expect(exact.qualityFlags, isEmpty);

      final withinOneSec = matcher.match(
        surface: surface,
        expiryUtc: nov30.add(const Duration(milliseconds: 500)),
        strike: 62000,
        asOfUtc: asOf,
      );
      expect(withinOneSec.isAvailable, isTrue);
      expect(withinOneSec.matchType, equals(MatchType.exact));
      expect(withinOneSec.probabilityAbove, equals(0.40));
      expect(withinOneSec.qualityFlags, isEmpty);
    });

    test('rejects past or current expiry (not strictly after asOfUtc)', () {
      final surface = _buildSurface(
        observedAtUtc: asOf,
        distributions: [
          _buildDistribution(nov30, {
            60000: 0.60,
            62000: 0.40,
            64000: 0.20,
          }),
        ],
      );

      final past = matcher.match(
        surface: surface,
        expiryUtc: asOf.subtract(const Duration(minutes: 1)),
        strike: 62000,
        asOfUtc: asOf,
      );
      expect(past.isAvailable, isFalse);
      expect(past.matchType, equals(MatchType.unavailable));
      expect(past.probabilityAbove, isNull);

      final present = matcher.match(
        surface: surface,
        expiryUtc: asOf,
        strike: 62000,
        asOfUtc: asOf,
      );
      expect(present.isAvailable, isFalse);
      expect(present.matchType, equals(MatchType.unavailable));
      expect(present.probabilityAbove, isNull);
    });

    test('rejects empty surface distributions', () {
      final emptySurface = _buildSurface(
        observedAtUtc: asOf,
        distributions: const [],
      );

      final result = matcher.match(
        surface: emptySurface,
        expiryUtc: nov30,
        strike: 62000,
        asOfUtc: asOf,
      );

      expect(result.isAvailable, isFalse);
      expect(result.matchType, equals(MatchType.unavailable));
      expect(result.qualityFlags, contains(QualityFlag.missingOptionChain));
    });

    test('rejects unbracketed expiry before first or after last expiry', () {
      final surface = _buildSurface(
        observedAtUtc: asOf,
        distributions: [
          _buildDistribution(nov30, {
            60000: 0.60,
            62000: 0.40,
            64000: 0.20,
          }),
          _buildDistribution(dec1, {
            60000: 0.70,
            62000: 0.50,
            64000: 0.30,
          }),
        ],
      );

      final beforeFirst = matcher.match(
        surface: surface,
        expiryUtc: DateTime.utc(2026, 11, 29, 20, 0),
        strike: 62000,
        asOfUtc: asOf,
      );
      expect(beforeFirst.isAvailable, isFalse);
      expect(beforeFirst.matchType, equals(MatchType.unavailable));
      expect(
        beforeFirst.qualityFlags,
        contains(QualityFlag.expiryOutsideDistribution),
      );

      final afterLast = matcher.match(
        surface: surface,
        expiryUtc: DateTime.utc(2026, 12, 2, 8, 0),
        strike: 62000,
        asOfUtc: asOf,
      );
      expect(afterLast.isAvailable, isFalse);
      expect(afterLast.matchType, equals(MatchType.unavailable));
      expect(
        afterLast.qualityFlags,
        contains(QualityFlag.expiryOutsideDistribution),
      );
    });

    test('rejects bracket width > 72h with excessiveExpiryGap', () {
      final t1 = DateTime.utc(2026, 11, 30, 8, 0);
      final t2 = DateTime.utc(2026, 12, 3, 9, 0); // 73h later
      final surface = _buildSurface(
        observedAtUtc: asOf,
        distributions: [
          _buildDistribution(t1, {60000: 0.60, 62000: 0.40, 64000: 0.20}),
          _buildDistribution(t2, {60000: 0.70, 62000: 0.50, 64000: 0.30}),
        ],
      );

      final result = matcher.match(
        surface: surface,
        expiryUtc: DateTime.utc(2026, 12, 1, 20, 0),
        strike: 62000,
        asOfUtc: asOf,
      );

      expect(result.isAvailable, isFalse);
      expect(result.matchType, equals(MatchType.unavailable));
      expect(result.probabilityAbove, isNull);
      expect(result.qualityFlags, contains(QualityFlag.excessiveExpiryGap));
    });

    test('rejects distance to either bracket > 48h with excessiveExpiryGap',
        () {
      final t1 = DateTime.utc(2026, 11, 30, 8, 0);
      final t2 = DateTime.utc(2026, 12, 3, 8, 0); // Exactly 72h later
      final surface = _buildSurface(
        observedAtUtc: asOf,
        distributions: [
          _buildDistribution(t1, {60000: 0.60, 62000: 0.40, 64000: 0.20}),
          _buildDistribution(t2, {60000: 0.70, 62000: 0.50, 64000: 0.30}),
        ],
      );

      // 49h from t1, 23h from t2 -> exceeds 48h max distance.
      final tooFarFromLower = matcher.match(
        surface: surface,
        expiryUtc: t1.add(const Duration(hours: 49)),
        strike: 62000,
        asOfUtc: asOf,
      );
      expect(tooFarFromLower.isAvailable, isFalse);
      expect(tooFarFromLower.matchType, equals(MatchType.unavailable));
      expect(
        tooFarFromLower.qualityFlags,
        contains(QualityFlag.excessiveExpiryGap),
      );

      // 23h from t1, 49h from t2 -> exceeds 48h max distance.
      final tooFarFromUpper = matcher.match(
        surface: surface,
        expiryUtc: t1.add(const Duration(hours: 23)),
        strike: 62000,
        asOfUtc: asOf,
      );
      expect(tooFarFromUpper.isAvailable, isFalse);
      expect(tooFarFromUpper.matchType, equals(MatchType.unavailable));
      expect(
        tooFarFromUpper.qualityFlags,
        contains(QualityFlag.excessiveExpiryGap),
      );

      // 48h from t1, 24h from t2 -> exactly at limits, should succeed.
      final atLimit = matcher.match(
        surface: surface,
        expiryUtc: t1.add(const Duration(hours: 48)),
        strike: 62000,
        asOfUtc: asOf,
      );
      expect(atLimit.isAvailable, isTrue);
      expect(atLimit.matchType, equals(MatchType.interpolated));
      expect(
        atLimit.probabilityAbove,
        closeTo(0.40 * (1 / 3) + 0.50 * (2 / 3), 1e-12),
      );
    });

    test('fails closed when either bracketing expiry fails strike coverage',
        () {
      final surface = _buildSurface(
        observedAtUtc: asOf,
        distributions: [
          _buildDistribution(nov30, {
            60000: 0.60,
            62000: 0.40,
            64000: 0.20,
          }),
          // Does not cover 62000 (starts at 63000).
          _buildDistribution(dec1, {
            63000: 0.50,
            65000: 0.30,
            67000: 0.10,
          }),
        ],
      );

      final result = matcher.match(
        surface: surface,
        expiryUtc: DateTime.utc(2026, 11, 30, 17, 0),
        strike: 62000,
        asOfUtc: asOf,
      );

      expect(result.isAvailable, isFalse);
      expect(result.matchType, equals(MatchType.unavailable));
      expect(result.probabilityAbove, isNull);
      expect(
        result.qualityFlags,
        contains(QualityFlag.strikeOutsideDistribution),
      );
      expect(result.lowerExpiryEstimate, equals(0.40));
      expect(result.upperExpiryEstimate, isNull);
    });

    test('fails closed when exact expiry distribution has < 3 points', () {
      final surface = _buildSurface(
        observedAtUtc: asOf,
        distributions: [
          _buildDistribution(nov30, {
            60000: 0.60,
            62000: 0.40,
          }),
        ],
      );

      final result = matcher.match(
        surface: surface,
        expiryUtc: nov30,
        strike: 61000,
        asOfUtc: asOf,
      );

      expect(result.isAvailable, isFalse);
      expect(result.matchType, equals(MatchType.unavailable));
      expect(result.qualityFlags, contains(QualityFlag.missingOptionChain));
    });
  });
}
