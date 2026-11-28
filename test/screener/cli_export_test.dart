import 'dart:convert';
import 'dart:io';

import 'package:options_tools/screener/config.dart';
import 'package:options_tools/screener/export.dart';
import 'package:options_tools/screener/models.dart';
import 'package:test/test.dart';

import '../../bin/polymarket_scan.dart' as cli;

ScanResult _buildSampleScanResult() {
  final scannedAt = DateTime.utc(2026, 11, 28, 14, 30, 0);
  final expiry = DateTime.utc(2026, 11, 30, 17, 0, 0);

  final supportedContract = CryptoContract(
    marketId: 'm-1',
    conditionId: '0xcond1',
    yesTokenId: 'yes-1',
    noTokenId: 'no-1',
    eventSlug: 'btc-above-nov-30',
    marketSlug: 'btc-above-60k-nov-30',
    question: 'Will "Bitcoin", BTC/USDT, close above \$60,000\non Nov 30?',
    resolutionRules: 'Resolves Yes if Binance BTC/USDT 1m close > 60000.',
    resolutionSource: 'https://www.binance.com/en/trade/BTC_USDT',
    asset: CryptoAsset.btc,
    type: ContractType.expiryAbove,
    comparison: ComparisonOperator.greaterThan,
    strike: 60000.0,
    expiryUtc: expiry,
  );

  final supportedRow = ScreenerRow(
    contract: supportedContract,
    barrierState: BarrierState.notApplicable,
    pricing: PricingEstimate(
      model: PricingModel.terminalDistribution,
      matchType: MatchType.interpolated,
      probabilityYes: 0.42,
      terminalProbabilityAbove: 0.42,
      calculatedAtUtc: scannedAt,
      qualityFlags: {QualityFlag.interpolatedExpiry},
    ),
    yes: OutcomeEvaluation(
      side: OutcomeSide.yes,
      modelProbability: 0.42,
      bestAsk: 0.30,
      executableAveragePrice: 0.31,
      evaluatedShares: 100.0,
      feePerShare: 0.0021,
      totalCostPerShare: 0.3121,
      grossGap: 0.11,
      netGap: 0.1079,
      bufferedGap: 0.0579,
      uncertaintyBuffer: 0.05,
      modelImpliedReturn: 0.3457,
    ),
    no: OutcomeEvaluation(
      side: OutcomeSide.no,
      modelProbability: 0.58,
      bestAsk: null,
      executableAveragePrice: null,
      evaluatedShares: 100.0,
      feePerShare: null,
      totalCostPerShare: null,
      grossGap: null,
      netGap: null,
      bufferedGap: null,
    ),
    status: SignalStatus.researchSignal,
    qualityFlags: {
      QualityFlag.interpolatedExpiry,
      QualityFlag.insufficientLiquidity,
    },
    diagnostics: const ['NO side lacked depth for 100 shares'],
  );

  final unsupportedContract = CryptoContract(
    marketId: 'm-2',
    conditionId: '0xcond2',
    yesTokenId: 'yes-2',
    noTokenId: 'no-2',
    eventSlug: null,
    marketSlug: 'eth-unsupported-row',
    question: 'Unsupported ETH contract',
    resolutionRules: 'Ambiguous rules',
    asset: CryptoAsset.eth,
    type: ContractType.expiryBelow,
    comparison: ComparisonOperator.lessThan,
    strike: 1500.0,
    expiryUtc: expiry,
  );

  final unsupportedRow = ScreenerRow(
    contract: unsupportedContract,
    barrierState: BarrierState.notApplicable,
    pricing: null,
    yes: null,
    no: null,
    status: SignalStatus.unsupported,
    qualityFlags: {QualityFlag.ambiguousRules},
  );

  final rejectedMarket = RejectedMarket(
    marketId: 'm-3',
    conditionId: '0xcond3',
    slug: 'sol-above-200',
    question: 'Will Solana be above \$200, "really"?',
    reason: 'Unsupported asset SOL',
    qualityFlags: {QualityFlag.ambiguousRules},
  );

  return ScanResult(
    scannedAtUtc: scannedAt,
    config: ScanConfig(),
    rows: [supportedRow, unsupportedRow],
    rejectedMarkets: [rejectedMarket],
    diagnostics: const ['Sample diagnostic'],
    sourcesUsed: const ['binance:spot', 'deribit:options', 'polymarket:clob'],
  );
}

/// Minimal RFC-4180 CSV parser for test assertions.
List<List<String>> _parseCsv(String input) {
  final rows = <List<String>>[];
  var currentRow = <String>[];
  final field = StringBuffer();
  var inQuotes = false;

  for (var i = 0; i < input.length; i++) {
    final ch = input[i];
    if (inQuotes) {
      if (ch == '"') {
        if (i + 1 < input.length && input[i + 1] == '"') {
          field.write('"');
          i++;
        } else {
          inQuotes = false;
        }
      } else {
        field.write(ch);
      }
    } else {
      if (ch == '"') {
        inQuotes = true;
      } else if (ch == ',') {
        currentRow.add(field.toString());
        field.clear();
      } else if (ch == '\r') {
        continue;
      } else if (ch == '\n') {
        currentRow.add(field.toString());
        field.clear();
        rows.add(currentRow);
        currentRow = <String>[];
      } else {
        field.write(ch);
      }
    }
  }

  if (field.isNotEmpty || currentRow.isNotEmpty) {
    currentRow.add(field.toString());
    rows.add(currentRow);
  }
  return rows;
}

void main() {
  group('ScreenerExporter', () {
    const exporter = ScreenerExporter();

    test(
        'toJsonString excludes unsupported rows and rejected markets by default',
        () {
      final result = _buildSampleScanResult();
      final jsonStr = exporter.toJsonString(result);
      final decoded = jsonDecode(jsonStr) as Map<String, Object?>;

      expect(decoded['scannedAtUtc'], '2026-11-28T14:30:00.000Z');
      final rows = decoded['rows'] as List<Object?>;
      expect(rows, hasLength(1));
      final firstRow = rows.first as Map<String, Object?>;
      expect(firstRow['status'], 'researchSignal');

      final rejected = decoded['rejectedMarkets'] as List<Object?>;
      expect(rejected, isEmpty);
      expect(jsonStr.contains('\n  '), isTrue);
    });

    test('toJsonString includes unsupported and supports compact output', () {
      final result = _buildSampleScanResult();
      final jsonStr = exporter.toJsonString(
        result,
        includeUnsupported: true,
        pretty: false,
      );

      expect(jsonStr.contains('\n'), isFalse);
      final decoded = jsonDecode(jsonStr) as Map<String, Object?>;
      expect(decoded['rows'] as List<Object?>, hasLength(2));
      expect(decoded['rejectedMarkets'] as List<Object?>, hasLength(1));
    });

    test(
        'toCsvString emits exact columns, RFC-4180 escaping, and empty string for nulls',
        () {
      final result = _buildSampleScanResult();
      final csv = exporter.toCsvString(result);
      final parsed = _parseCsv(csv);

      expect(parsed, hasLength(2));
      expect(parsed.first, ScreenerExporter.csvColumns);

      final row = parsed[1];
      expect(row, hasLength(ScreenerExporter.csvColumns.length));
      expect(row[0], '0xcond1');
      expect(row[1], 'm-1');
      expect(row[2], 'BTC');
      expect(row[3], 'expiryAbove');
      expect(row[4], '60000.0');
      expect(row[5], '2026-11-30T17:00:00.000Z');
      expect(row[6], 'notApplicable');
      expect(row[7], 'researchSignal');
      expect(row[8], 'terminalDistribution');
      expect(row[9], 'interpolated');
      expect(row[10], '0.42');
      expect(row[11], '0.3');
      expect(row[12], '0.31');
      expect(row[13], '0.0021');
      expect(row[14], '0.0579');
      // Missing NO numeric fields MUST be empty strings, never 0 or -1.
      expect(row[15], '');
      expect(row[16], '');
      expect(row[17], '');
      expect(row[18], '');
      expect(row[19], 'insufficientLiquidity;interpolatedExpiry');
      // RFC-4180 escaped question with quotes, commas, and newline round-trips cleanly.
      expect(
        row[20],
        'Will "Bitcoin", BTC/USDT, close above \$60,000\non Nov 30?',
      );
      expect(row[21], 'btc-above-nov-30');

      // Verify raw CSV contains doubled internal quotes.
      expect(csv, contains('""Bitcoin""'));
    });

    test(
        'toCsvString includeUnsupported includes unsupported rows and rejected',
        () {
      final result = _buildSampleScanResult();
      final csv = exporter.toCsvString(result, includeUnsupported: true);
      final parsed = _parseCsv(csv);

      // Header + 2 ScreenerRows + 1 RejectedMarket
      expect(parsed, hasLength(4));
      expect(parsed[2][0], '0xcond2');
      expect(parsed[2][7], 'unsupported');
      expect(parsed[2][10], '');
      expect(parsed[2][21], '');

      expect(parsed[3][0], '0xcond3');
      expect(parsed[3][1], 'm-3');
      expect(parsed[3][7], 'unsupported');
      expect(parsed[3][10], '');
      expect(parsed[3][20], 'Will Solana be above \$200, "really"?');
      expect(parsed[3][21], 'sol-above-200');
    });
  });

  group('polymarket_scan CLI', () {
    test(
        'runs offline fixture scan in JSON format with clean stdout and exit 0',
        () async {
      final out = StringBuffer();
      final err = StringBuffer();

      final code = await cli.runCli(
        const ['--fixtures', 'test/screener/fixtures', '--format', 'json'],
        out: out,
        err: err,
      );

      expect(code, cli.exitSuccess, reason: 'stderr: $err');
      expect(err.toString(), isEmpty);

      final decoded = jsonDecode(out.toString()) as Map<String, Object?>;
      expect(decoded['scannedAtUtc'], isA<String>());
      expect(decoded['rows'], isA<List<Object?>>());
      expect((decoded['rows'] as List<Object?>), isNotEmpty);
      expect(decoded['sourcesUsed'], contains('polymarket:gamma'));
      expect(decoded['sourcesUsed'], contains('deribit:options'));
    });

    test(
        'runs offline fixture scan in CSV format and writes verbose to stderr only',
        () async {
      final out = StringBuffer();
      final err = StringBuffer();

      final code = await cli.runCli(
        const [
          '--fixtures',
          'test/screener/fixtures',
          '--format',
          'csv',
          '--verbose',
        ],
        out: out,
        err: err,
      );

      expect(code, cli.exitSuccess);
      expect(err.toString(), contains('[verbose]'));
      expect(out.toString(), isNot(contains('[verbose]')));

      final parsed = _parseCsv(out.toString());
      expect(parsed.first, ScreenerExporter.csvColumns);
      expect(parsed.length, greaterThan(1));
    });

    test('writes output to --output file and leaves stdout empty', () async {
      final tempDir = await Directory.systemTemp.createTemp('poly_cli_test_');
      addTearDown(() async {
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });
      final outPath = '${tempDir.path}/scan.json';
      final out = StringBuffer();
      final err = StringBuffer();

      final code = await cli.runCli(
        [
          '--fixtures',
          'test/screener/fixtures',
          '--format',
          'json',
          '--output',
          outPath,
        ],
        out: out,
        err: err,
      );

      expect(code, cli.exitSuccess);
      expect(out.toString(), isEmpty);
      final fileContent = await File(outPath).readAsString();
      final decoded = jsonDecode(fileContent) as Map<String, Object?>;
      expect(decoded['rows'], isA<List<Object?>>());
    });

    test('returns exit code 2 on invalid arguments', () async {
      for (final badArgs in const [
        ['--max-dte', '-5'],
        ['--format', 'xml'],
        ['--assets', 'SOL'],
        ['--min-gap', '1.5'],
        ['--shares', '0'],
        ['--unknown-flag'],
      ]) {
        final out = StringBuffer();
        final err = StringBuffer();
        final code = await cli.runCli(badArgs, out: out, err: err);
        expect(code, cli.exitInvalidArgs, reason: 'args: $badArgs');
        expect(out.toString(), isEmpty, reason: 'args: $badArgs');
        expect(err.toString(), isNotEmpty, reason: 'args: $badArgs');
      }
    });

    test('returns exit code 0 on --help', () async {
      final out = StringBuffer();
      final err = StringBuffer();
      final code = await cli.runCli(const ['--help'], out: out, err: err);
      expect(code, cli.exitSuccess);
      expect(out.toString(), contains('Usage:'));
      expect(err.toString(), isEmpty);
    });

    test('returns exit code 3 when fixtures produce no usable market data',
        () async {
      final tempDir = await Directory.systemTemp.createTemp('poly_empty_fix_');
      addTearDown(() async {
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });
      await Directory('${tempDir.path}/polymarket').create(recursive: true);
      await Directory('${tempDir.path}/deribit').create(recursive: true);
      await File('${tempDir.path}/polymarket/gamma_markets_sample.json')
          .writeAsString('[]');
      await File('${tempDir.path}/polymarket/clob_books_sample.json')
          .writeAsString('{}');
      await File('${tempDir.path}/deribit/instruments_usdc_sample.json')
          .writeAsString('{"result":[]}');
      await File('${tempDir.path}/deribit/book_summary_usdc_sample.json')
          .writeAsString('{"result":[]}');

      final out = StringBuffer();
      final err = StringBuffer();
      final code = await cli.runCli(
        ['--fixtures', tempDir.path, '--format', 'json'],
        out: out,
        err: err,
      );

      expect(code, cli.exitNoUsableData);
      expect(out.toString(), isEmpty);
      expect(err.toString(), contains('No usable market data'));
    });
  });
}
