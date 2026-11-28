import 'dart:convert';
import 'dart:io';

import 'package:options_tools/screener/contracts/contract_parser.dart';
import 'package:options_tools/screener/contracts/expiration_parser.dart';
import 'package:options_tools/screener/models.dart';
import 'package:test/test.dart';

RawPolymarketMarket _marketFromGammaJson(Map<String, Object?> json) {
  List<String> decodeStringList(Object? value) {
    if (value is String) {
      final decoded = jsonDecode(value);
      if (decoded is List) {
        return decoded.map((e) => e.toString()).toList();
      }
    } else if (value is List) {
      return value.map((e) => e.toString()).toList();
    }
    return const [];
  }

  DateTime? parseOptDate(Object? value) {
    if (value is String && value.isNotEmpty) {
      return DateTime.tryParse(value)?.toUtc();
    }
    return null;
  }

  String? eventSlug;
  final events = json['events'];
  if (events is List && events.isNotEmpty && events.first is Map) {
    final first = events.first as Map;
    if (first['slug'] is String) {
      eventSlug = first['slug'] as String;
    }
  }

  final rawFeeSchedule = json['feeSchedule'];
  Map<String, Object?>? feeSchedule;
  if (rawFeeSchedule is Map) {
    feeSchedule = rawFeeSchedule.map(
      (k, v) => MapEntry(k.toString(), v as Object?),
    );
  }

  return RawPolymarketMarket(
    id: json['id']!.toString(),
    conditionId: json['conditionId']!.toString(),
    slug: json['slug']?.toString() ?? '',
    eventSlug: eventSlug,
    question: json['question']?.toString() ?? '',
    description: json['description']?.toString() ?? '',
    resolutionSource: json['resolutionSource']?.toString(),
    startDate: parseOptDate(json['startDate']),
    endDate: parseOptDate(json['endDate']),
    outcomes: decodeStringList(json['outcomes']),
    clobTokenIds: decodeStringList(json['clobTokenIds']),
    active: json['active'] as bool? ?? true,
    closed: json['closed'] as bool? ?? false,
    acceptingOrders: json['acceptingOrders'] as bool? ?? true,
    enableOrderBook: json['enableOrderBook'] as bool? ?? true,
    feesEnabled: json['feesEnabled'] as bool?,
    feeType: json['feeType']?.toString(),
    feeSchedule: feeSchedule,
    rawJson: json,
  );
}

RawPolymarketMarket _buildMarket({
  String id = 'mkt-1',
  String conditionId = '0xcond1',
  String slug = 'btc-test-2026',
  String? eventSlug = 'btc-event-2026',
  String question =
      'Will the price of Bitcoin be above \$62,500 on November 30?',
  String description =
      'This market will resolve to "Yes" if the Binance 1 minute candle for '
          'BTC/USDT closing at 12:00 in the ET timezone (noon) on the date '
          'specified in the title has a final "Close" price higher than the '
          'price specified in the title. Otherwise, this market will resolve to '
          '"No".\n\nThe resolution source for this market is Binance, '
          'specifically the BTC/USDT "Close" prices currently available at '
          'https://www.binance.com/en/trade/BTC_USDT with "1m" and "Candles" '
          'selected on the top bar.',
  String? resolutionSource = 'https://www.binance.com/en/trade/BTC_USDT',
  DateTime? startDate,
  DateTime? endDate,
  List<String> outcomes = const ['Yes', 'No'],
  List<String> clobTokenIds = const ['yes-tok-1', 'no-tok-1'],
  bool acceptingOrders = true,
}) {
  return RawPolymarketMarket(
    id: id,
    conditionId: conditionId,
    slug: slug,
    eventSlug: eventSlug,
    question: question,
    description: description,
    resolutionSource: resolutionSource,
    startDate: startDate,
    endDate: endDate,
    outcomes: outcomes,
    clobTokenIds: clobTokenIds,
    active: true,
    closed: false,
    acceptingOrders: acceptingOrders,
    enableOrderBook: true,
  );
}

void main() {
  const expirationParser = ExpirationParser();
  const contractParser = ContractParser();

  group('ExpirationParser IANA America/New_York & DST', () {
    test('initializeTimeZones is idempotent', () {
      ExpirationParser.ensureTimeZonesInitialized();
      ExpirationParser.ensureTimeZonesInitialized();
      expect(
        ExpirationParser.easternLocation.name,
        ExpirationParser.easternTimeZoneName,
      );
    });

    test('verifies acceptance winter and summer ET conversions', () {
      // Nov 30 2026 12:00 ET => 2026-11-30T17:00:00Z (EST, UTC-5)
      expect(
        expirationParser.easternToUtc(
          year: 2026,
          month: 11,
          day: 30,
          hour: 12,
          minute: 0,
        ),
        DateTime.utc(2026, 11, 30, 17, 0),
      );

      // July 15 2026 12:00 ET => 2026-07-15T16:00:00Z (EDT, UTC-4)
      expect(
        expirationParser.easternToUtc(
          year: 2026,
          month: 7,
          day: 15,
          hour: 12,
          minute: 0,
        ),
        DateTime.utc(2026, 7, 15, 16, 0),
      );

      // Nov 30 2026 23:59 ET => 2026-12-01T04:59:00Z (EST, UTC-5)
      expect(
        expirationParser.easternToUtc(
          year: 2026,
          month: 11,
          day: 30,
          hour: 23,
          minute: 59,
        ),
        DateTime.utc(2026, 12, 1, 4, 59),
      );

      // Nov 1 2026 00:00 ET is still EDT (UTC-4) before 02:00 AM fall-back.
      expect(
        expirationParser.easternToUtc(
          year: 2026,
          month: 11,
          day: 1,
          hour: 0,
          minute: 0,
        ),
        DateTime.utc(2026, 11, 1, 4, 0),
      );
    });

    test('parseDateTimeText handles ET/EST/EDT strings', () {
      expect(
        expirationParser.parseDateTimeText('Nov 30 2026 12:00 ET').utc,
        DateTime.utc(2026, 11, 30, 17, 0),
      );
      expect(
        expirationParser.parseDateTimeText('July 15 2026 12:00 EDT').utc,
        DateTime.utc(2026, 7, 15, 16, 0),
      );
      expect(
        expirationParser.parseDateTimeText('Nov 30 2026 23:59 EST').utc,
        DateTime.utc(2026, 12, 1, 4, 59),
      );
    });

    test('fails closed on spring-forward gap (2026-03-08 02:xx ET)', () {
      // 01:59 ET exists (EST, UTC-5)
      expect(
        expirationParser.easternToUtc(
          year: 2026,
          month: 3,
          day: 8,
          hour: 1,
          minute: 59,
        ),
        DateTime.utc(2026, 3, 8, 6, 59),
      );

      // 02:00 - 02:59 ET do not exist
      for (final minute in [0, 30, 59]) {
        final res = expirationParser.resolveEasternToUtc(
          year: 2026,
          month: 3,
          day: 8,
          hour: 2,
          minute: minute,
        );
        expect(res.isValid, isFalse);
        expect(res.utc, isNull);
        expect(res.errorKind, ExpirationErrorKind.nonExistentDstTime);
      }

      // 03:00 ET exists (EDT, UTC-4)
      expect(
        expirationParser.easternToUtc(
          year: 2026,
          month: 3,
          day: 8,
          hour: 3,
          minute: 0,
        ),
        DateTime.utc(2026, 3, 8, 7, 0),
      );
    });

    test('fails closed on fall-back fold (2026-11-01 01:xx ET)', () {
      // 00:59 ET is unambiguous (EDT, UTC-4)
      expect(
        expirationParser.easternToUtc(
          year: 2026,
          month: 11,
          day: 1,
          hour: 0,
          minute: 59,
        ),
        DateTime.utc(2026, 11, 1, 4, 59),
      );

      // 01:00 - 01:59 ET occur twice -> ambiguous
      for (final minute in [0, 30, 59]) {
        final res = expirationParser.resolveEasternToUtc(
          year: 2026,
          month: 11,
          day: 1,
          hour: 1,
          minute: minute,
        );
        expect(res.isValid, isFalse);
        expect(res.utc, isNull);
        expect(res.errorKind, ExpirationErrorKind.ambiguousDstTime);
      }

      // 02:00 ET is unambiguous (EST, UTC-5)
      expect(
        expirationParser.easternToUtc(
          year: 2026,
          month: 11,
          day: 1,
          hour: 2,
          minute: 0,
        ),
        DateTime.utc(2026, 11, 1, 7, 0),
      );
    });

    test('fails closed on invalid calendar dates', () {
      final feb29NonLeap = expirationParser.resolveEasternToUtc(
        year: 2026,
        month: 2,
        day: 29,
        hour: 12,
        minute: 0,
      );
      expect(feb29NonLeap.isValid, isFalse);
      expect(feb29NonLeap.errorKind, ExpirationErrorKind.invalidCalendarDate);

      final nov31 = expirationParser.resolveEasternToUtc(
        year: 2026,
        month: 11,
        day: 31,
        hour: 12,
        minute: 0,
      );
      expect(nov31.isValid, isFalse);
      expect(nov31.errorKind, ExpirationErrorKind.invalidCalendarDate);
    });
  });

  group('Real Gamma fixture (gamma_markets_sample.json)', () {
    test('parses ALL 8 markets in gamma_markets_sample.json accurately', () {
      final file = File(
        'test/screener/fixtures/polymarket/gamma_markets_sample.json',
      );
      final rawList = jsonDecode(file.readAsStringSync()) as List<dynamic>;
      expect(rawList.length, 8);

      final markets = rawList
          .map((e) => _marketFromGammaJson(Map<String, Object?>.from(e as Map)))
          .toList();

      final results = markets.map(contractParser.parse).toList();
      for (final res in results) {
        expect(
          res.isSupported,
          isTrue,
          reason:
              'Expected fixture market to parse, got: ${res.rejectionReason}',
        );
        expect(res.qualityFlags, isEmpty);
      }

      // First 4 markets: BTC expiryAbove on Nov 30, 2026 12:00 ET
      final expectedAboveStrikes = [52000.0, 54000.0, 56000.0, 58000.0];
      for (var i = 0; i < 4; i++) {
        final c = results[i].contract!;
        expect(c.asset, CryptoAsset.btc);
        expect(c.type, ContractType.expiryAbove);
        expect(c.comparison, ComparisonOperator.greaterThan);
        expect(c.strike, expectedAboveStrikes[i]);
        expect(c.observationStartUtc, isNull);
        expect(c.expiryUtc, DateTime.utc(2026, 11, 30, 17, 0));
        expect(c.resolutionSymbol, 'BTCUSDT');
        expect(c.observationInterval, '1m');
        expect(c.eventSlug, 'bitcoin-above-on-november-30-2026');
        expect(c.yesTokenId, markets[i].clobTokenIds[0]);
        expect(c.noTokenId, markets[i].clobTokenIds[1]);
      }

      // Next 4 markets: BTC touchUp during Nov 2026 (00:00 ET Nov 1 to 23:59 ET Nov 30)
      final expectedTouchStrikes = [100000.0, 97500.0, 95000.0, 92500.0];
      for (var i = 4; i < 8; i++) {
        final c = results[i].contract!;
        expect(c.asset, CryptoAsset.btc);
        expect(c.type, ContractType.touchUp);
        expect(c.comparison, ComparisonOperator.greaterThanOrEqual);
        expect(c.strike, expectedTouchStrikes[i - 4]);
        expect(c.observationStartUtc, DateTime.utc(2026, 11, 1, 4, 0));
        expect(c.expiryUtc, DateTime.utc(2026, 12, 1, 4, 59));
        expect(c.resolutionSymbol, 'BTCUSDT');
        expect(c.observationInterval, '1m');
        expect(c.eventSlug, 'what-price-will-bitcoin-hit-in-november-2026');
        expect(c.yesTokenId, markets[i].clobTokenIds[0]);
        expect(c.noTokenId, markets[i].clobTokenIds[1]);
      }
    });
  });

  group('Supported contract types, assets, and operators', () {
    test('parses ETH expiryAbove with summer EDT timestamp and >= override',
        () {
      final market = _buildMarket(
        id: 'eth-above-1',
        slug: 'ethereum-above-3k-on-july-15-2026',
        eventSlug: 'ethereum-above-on-july-15-2026',
        question: 'Will the price of Ethereum be above \$3,000 on July 15?',
        resolutionSource: 'https://www.binance.com/en/trade/ETH_USDT',
        description:
            'This market will resolve to "Yes" if the Binance 1 minute candle '
            'for ETH/USDT closing at 12:00 in the ET timezone (noon) on the '
            'date specified in the title has a final "Close" price equal to or '
            'greater than the price specified in the title. Otherwise, this '
            'market will resolve to "No".\n\nThe resolution source is Binance '
            'at https://www.binance.com/en/trade/ETH_USDT with "1m" selected.',
      );

      final res = contractParser.parse(market);
      expect(res.isSupported, isTrue, reason: res.rejectionReason);
      final c = res.contract!;
      expect(c.asset, CryptoAsset.eth);
      expect(c.type, ContractType.expiryAbove);
      expect(c.comparison, ComparisonOperator.greaterThanOrEqual);
      expect(c.strike, 3000.0);
      expect(c.observationStartUtc, isNull);
      expect(c.expiryUtc, DateTime.utc(2026, 7, 15, 16, 0));
      expect(c.resolutionSymbol, 'ETHUSDT');
      expect(c.observationInterval, '1m');
    });

    test('parses BTC and ETH expiryBelow with < and <= operators', () {
      final btcBelow = _buildMarket(
        id: 'btc-below-1',
        slug: 'bitcoin-below-52k-on-november-30-2026',
        question: 'Will the price of Bitcoin be below \$52,000 on November 30?',
        description:
            'This market will resolve to "Yes" if the Binance 1 minute candle '
            'for BTC/USDT closing at 12:00 in the ET timezone (noon) on the '
            'date specified in the title has a final "Close" price lower than '
            'the price specified in the title. Otherwise, resolve to "No".\n'
            'Source: https://www.binance.com/en/trade/BTC_USDT ("1m").',
      );
      final btcRes = contractParser.parse(btcBelow);
      expect(btcRes.isSupported, isTrue, reason: btcRes.rejectionReason);
      expect(btcRes.contract!.type, ContractType.expiryBelow);
      expect(btcRes.contract!.comparison, ComparisonOperator.lessThan);
      expect(btcRes.contract!.expiryUtc, DateTime.utc(2026, 11, 30, 17, 0));

      final ethBelowLte = _buildMarket(
        id: 'eth-below-1',
        slug: 'eth-under-2pt5k-july-15-2026',
        eventSlug: 'eth-below-2026',
        question: 'Will ETH be under \$2.5K on July 15, 2026?',
        resolutionSource: 'https://www.binance.com/en/trade/ETH_USDT',
        description:
            'Resolves "Yes" if the Binance 1m candle for ETHUSDT closing at '
            '12:00 PM ET on July 15, 2026 has a final "Close" price equal to '
            'or less than \$2,500. Otherwise "No".\n'
            'Source: https://www.binance.com/en/trade/ETH_USDT.',
      );
      final ethRes = contractParser.parse(ethBelowLte);
      expect(ethRes.isSupported, isTrue, reason: ethRes.rejectionReason);
      expect(ethRes.contract!.asset, CryptoAsset.eth);
      expect(ethRes.contract!.type, ContractType.expiryBelow);
      expect(ethRes.contract!.comparison, ComparisonOperator.lessThanOrEqual);
      expect(ethRes.contract!.strike, 2500.0);
      expect(ethRes.contract!.expiryUtc, DateTime.utc(2026, 7, 15, 16, 0));
    });

    test('parses touchDown from "dip to" and from "reach" + Low <= in rules',
        () {
      // Explicit "dip to" monthly touchDown
      final dipMarket = _buildMarket(
        id: 'btc-dip-50k',
        slug: 'will-bitcoin-dip-to-50k-in-november-2026',
        eventSlug: 'what-price-will-bitcoin-hit-in-november-2026',
        question: 'Will Bitcoin dip to \$50,000 in November?',
        description:
            'This market will immediately resolve to "Yes" if any Binance 1 '
            'minute candle for BTC/USDT during the month specified in the '
            'title (from 00:00 AM ET on the first day to 11:59 PM ET on the '
            'last), has a final Low price equal to or less than the price '
            'specified in the title. Otherwise, this market will resolve to '
            '"No".\nSource: https://www.binance.com/en/trade/BTC_USDT ("1m").',
      );
      final dipRes = contractParser.parse(dipMarket);
      expect(dipRes.isSupported, isTrue, reason: dipRes.rejectionReason);
      expect(dipRes.contract!.type, ContractType.touchDown);
      expect(dipRes.contract!.comparison, ComparisonOperator.lessThanOrEqual);
      expect(dipRes.contract!.strike, 50000.0);
      expect(
        dipRes.contract!.observationStartUtc,
        DateTime.utc(2026, 11, 1, 4, 0),
      );
      expect(dipRes.contract!.expiryUtc, DateTime.utc(2026, 12, 1, 4, 59));

      // "reach" in title overridden by Low <= in individual resolution rules
      final reachLowMarket = _buildMarket(
        id: 'eth-reach-low',
        slug: 'will-eth-reach-2k-in-july-2026',
        eventSlug: 'what-price-will-eth-hit-in-july-2026',
        question: 'Will Ethereum reach \$2,000 in July?',
        resolutionSource: 'https://www.binance.com/en/trade/ETH_USDT',
        description:
            'This market will immediately resolve to "Yes" if any Binance 1 '
            'minute candle for ETH/USDT during the month specified in the '
            'title (from 00:00 AM ET on the first day to 11:59 PM ET on the '
            'last), has a final Low price at most the price specified in the '
            'title. Otherwise, this market will resolve to "No".\n'
            'Source: https://www.binance.com/en/trade/ETH_USDT ("1m").',
      );
      final reachLowRes = contractParser.parse(reachLowMarket);
      expect(
        reachLowRes.isSupported,
        isTrue,
        reason: reachLowRes.rejectionReason,
      );
      expect(reachLowRes.contract!.asset, CryptoAsset.eth);
      expect(reachLowRes.contract!.type, ContractType.touchDown);
      expect(
        reachLowRes.contract!.comparison,
        ComparisonOperator.lessThanOrEqual,
      );
      expect(
        reachLowRes.contract!.observationStartUtc,
        DateTime.utc(2026, 7, 1, 4, 0),
      );
      expect(reachLowRes.contract!.expiryUtc, DateTime.utc(2026, 8, 1, 3, 59));
    });

    test('parses touchUp with explicit observation window', () {
      final market = _buildMarket(
        id: 'btc-touch-window',
        slug: 'btc-hit-110k-july-window',
        eventSlug: 'btc-july-window',
        question: 'Will Bitcoin hit \$110,000 by July 15, 2026?',
        description:
            'This market will immediately resolve to "Yes" if any Binance 1m '
            'candle for BTC/USDT from July 1, 2026 at 00:00 AM ET to July 15, '
            '2026 at 12:00 PM ET has a final High price strictly greater than '
            '\$110,000. Otherwise, this market will resolve to "No".\n'
            'Source: https://www.binance.com/en/trade/BTC_USDT.',
      );
      final res = contractParser.parse(market);
      expect(res.isSupported, isTrue, reason: res.rejectionReason);
      expect(res.contract!.type, ContractType.touchUp);
      expect(res.contract!.comparison, ComparisonOperator.greaterThan);
      expect(
        res.contract!.observationStartUtc,
        DateTime.utc(2026, 7, 1, 4, 0),
      );
      expect(res.contract!.expiryUtc, DateTime.utc(2026, 7, 15, 16, 0));
    });

    test('parses strictly greater / at least comparison operators', () {
      final atLeastMarket = _buildMarket(
        slug: 'btc-at-least-60k-nov-30-2026',
        question: 'Will Bitcoin be at least \$60,000 on November 30, 2026?',
        description:
            'Resolves "Yes" if the Binance 1 minute candle for BTC/USDT '
            'closing at 12:00 ET on the date specified in the title has a '
            'final "Close" price at least \$60,000.\n'
            'Source: https://www.binance.com/en/trade/BTC_USDT.',
      );
      final res = contractParser.parse(atLeastMarket);
      expect(res.isSupported, isTrue, reason: res.rejectionReason);
      expect(res.contract!.comparison, ComparisonOperator.greaterThanOrEqual);
    });

    test('associates yesTokenId and noTokenId by outcome label, not position',
        () {
      final reversed = _buildMarket(
        outcomes: const [' No ', ' YES '],
        clobTokenIds: const ['token-no-999', 'token-yes-111'],
      );
      final res = contractParser.parse(reversed);
      expect(res.isSupported, isTrue, reason: res.rejectionReason);
      expect(res.contract!.yesTokenId, 'token-yes-111');
      expect(res.contract!.noTokenId, 'token-no-999');
    });
  });

  group('Strike normalization and date-before-strike handling', () {
    test('normalizes \$62,500, \$62.5k, \$2.5K, \$1.2M, and date before strike',
        () {
      final cases = [
        (
          q: 'Will Bitcoin be above \$62,500 on November 30, 2026?',
          asset: CryptoAsset.btc,
          pair: 'BTC_USDT',
          expected: 62500.0,
        ),
        (
          q: 'On November 30, 2026 at 12:00 ET, will Bitcoin be above \$62.5k?',
          asset: CryptoAsset.btc,
          pair: 'BTC_USDT',
          expected: 62500.0,
        ),
        (
          q: 'On July 15, 2026, will Ethereum be above \$2.5K?',
          asset: CryptoAsset.eth,
          pair: 'ETH_USDT',
          expected: 2500.0,
        ),
        (
          q: 'Will Bitcoin reach \$1.2M in November 2026?',
          asset: CryptoAsset.btc,
          pair: 'BTC_USDT',
          expected: 1200000.0,
        ),
      ];

      for (final c in cases) {
        final isTouch = c.q.contains('reach');
        final market = _buildMarket(
          question: c.q,
          slug: '${c.asset.name}-strike-test-2026',
          eventSlug: '${c.asset.name}-event-2026',
          resolutionSource: 'https://www.binance.com/en/trade/${c.pair}',
          description: isTouch
              ? 'This market will immediately resolve to "Yes" if any Binance '
                  '1 minute candle for ${c.asset.symbol}/USDT during the month '
                  'specified in the title (from 00:00 AM ET on the first day '
                  'to 11:59 PM ET on the last), has a final High price equal '
                  'to or greater than the price specified in the title.\n'
                  'Source: https://www.binance.com/en/trade/${c.pair} ("1m").'
              : 'This market will resolve to "Yes" if the Binance 1 minute '
                  'candle for ${c.asset.symbol}/USDT closing at 12:00 ET on '
                  'the date specified in the title has a final "Close" price '
                  'higher than the price specified in the title.\n'
                  'Source: https://www.binance.com/en/trade/${c.pair} ("1m").',
        );
        final res = contractParser.parse(market);
        expect(res.isSupported, isTrue,
            reason: '${c.q}: ${res.rejectionReason}');
        expect(res.contract!.strike, c.expected);
      }
    });
  });

  group('DST fail-closed behavior in ContractParser', () {
    test('rejects spring-forward gap and fall-back fold observation deadlines',
        () {
      final springGap = _buildMarket(
        slug: 'btc-gap-2026-03-08',
        question: 'Will Bitcoin be above \$70,000 on March 8, 2026?',
        description:
            'Resolves "Yes" if the Binance 1 minute candle for BTC/USDT '
            'closing at 02:30 AM ET on March 8, 2026 has a final "Close" price '
            'higher than \$70,000.\n'
            'Source: https://www.binance.com/en/trade/BTC_USDT ("1m").',
      );
      final gapRes = contractParser.parse(springGap);
      expect(gapRes.isSupported, isFalse);
      expect(gapRes.qualityFlags, contains(QualityFlag.ambiguousRules));

      final fallFold = _buildMarket(
        slug: 'btc-fold-2026-11-01',
        question: 'Will Bitcoin be above \$70,000 on November 1, 2026?',
        description:
            'Resolves "Yes" if the Binance 1 minute candle for BTC/USDT '
            'closing at 01:30 AM ET on November 1, 2026 has a final "Close" '
            'price higher than \$70,000.\n'
            'Source: https://www.binance.com/en/trade/BTC_USDT ("1m").',
      );
      final foldRes = contractParser.parse(fallFold);
      expect(foldRes.isSupported, isFalse);
      expect(foldRes.qualityFlags, contains(QualityFlag.ambiguousRules));
    });
  });

  group('Explicit rejections', () {
    test('rejects 5-minute and 15-minute Up or Down markets', () {
      final upDown5m = _buildMarket(
        slug: 'btc-up-or-down-5m-2026-11-30',
        eventSlug: 'btc-up-or-down-5m',
        question: 'Bitcoin Up or Down - 5 minutes?',
        outcomes: const ['Up', 'Down'],
        description: 'Resolves Up if BTC/USDT 5m close is higher than open at '
            'https://www.binance.com/en/trade/BTC_USDT.',
      );
      expect(contractParser.parse(upDown5m).isSupported, isFalse);

      final upDown15m = _buildMarket(
        slug: 'eth-15-minute-up-or-down',
        question: 'Will ETH go up or down in the next 15 minutes?',
        description:
            'Resolves Yes if Binance 15m candle for ETH/USDT closes higher.',
      );
      expect(contractParser.parse(upDown15m).isSupported, isFalse);
    });

    test('rejects range markets and multi-strike questions', () {
      final rangeMarket = _buildMarket(
        slug: 'bitcoin-between-60k-and-65k-on-november-30-2026',
        question:
            'Will the price of Bitcoin be between \$60,000 and \$65,000 on November 30?',
      );
      final rangeRes = contractParser.parse(rangeMarket);
      expect(rangeRes.isSupported, isFalse);
      expect(rangeRes.qualityFlags, contains(QualityFlag.ambiguousRules));

      final multiStrike = _buildMarket(
        question:
            'Will Bitcoin hit \$90,000 or \$100,000 on November 30, 2026?',
      );
      final multiRes = contractParser.parse(multiStrike);
      expect(multiRes.isSupported, isFalse);
      expect(multiRes.qualityFlags, contains(QualityFlag.ambiguousRules));
    });

    test('rejects multi-asset and non-BTC/ETH markets', () {
      final btcVsEth = _buildMarket(
        slug: 'will-btc-outperform-eth-in-november-2026',
        question: 'Will BTC outperform ETH in November 2026?',
      );
      expect(contractParser.parse(btcVsEth).isSupported, isFalse);

      final solMarket = _buildMarket(
        slug: 'solana-above-200-nov-30-2026',
        question: 'Will Solana be above \$200 on November 30, 2026?',
        resolutionSource: 'https://www.binance.com/en/trade/SOL_USDT',
        description:
            'Resolves Yes if Binance 1m SOL/USDT close at 12:00 ET is higher '
            'than \$200.',
      );
      expect(contractParser.parse(solMarket).isSupported, isFalse);

      final bchMarket = _buildMarket(
        slug: 'bitcoin-cash-above-500-nov-30-2026',
        question: 'Will Bitcoin Cash be above \$500 on November 30, 2026?',
      );
      expect(contractParser.parse(bchMarket).isSupported, isFalse);
    });

    test('rejects unsupported resolution sources and intervals', () {
      final coinbase = _buildMarket(
        resolutionSource: 'https://www.coinbase.com/advanced-trade/BTC-USD',
        description:
            'This market will resolve to "Yes" if Coinbase 1 minute candle '
            'for BTC-USD closing at 12:00 ET on November 30, 2026 is higher '
            'than \$62,500.',
      );
      final cbRes = contractParser.parse(coinbase);
      expect(cbRes.isSupported, isFalse);
      expect(
        cbRes.qualityFlags,
        contains(QualityFlag.unsupportedResolutionSource),
      );

      final chainlink = _buildMarket(
        resolutionSource: 'https://data.chain.link/streams/btc-usd',
        description:
            'This market resolves using the Chainlink BTC/USD data stream at '
            '12:00 ET on November 30, 2026.',
      );
      final clRes = contractParser.parse(chainlink);
      expect(clRes.isSupported, isFalse);
      expect(
        clRes.qualityFlags,
        contains(QualityFlag.unsupportedResolutionSource),
      );

      final binanceUs = _buildMarket(
        resolutionSource: 'https://www.binance.us/trade/BTC_USD',
        description:
            'Resolves Yes if Binance.US 1 minute candle for BTC/USD closing at '
            '12:00 ET is higher than \$62,500.',
      );
      final busRes = contractParser.parse(binanceUs);
      expect(busRes.isSupported, isFalse);
      expect(
        busRes.qualityFlags,
        contains(QualityFlag.unsupportedResolutionSource),
      );

      final wrongPair = _buildMarket(
        resolutionSource: 'https://www.binance.com/en/trade/BTC_USDC',
        description:
            'Resolves Yes if Binance 1 minute candle for BTC/USDC closing at '
            '12:00 ET on November 30, 2026 at '
            'https://www.binance.com/en/trade/BTC_USDC is higher than \$62,500.',
      );
      final pairRes = contractParser.parse(wrongPair);
      expect(pairRes.isSupported, isFalse);
      expect(
        pairRes.qualityFlags,
        contains(QualityFlag.unsupportedResolutionSource),
      );

      final wrongInterval = _buildMarket(
        description:
            'Resolves Yes if the Binance 1h candle for BTC/USDT closing at '
            '12:00 ET on November 30, 2026 at '
            'https://www.binance.com/en/trade/BTC_USDT is higher than \$62,500.',
      );
      final intRes = contractParser.parse(wrongInterval);
      expect(intRes.isSupported, isFalse);
      expect(
        intRes.qualityFlags,
        contains(QualityFlag.unsupportedResolutionSource),
      );
    });

    test('rejects conflicting rules across question and description', () {
      // Question says above, rules say lower than
      final dirConflict = _buildMarket(
        question: 'Will Bitcoin be above \$62,500 on November 30, 2026?',
        description:
            'Resolves "Yes" if the Binance 1 minute candle for BTC/USDT '
            'closing at 12:00 ET on the date specified in the title has a '
            'final "Close" price lower than \$62,500.\n'
            'Source: https://www.binance.com/en/trade/BTC_USDT.',
      );
      final dirRes = contractParser.parse(dirConflict);
      expect(dirRes.isSupported, isFalse);
      expect(dirRes.qualityFlags, contains(QualityFlag.ambiguousRules));

      // Question says Bitcoin, rules say ETH/USDT
      final assetConflict = _buildMarket(
        question: 'Will Bitcoin be above \$62,500 on November 30, 2026?',
        description:
            'Resolves "Yes" if the Binance 1 minute candle for ETH/USDT '
            'closing at 12:00 ET on the date specified in the title has a '
            'final "Close" price higher than \$62,500.\n'
            'Source: https://www.binance.com/en/trade/ETH_USDT.',
      );
      expect(contractParser.parse(assetConflict).isSupported, isFalse);

      // Question says 4:00 PM ET, rules say 12:00 ET
      final timeConflict = _buildMarket(
        question:
            'Will Bitcoin be above \$62,500 at 4:00 PM ET on November 30, 2026?',
      );
      expect(contractParser.parse(timeConflict).isSupported, isFalse);

      // Question says $62,500, rules say $65,000
      final strikeConflict = _buildMarket(
        question: 'Will Bitcoin be above \$62,500 on November 30, 2026?',
        description:
            'Resolves "Yes" if the Binance 1 minute candle for BTC/USDT '
            'closing at 12:00 ET on the date specified in the title has a '
            'final "Close" price higher than \$65,000.\n'
            'Source: https://www.binance.com/en/trade/BTC_USDT.',
      );
      expect(contractParser.parse(strikeConflict).isSupported, isFalse);

      // Touch High with <= is unsupportedTouchDirection
      final badTouchDir = _buildMarket(
        question: 'Will Bitcoin reach \$100,000 in November 2026?',
        description:
            'Resolves "Yes" if any Binance 1 minute candle for BTC/USDT '
            'during the month specified in the title (from 00:00 AM ET on the '
            'first day to 11:59 PM ET on the last), has a final High price '
            'equal to or less than \$100,000.\n'
            'Source: https://www.binance.com/en/trade/BTC_USDT.',
      );
      final touchDirRes = contractParser.parse(badTouchDir);
      expect(touchDirRes.isSupported, isFalse);
      expect(
        touchDirRes.qualityFlags,
        contains(QualityFlag.unsupportedTouchDirection),
      );
    });

    test('rejects missing observation deadline and missing observationStartUtc',
        () {
      // Missing time-of-day even when administrative endDate is set
      final missingTime = _buildMarket(
        endDate: DateTime.utc(2026, 11, 30, 17, 0),
        question: 'Will Bitcoin be above \$62,500 on November 30, 2026?',
        description:
            'Resolves "Yes" if the Binance 1 minute candle for BTC/USDT on '
            'November 30, 2026 has a final "Close" price higher than \$62,500.\n'
            'Source: https://www.binance.com/en/trade/BTC_USDT.',
      );
      final missingTimeRes = contractParser.parse(missingTime);
      expect(missingTimeRes.isSupported, isFalse);
      expect(missingTimeRes.qualityFlags, contains(QualityFlag.missingExpiry));

      // Missing year everywhere
      final missingYear = _buildMarket(
        slug: 'bitcoin-above-62k-november-30',
        eventSlug: 'bitcoin-above-november-30',
        startDate: null,
        endDate: null,
      );
      final missingYearRes = contractParser.parse(missingYear);
      expect(missingYearRes.isSupported, isFalse);
      expect(missingYearRes.qualityFlags, contains(QualityFlag.missingExpiry));

      // Touch market missing observationStartUtc
      final touchMissingStart = _buildMarket(
        slug: 'will-bitcoin-reach-100k-by-november-30-2026',
        question: 'Will Bitcoin reach \$100,000 by November 30, 2026?',
        description:
            'Resolves "Yes" if any Binance 1 minute candle for BTC/USDT prior '
            'to November 30, 2026 at 12:00 ET has a final High price equal to '
            'or greater than \$100,000.\n'
            'Source: https://www.binance.com/en/trade/BTC_USDT.',
      );
      final touchStartRes = contractParser.parse(touchMissingStart);
      expect(touchStartRes.isSupported, isFalse);
      expect(
        touchStartRes.qualityFlags,
        contains(QualityFlag.missingObservationStart),
      );
    });

    test('rejects missing or invalid Yes/No token IDs', () {
      final emptyTokens = _buildMarket(clobTokenIds: const []);
      expect(contractParser.parse(emptyTokens).isSupported, isFalse);

      final missingNo = _buildMarket(
        outcomes: const ['Yes', 'Maybe'],
        clobTokenIds: const ['tok-1', 'tok-2'],
      );
      expect(contractParser.parse(missingNo).isSupported, isFalse);

      final duplicateToken = _buildMarket(
        clobTokenIds: const ['same-tok', 'same-tok'],
      );
      expect(contractParser.parse(duplicateToken).isSupported, isFalse);
    });
  });
}
