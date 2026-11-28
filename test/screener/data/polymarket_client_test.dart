import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:options_tools/screener/data/http_transport.dart';
import 'package:options_tools/screener/data/polymarket_client.dart';
import 'package:options_tools/screener/data/polymarket_dto.dart';
import 'package:options_tools/screener/providers.dart';
import 'package:test/test.dart';

String _readFixture(String relativePath) {
  final file = File('test/screener/fixtures/polymarket/$relativePath');
  if (!file.existsSync()) {
    throw StateError('Missing fixture: ${file.path}');
  }
  return file.readAsStringSync();
}

void main() {
  final fixedNow = DateTime.utc(2026, 11, 28, 14, 30, 0);
  final fixedClock = FixedClock(fixedNow);

  late List<Map<String, Object?>> gammaFixture;
  late Map<String, Map<String, Object?>> clobFixture;

  setUpAll(() {
    final rawGamma =
        jsonDecode(_readFixture('gamma_markets_sample.json')) as List<Object?>;
    gammaFixture = rawGamma
        .map((e) => Map<String, Object?>.from(e as Map))
        .toList(growable: false);

    final rawClob = jsonDecode(_readFixture('clob_books_sample.json'))
        as Map<String, Object?>;
    clobFixture = rawClob.map(
      (key, value) => MapEntry(key, Map<String, Object?>.from(value as Map)),
    );
  });

  group('PolymarketDto', () {
    test('parses real Gamma fixture with JSON-encoded outcomes and token IDs',
        () {
      final first = PolymarketDto.parseGammaMarket(gammaFixture.first);

      expect(first.id, '7288606');
      expect(
        first.conditionId,
        '0x9246a59943972ab33780ca4a491f3c8d8e51ae46828c7f2f466b017e56c70db4',
      );
      expect(first.slug, 'bitcoin-above-52k-on-november-30-2026');
      expect(first.eventSlug, 'bitcoin-above-on-november-30-2026');
      expect(first.outcomes, ['Yes', 'No']);
      expect(first.clobTokenIds, hasLength(2));
      expect(first.active, isTrue);
      expect(first.closed, isFalse);
      expect(first.enableOrderBook, isTrue);
      expect(first.feesEnabled, isTrue);
      expect(first.feeType, 'crypto_fees_v2');
      expect(first.endDate, DateTime.utc(2026, 11, 30, 17, 0, 0));

      final tokens = PolymarketDto.extractYesNoTokenIdsFromMarket(first);
      expect(tokens, isNotNull);
      expect(
        tokens!.yesTokenId,
        '35609891426893885102732068031693780454029189376841355599307732059761345386709',
      );
      expect(
        tokens.noTokenId,
        '12034807194346148309696657980238163570262456932108506679587336061989320211810',
      );
    });

    test('supports JSON-array fields as well as JSON-encoded strings', () {
      final marketMap = Map<String, Object?>.from(gammaFixture.first)
        ..['outcomes'] = ['Yes', 'No']
        ..['clobTokenIds'] = ['tok-yes', 'tok-no'];

      final parsed = PolymarketDto.parseGammaMarket(marketMap);
      expect(parsed.outcomes, ['Yes', 'No']);
      expect(parsed.clobTokenIds, ['tok-yes', 'tok-no']);

      final tokens = PolymarketDto.extractYesNoTokenIdsFromMarket(parsed);
      expect(tokens, isNotNull);
      expect(tokens!.yesTokenId, 'tok-yes');
      expect(tokens.noTokenId, 'tok-no');
    });

    test('maps reversed ["No", "Yes"] outcome labels without assuming index',
        () {
      final reversedJson = Map<String, Object?>.from(gammaFixture.first)
        ..['outcomes'] = '["No", "Yes"]'
        ..['clobTokenIds'] = '["token-no-999", "token-yes-111"]';

      final parsed = PolymarketDto.parseGammaMarket(reversedJson);
      final tokens = PolymarketDto.extractYesNoTokenIdsFromMarket(parsed);
      expect(tokens, isNotNull);
      expect(tokens!.yesTokenId, 'token-yes-111');
      expect(tokens.noTokenId, 'token-no-999');

      final mixedCase = PolymarketDto.extractYesNoTokenIds(
        [' NO ', 'yes'],
        ['n-tok', 'y-tok'],
      );
      expect(mixedCase, isNotNull);
      expect(mixedCase!.yesTokenId, 'y-tok');
      expect(mixedCase.noTokenId, 'n-tok');

      // Non-binary or malformed labels fail closed.
      expect(
        PolymarketDto.extractYesNoTokenIds(['Up', 'Down'], ['t1', 't2']),
        isNull,
      );
      expect(
        PolymarketDto.extractYesNoTokenIds(['Yes', 'Yes'], ['t1', 't2']),
        isNull,
      );
      expect(
        PolymarketDto.extractYesNoTokenIds(['Yes', 'No'], ['same', 'same']),
        isNull,
      );
      expect(
        PolymarketDto.extractYesNoTokenIds(['Yes'], ['t1']),
        isNull,
      );
    });

    test(
        'parses verified fee schedules and fails closed when missing/malformed',
        () {
      final withFees = PolymarketDto.parseGammaMarket(gammaFixture.first);
      final schedule = PolymarketDto.parseFeeSchedule(withFees);
      expect(schedule, isNotNull);
      expect(schedule!.feesEnabled, isTrue);
      expect(schedule.isZeroVerified, isFalse);
      expect(schedule.feeType, 'crypto_fees_v2');
      expect(schedule.rate, closeTo(0.01, 1e-12));
      expect(schedule.exponent, closeTo(1.0, 1e-12));
      expect(schedule.takerOnly, isTrue);
      expect(schedule.rebateRate, closeTo(0.2, 1e-12));

      // feesEnabled == false => zero-verified.
      final zeroFeeMarket = PolymarketDto.parseGammaMarket(
        Map<String, Object?>.from(gammaFixture.first)
          ..['feesEnabled'] = false
          ..['feeSchedule'] = null,
      );
      final zeroSchedule = PolymarketDto.parseFeeSchedule(zeroFeeMarket);
      expect(zeroSchedule, isNotNull);
      expect(zeroSchedule!.feesEnabled, isFalse);
      expect(zeroSchedule.isZeroVerified, isTrue);
      expect(zeroSchedule.rate, 0.0);

      // feesEnabled == true + missing feeSchedule => null (never invent zero).
      final missingScheduleMarket = PolymarketDto.parseGammaMarket(
        Map<String, Object?>.from(gammaFixture.first)
          ..['feesEnabled'] = true
          ..['feeSchedule'] = null,
      );
      expect(PolymarketDto.parseFeeSchedule(missingScheduleMarket), isNull);

      // feesEnabled == true + malformed feeSchedule => null.
      final malformedScheduleMarket = PolymarketDto.parseGammaMarket(
        Map<String, Object?>.from(gammaFixture.first)
          ..['feesEnabled'] = true
          ..['feeSchedule'] = {'rate': 'not-a-number', 'exponent': 1},
      );
      expect(PolymarketDto.parseFeeSchedule(malformedScheduleMarket), isNull);

      // feesEnabled == null => null.
      final unknownFeesMarket = PolymarketDto.parseGammaMarket(
        Map<String, Object?>.from(gammaFixture.first)
          ..['feesEnabled'] = null
          ..['feeSchedule'] = null,
      );
      expect(PolymarketDto.parseFeeSchedule(unknownFeesMarket), isNull);
    });

    test('parses real CLOB order books with proper sorting and timestamps', () {
      const yesTokenId =
          '35609891426893885102732068031693780454029189376841355599307732059761345386709';
      const noTokenId =
          '12034807194346148309696657980238163570262456932108506679587336061989320211810';

      final yesBook = PolymarketDto.parseOrderBook(
        clobFixture[yesTokenId]!,
        tokenId: yesTokenId,
        receivedAtUtc: fixedNow,
      );
      expect(yesBook.tokenId, yesTokenId);
      expect(
        yesBook.exchangeTimestampUtc,
        DateTime.fromMillisecondsSinceEpoch(1795875982201, isUtc: true),
      );
      expect(yesBook.receivedAtUtc, fixedNow);
      expect(yesBook.tickSize, closeTo(0.001, 1e-12));
      expect(yesBook.minimumOrderSize, closeTo(5.0, 1e-12));
      expect(yesBook.bestBid, closeTo(0.985, 1e-12));
      expect(yesBook.bestAsk, closeTo(0.989, 1e-12));
      expect(yesBook.isCrossed, isFalse);
      expect(yesBook.isValid, isTrue);

      // Bids strictly non-increasing, asks strictly non-decreasing.
      for (var i = 1; i < yesBook.bids.length; i++) {
        expect(yesBook.bids[i].price,
            lessThanOrEqualTo(yesBook.bids[i - 1].price));
      }
      for (var i = 1; i < yesBook.asks.length; i++) {
        expect(
          yesBook.asks[i].price,
          greaterThanOrEqualTo(yesBook.asks[i - 1].price),
        );
      }

      final noBook = PolymarketDto.parseOrderBook(
        clobFixture[noTokenId]!,
        tokenId: noTokenId,
        receivedAtUtc: fixedNow,
      );
      expect(noBook.bestBid, closeTo(0.011, 1e-12));
      expect(noBook.bestAsk, closeTo(0.015, 1e-12));
      expect(noBook.isValid, isTrue);
    });

    test('handles numeric order book fields, empty books, and crossed books',
        () {
      // Numeric (non-string) fields.
      final numericBook = PolymarketDto.parseOrderBook(
        <String, Object?>{
          'asset_id': 'tok-1',
          'timestamp': 1795875982201,
          'bids': [
            {'price': 0.40, 'size': 100},
            {'price': 0.45, 'size': 50.5},
          ],
          'asks': [
            {'price': 0.52, 'size': 200},
            {'price': 0.48, 'size': 75},
          ],
          'tick_size': 0.01,
          'min_order_size': 5,
        },
        tokenId: 'tok-1',
        receivedAtUtc: fixedNow,
      );
      expect(numericBook.bestBid, 0.45);
      expect(numericBook.bestAsk, 0.48);
      expect(numericBook.tickSize, 0.01);
      expect(numericBook.minimumOrderSize, 5.0);

      // Empty order book.
      final emptyBook = PolymarketDto.parseOrderBook(
        <String, Object?>{
          'asset_id': 'tok-empty',
          'bids': const <Object?>[],
          'asks': const <Object?>[],
        },
        tokenId: 'tok-empty',
        receivedAtUtc: fixedNow,
      );
      expect(emptyBook.bids, isEmpty);
      expect(emptyBook.asks, isEmpty);
      expect(emptyBook.bestBid, isNull);
      expect(emptyBook.bestAsk, isNull);
      expect(emptyBook.isCrossed, isFalse);
      expect(emptyBook.isValid, isFalse);

      // Crossed book is preserved without swapping and flagged via isCrossed.
      final crossedBook = PolymarketDto.parseOrderBook(
        <String, Object?>{
          'asset_id': 'tok-crossed',
          'bids': [
            {'price': '0.62', 'size': '100'},
          ],
          'asks': [
            {'price': '0.58', 'size': '100'},
          ],
        },
        tokenId: 'tok-crossed',
        receivedAtUtc: fixedNow,
      );
      expect(crossedBook.bestBid, closeTo(0.62, 1e-12));
      expect(crossedBook.bestAsk, closeTo(0.58, 1e-12));
      expect(crossedBook.isCrossed, isTrue);
      expect(crossedBook.isValid, isFalse);
    });

    test('rejects malformed order book levels and mismatched asset_id', () {
      expect(
        () => PolymarketDto.parseOrderBook(
          <String, Object?>{
            'asset_id': 'wrong-token',
            'bids': const <Object?>[],
            'asks': const <Object?>[],
          },
          tokenId: 'expected-token',
          receivedAtUtc: fixedNow,
        ),
        throwsFormatException,
      );

      expect(
        () => PolymarketDto.parseOrderBook(
          <String, Object?>{
            'bids': [
              {'price': '1.25', 'size': '10'},
            ],
            'asks': const <Object?>[],
          },
          tokenId: 'tok-1',
          receivedAtUtc: fixedNow,
        ),
        throwsFormatException,
      );

      expect(
        () => PolymarketDto.parseOrderBook(
          <String, Object?>{
            'bids': [
              {'price': '0.50', 'size': '0'},
            ],
            'asks': const <Object?>[],
          },
          tokenId: 'tok-1',
          receivedAtUtc: fixedNow,
        ),
        throwsFormatException,
      );

      expect(
        () => PolymarketDto.parseOrderBook(
          <String, Object?>{
            'bids': const <Object?>[],
            'asks': [
              {'price': 'abc', 'size': '10'},
            ],
          },
          tokenId: 'tok-1',
          receivedAtUtc: fixedNow,
        ),
        throwsFormatException,
      );
    });
  });

  group('PolymarketClient', () {
    test(
        'paginates until page < limit, deduplicates by conditionId, and caches fee schedules',
        () async {
      final requestedOffsets = <String>[];

      // Build 3 pages with pageSize = 3 from the 7 fixture items + 1 duplicate.
      final duplicateFirst = Map<String, Object?>.from(gammaFixture.first)
        ..['id'] = 'duplicate-id-ignored';
      final inactiveMarket = Map<String, Object?>.from(gammaFixture[1])
        ..['conditionId'] = '0xinactive'
        ..['active'] = false;
      final noOrderBookMarket = Map<String, Object?>.from(gammaFixture[2])
        ..['conditionId'] = '0xnoorderbook'
        ..['enableOrderBook'] = false;
      final zeroFeeMarket = Map<String, Object?>.from(gammaFixture[3])
        ..['conditionId'] = '0xzerofee'
        ..['feesEnabled'] = false
        ..['feeSchedule'] = null;
      final missingFeeMarket = Map<String, Object?>.from(gammaFixture[4])
        ..['conditionId'] = '0xmissingfee'
        ..['feesEnabled'] = true
        ..['feeSchedule'] = null;

      final allItems = <Map<String, Object?>>[
        gammaFixture[0],
        gammaFixture[1],
        duplicateFirst,
        inactiveMarket,
        noOrderBookMarket,
        zeroFeeMarket,
        missingFeeMarket,
      ];

      final mockHttp = MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.path, '/markets');
        expect(request.url.queryParameters['closed'], 'false');
        expect(request.url.queryParameters['active'], 'true');
        final limit = int.parse(request.url.queryParameters['limit']!);
        final offset = int.parse(request.url.queryParameters['offset']!);
        requestedOffsets.add('$offset');

        final slice = allItems.skip(offset).take(limit).toList();
        return http.Response.bytes(
          utf8.encode(jsonEncode(slice)),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final transport = HttpTransport(
        client: mockHttp,
        clock: fixedClock,
        delay: (_) async {},
      );
      final client = PolymarketClient(
        transport: transport,
        clock: fixedClock,
        pageSize: 3,
      );

      final markets = await client.discoverMarkets(
        DateTime.utc(2026, 11, 28),
        DateTime.utc(2026, 12, 20),
      );

      // 7 items with pageSize=3 => offsets 0 (3), 3 (3), 6 (1 < 3 => stop).
      expect(requestedOffsets, ['0', '3', '6']);
      // 7 items minus 1 duplicate, 1 inactive, 1 enableOrderBook=false => 4.
      expect(markets, hasLength(4));
      expect(
        markets.map((m) => m.conditionId).toList(),
        [
          gammaFixture[0]['conditionId'],
          gammaFixture[1]['conditionId'],
          '0xzerofee',
          '0xmissingfee',
        ],
      );

      // Verified fee schedule cached.
      final paidSchedule = await client.getFeeSchedule(
        gammaFixture[0]['conditionId'] as String,
      );
      expect(paidSchedule, isNotNull);
      expect(paidSchedule!.rate, closeTo(0.01, 1e-12));
      expect(paidSchedule.isZeroVerified, isFalse);

      // feesEnabled: false => zero-verified cached.
      final zeroSchedule = await client.getFeeSchedule('0xzerofee');
      expect(zeroSchedule, isNotNull);
      expect(zeroSchedule!.isZeroVerified, isTrue);
      expect(zeroSchedule.feesEnabled, isFalse);

      // feesEnabled: true with missing feeSchedule => remains null.
      expect(await client.getFeeSchedule('0xmissingfee'), isNull);

      // Unknown conditionId => null.
      expect(await client.getFeeSchedule('0xunknown'), isNull);
    });

    test('terminates pagination at maxPages safety cap', () async {
      var requests = 0;
      final mockHttp = MockClient((request) async {
        requests++;
        final offset = int.parse(request.url.queryParameters['offset']!);
        final page = List.generate(
          2,
          (i) => Map<String, Object?>.from(gammaFixture.first)
            ..['id'] = 'm-${offset + i}'
            ..['conditionId'] = '0xcond-${offset + i}',
        );
        return http.Response(jsonEncode(page), 200);
      });

      final client = PolymarketClient(
        transport: HttpTransport(client: mockHttp, clock: fixedClock),
        clock: fixedClock,
        pageSize: 2,
        maxPages: 3,
      );

      final markets = await client.discoverMarkets(
        DateTime.utc(2026, 11, 28),
        DateTime.utc(2026, 12, 20),
      );
      expect(requests, 3);
      expect(markets, hasLength(6));
    });

    test('fetches YES and NO order books independently via /book?token_id=...',
        () async {
      const yesTokenId =
          '35609891426893885102732068031693780454029189376841355599307732059761345386709';
      const noTokenId =
          '12034807194346148309696657980238163570262456932108506679587336061989320211810';
      final requestedTokenIds = <String>[];

      final mockHttp = MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.path, '/book');
        final tokenId = request.url.queryParameters['token_id']!;
        requestedTokenIds.add(tokenId);
        return http.Response(jsonEncode(clobFixture[tokenId]), 200);
      });

      final client = PolymarketClient(
        transport: HttpTransport(client: mockHttp, clock: fixedClock),
        clock: fixedClock,
      );

      final yesBook = await client.getOrderBook(yesTokenId);
      final noBook = await client.getOrderBook(noTokenId);

      expect(requestedTokenIds, [yesTokenId, noTokenId]);
      expect(yesBook.tokenId, yesTokenId);
      expect(noBook.tokenId, noTokenId);
      expect(yesBook.bestAsk, closeTo(0.989, 1e-12));
      expect(noBook.bestAsk, closeTo(0.015, 1e-12));
      expect(yesBook.receivedAtUtc, fixedNow);
      expect(noBook.receivedAtUtc, fixedNow);
    });
  });

  group('HttpTransport', () {
    test('retries 429 honoring Retry-After seconds and clamping to maxBackoff',
        () async {
      var attempts = 0;
      final recordedDelays = <Duration>[];

      final mockHttp = MockClient((request) async {
        attempts++;
        if (attempts == 1) {
          return http.Response(
            'rate limited',
            429,
            headers: {'Retry-After': '3'},
          );
        }
        if (attempts == 2) {
          return http.Response(
            'rate limited',
            429,
            headers: {'Retry-After': '120'},
          );
        }
        return http.Response('{"ok": true}', 200);
      });

      final transport = HttpTransport(
        client: mockHttp,
        clock: fixedClock,
        maxRetries: 2,
        maxBackoff: const Duration(seconds: 10),
        delay: (d) async => recordedDelays.add(d),
      );

      final result = await transport.getJsonObject(
        Uri.parse('https://gamma-api.polymarket.com/markets'),
      );
      expect(result['ok'], isTrue);
      expect(attempts, 3);
      expect(
        recordedDelays,
        [const Duration(seconds: 3), const Duration(seconds: 10)],
      );
    });

    test('retries 429 honoring Retry-After HTTP-date header', () async {
      var attempts = 0;
      final recordedDelays = <Duration>[];

      final mockHttp = MockClient((request) async {
        attempts++;
        if (attempts == 1) {
          return http.Response(
            'rate limited',
            429,
            // fixedNow is 2026-11-28 14:30:00 GMT => +4 seconds.
            headers: {'retry-after': 'Sat, 28 Nov 2026 14:30:04 GMT'},
          );
        }
        return http.Response('[]', 200);
      });

      final transport = HttpTransport(
        client: mockHttp,
        clock: fixedClock,
        maxRetries: 1,
        delay: (d) async => recordedDelays.add(d),
      );

      final list = await transport.getJsonList(
        Uri.parse('https://gamma-api.polymarket.com/markets'),
      );
      expect(list, isEmpty);
      expect(recordedDelays, [const Duration(seconds: 4)]);
    });

    test('retries transient 5xx and fails after maxRetries exhausted',
        () async {
      var attempts = 0;
      final recordedDelays = <Duration>[];

      final mockHttp = MockClient((request) async {
        attempts++;
        return http.Response('server error', 503);
      });

      final transport = HttpTransport(
        client: mockHttp,
        clock: fixedClock,
        maxRetries: 2,
        baseBackoff: const Duration(milliseconds: 100),
        delay: (d) async => recordedDelays.add(d),
      );

      await expectLater(
        () => transport.getString(
          Uri.parse('https://clob.polymarket.com/book?token_id=1'),
        ),
        throwsA(
          isA<HttpTransportException>()
              .having((e) => e.statusCode, 'statusCode', 503)
              .having((e) => e.isRetryable, 'isRetryable', isTrue),
        ),
      );
      expect(attempts, 3);
      expect(
        recordedDelays,
        [
          const Duration(milliseconds: 100),
          const Duration(milliseconds: 200),
        ],
      );
    });

    test('rejects malformed JSON without retrying', () async {
      var attempts = 0;
      final mockHttp = MockClient((request) async {
        attempts++;
        return http.Response('{not valid json', 200);
      });

      final transport = HttpTransport(
        client: mockHttp,
        clock: fixedClock,
        maxRetries: 2,
        delay: (_) async {},
      );

      await expectLater(
        () => transport.getJson(
          Uri.parse('https://gamma-api.polymarket.com/markets'),
        ),
        throwsA(
          isA<HttpTransportException>()
              .having((e) => e.isRetryable, 'isRetryable', isFalse)
              .having((e) => e.cause, 'cause', isA<FormatException>()),
        ),
      );
      expect(attempts, 1);
    });

    test('does not retry non-retryable 404 responses', () async {
      var attempts = 0;
      final mockHttp = MockClient((request) async {
        attempts++;
        return http.Response('not found', 404);
      });

      final transport = HttpTransport(
        client: mockHttp,
        clock: fixedClock,
        maxRetries: 2,
        delay: (_) async {},
      );

      await expectLater(
        () => transport.getString(
          Uri.parse('https://clob.polymarket.com/book?token_id=missing'),
        ),
        throwsA(
          isA<HttpTransportException>()
              .having((e) => e.statusCode, 'statusCode', 404)
              .having((e) => e.isRetryable, 'isRetryable', isFalse),
        ),
      );
      expect(attempts, 1);
    });

    test('enforces maxConcurrentRequests semaphore bound', () async {
      var inFlight = 0;
      var maxObservedInFlight = 0;
      final completers = <Completer<void>>[];

      final mockHttp = MockClient((request) async {
        inFlight++;
        maxObservedInFlight = math.max(maxObservedInFlight, inFlight);
        final gate = Completer<void>();
        completers.add(gate);
        await gate.future;
        inFlight--;
        return http.Response(
            '{"id": "${request.url.queryParameters['i']}"}', 200);
      });

      final transport = HttpTransport(
        client: mockHttp,
        clock: fixedClock,
        maxConcurrentRequests: 2,
      );

      final futures = List.generate(
        5,
        (i) => transport.getJsonObject(
          Uri.parse('https://clob.polymarket.com/book?i=$i'),
        ),
      );

      // Pump microtasks so initial batch enters the mock client.
      await Future<void>.delayed(Duration.zero);
      expect(inFlight, 2);
      expect(completers, hasLength(2));

      // Release requests one by one and verify semaphore never exceeds 2.
      var released = 0;
      while (released < 5) {
        await Future<void>.delayed(Duration.zero);
        while (released < completers.length) {
          completers[released].complete();
          released++;
          await Future<void>.delayed(Duration.zero);
        }
      }

      final results = await Future.wait(futures);
      expect(results, hasLength(5));
      expect(maxObservedInFlight, 2);
      expect(inFlight, 0);
    });
  });
}
