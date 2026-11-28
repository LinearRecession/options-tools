import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:options_tools/screener/config.dart';
import 'package:options_tools/screener/data/binance_client.dart';
import 'package:options_tools/screener/data/deribit_provider.dart';
import 'package:options_tools/screener/data/http_transport.dart';
import 'package:options_tools/screener/data/polymarket_client.dart';
import 'package:options_tools/screener/export.dart';
import 'package:options_tools/screener/models.dart';
import 'package:options_tools/screener/providers.dart';
import 'package:options_tools/screener/scanner.dart';

/// Exit codes defined by V1_SPEC TASK-11.
const int exitSuccess = 0;
const int exitFailure = 1;
const int exitInvalidArgs = 2;
const int exitNoUsableData = 3;

enum OutputFormat { json, csv }

class CliOptions {
  final Set<CryptoAsset> assets;
  final double maxDteDays;
  final double minGap;
  final double shares;
  final OutputFormat format;
  final String? outputPath;
  final bool includeUnsupported;
  final String? fixturesDir;
  final bool verbose;
  final bool showHelp;

  const CliOptions({
    required this.assets,
    required this.maxDteDays,
    required this.minGap,
    required this.shares,
    required this.format,
    required this.outputPath,
    required this.includeUnsupported,
    required this.fixturesDir,
    required this.verbose,
    required this.showHelp,
  });
}

class CliUsageException implements Exception {
  final String message;

  const CliUsageException(this.message);

  @override
  String toString() => message;
}

const String _usageText = '''
Usage: dart run bin/polymarket_scan.dart [options]

Read-only Deribit x Polymarket BTC/ETH quantitative screener.

Options:
  --assets <list>         Comma-separated assets to scan (default: BTC,ETH)
  --max-dte <days>        Maximum contract days to expiry (default: 21)
  --min-gap <value>       Minimum buffered gap in [0.0, 1.0] (default: 0.05)
  --shares <count>        Target evaluation purchase size in shares (default: 100)
  --format <json|csv>     Output format (default: json)
  --output <path>         Write output to file instead of stdout
  --include-unsupported   Include unsupported and rejected markets in export
  --fixtures <dir>        Run deterministic offline scan from fixtures directory
  --verbose               Write diagnostic logs to stderr
  -h, --help              Show this help message and exit

Exit codes:
  0  Scan succeeded (including zero signals)
  1  Irrecoverable failure
  2  Invalid CLI arguments or configuration
  3  No usable market data
''';

Future<void> main(List<String> args) async {
  exitCode = await runCli(args, out: stdout, err: stderr);
}

/// Testable CLI entrypoint returning a V1_SPEC exit code.
///
/// Writes export payload strictly to [out] (or `--output` file) and all
/// diagnostics, verbose logs, and error messages strictly to [err].
Future<int> runCli(
  List<String> args, {
  StringSink? out,
  StringSink? err,
}) async {
  final stdoutSink = out ?? stdout;
  final stderrSink = err ?? stderr;

  final CliOptions options;
  try {
    options = parseCliArgs(args);
  } on CliUsageException catch (e) {
    stderrSink.writeln('Error: ${e.message}');
    stderrSink.writeln();
    stderrSink.write(_usageText);
    return exitInvalidArgs;
  }

  if (options.showHelp) {
    stdoutSink.write(_usageText);
    return exitSuccess;
  }

  final ScanConfig config;
  try {
    config = _buildScanConfig(options);
  } on ArgumentError catch (e) {
    stderrSink.writeln('Invalid configuration: ${e.message ?? e}');
    return exitInvalidArgs;
  }

  HttpTransport? transport;
  DeribitProvider? deribitProvider;
  http.Client? fixtureClient;

  try {
    final Clock clock;
    final PolymarketProvider polymarketProvider;
    final ResolutionPriceProvider resolutionPriceProvider;

    if (options.fixturesDir != null) {
      if (options.verbose) {
        stderrSink.writeln(
          '[verbose] Loading offline fixtures from: ${options.fixturesDir}',
        );
      }
      final loaded = _FixtureBundle.load(options.fixturesDir!);
      clock = FixedClock(loaded.alignedNowUtc);
      fixtureClient = _FixtureHttpClient(loaded);
      transport = HttpTransport(
        client: fixtureClient,
        clock: clock,
        timeout: config.requestTimeout,
        maxRetries: 0,
        maxConcurrentRequests: config.maxConcurrentHttpCalls,
      );
      polymarketProvider = PolymarketClient(
        transport: transport,
        clock: clock,
      );
      deribitProvider = DeribitProvider(
        httpClient: fixtureClient,
        clock: clock,
        requestTimeout: config.requestTimeout,
      );
      resolutionPriceProvider = BinanceClient(
        transport: transport,
        clock: clock,
      );
      if (options.verbose) {
        stderrSink.writeln(
          '[verbose] Offline FixedClock aligned to '
          '${loaded.alignedNowUtc.toIso8601String()}',
        );
      }
    } else {
      clock = const SystemClock();
      transport = HttpTransport(
        clock: clock,
        timeout: config.requestTimeout,
        maxRetries: config.maxRetries,
        maxConcurrentRequests: config.maxConcurrentHttpCalls,
      );
      polymarketProvider = PolymarketClient(
        transport: transport,
        clock: clock,
      );
      deribitProvider = DeribitProvider(
        clock: clock,
        requestTimeout: config.requestTimeout,
      );
      resolutionPriceProvider = BinanceClient(
        transport: transport,
        clock: clock,
      );
    }

    if (options.verbose) {
      final assetList = config.assets.map((a) => a.symbol).toList()..sort();
      stderrSink.writeln(
        '[verbose] Starting scan: assets=${assetList.join(",")}, '
        'maxDte=${config.maxContractDte.inHours}h, '
        'minGap=${config.minBufferedGap}, '
        'shares=${config.targetEvaluationShares}',
      );
    }

    final scanner = PolymarketScanner(
      polymarketProvider: polymarketProvider,
      deribitProvider: deribitProvider,
      resolutionPriceProvider: resolutionPriceProvider,
      clock: clock,
    );

    final result = await scanner.scan(config, forceRefreshMarkets: true);

    if (options.verbose) {
      final signalCount = result.rows
          .where((r) => r.status == SignalStatus.researchSignal)
          .length;
      stderrSink.writeln(
        '[verbose] Scan completed at ${result.scannedAtUtc.toIso8601String()}: '
        'rows=${result.rows.length}, signals=$signalCount, '
        'rejected=${result.rejectedMarkets.length}, '
        'sources=${result.sourcesUsed.join(",")}',
      );
      for (final diag in result.diagnostics) {
        stderrSink.writeln('[verbose] diagnostic: $diag');
      }
    }

    if (_hasNoUsableMarketData(result)) {
      stderrSink.writeln('Error: No usable market data returned by scan.');
      for (final diag in result.diagnostics) {
        stderrSink.writeln('  - $diag');
      }
      return exitNoUsableData;
    }

    const exporter = ScreenerExporter();
    final rendered = switch (options.format) {
      OutputFormat.json => exporter.toJsonString(
          result,
          includeUnsupported: options.includeUnsupported,
        ),
      OutputFormat.csv => exporter.toCsvString(
          result,
          includeUnsupported: options.includeUnsupported,
        ),
    };

    if (options.outputPath != null) {
      final file = File(options.outputPath!);
      await file.parent.create(recursive: true);
      final content = rendered.endsWith('\n') ? rendered : '$rendered\n';
      await file.writeAsString(content);
      if (options.verbose) {
        stderrSink.writeln('[verbose] Wrote output to ${file.path}');
      }
    } else {
      if (rendered.endsWith('\n')) {
        stdoutSink.write(rendered);
      } else {
        stdoutSink.writeln(rendered);
      }
    }

    return exitSuccess;
  } catch (e, st) {
    stderrSink.writeln('Fatal error: $e');
    if (options.verbose) {
      stderrSink.writeln(st);
    }
    return exitFailure;
  } finally {
    transport?.close();
    deribitProvider?.close();
    fixtureClient?.close();
  }
}

bool _hasNoUsableMarketData(ScanResult result) {
  if (result.rows.isEmpty && result.rejectedMarkets.isEmpty) {
    return true;
  }
  if (result.rows.isNotEmpty &&
      result.rows.every(
        (r) =>
            r.pricing == null &&
            r.yesOrderBook == null &&
            r.noOrderBook == null,
      )) {
    return true;
  }
  return false;
}

ScanConfig _buildScanConfig(CliOptions options) {
  if (!options.maxDteDays.isFinite || options.maxDteDays <= 0) {
    throw ArgumentError.value(
      options.maxDteDays,
      'max-dte',
      'must be a finite number > 0',
    );
  }
  final maxDteSeconds = (options.maxDteDays * Duration.secondsPerDay).round();
  if (maxDteSeconds <= 0) {
    throw ArgumentError.value(
      options.maxDteDays,
      'max-dte',
      'must be > 0',
    );
  }

  return ScanConfig(
    assets: options.assets,
    maxContractDte: Duration(seconds: maxDteSeconds),
    minBufferedGap: options.minGap,
    targetEvaluationShares: options.shares,
  );
}

/// Parses CLI arguments without external argument-parsing packages.
CliOptions parseCliArgs(List<String> args) {
  var assets = <CryptoAsset>{CryptoAsset.btc, CryptoAsset.eth};
  var maxDteDays = 21.0;
  var minGap = 0.05;
  var shares = 100.0;
  var format = OutputFormat.json;
  String? outputPath;
  var includeUnsupported = false;
  String? fixturesDir;
  var verbose = false;
  var showHelp = false;

  String requireValue(String flag, int index, String? inlineValue) {
    if (inlineValue != null) {
      if (inlineValue.isEmpty) {
        throw CliUsageException('Option $flag requires a non-empty value.');
      }
      return inlineValue;
    }
    if (index + 1 >= args.length) {
      throw CliUsageException('Option $flag requires a value.');
    }
    final next = args[index + 1];
    if (next.isEmpty) {
      throw CliUsageException('Option $flag requires a non-empty value.');
    }
    return next;
  }

  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (arg == '-h' || arg == '--help') {
      showHelp = true;
      continue;
    }
    if (arg == '--include-unsupported') {
      includeUnsupported = true;
      continue;
    }
    if (arg == '--verbose') {
      verbose = true;
      continue;
    }

    if (!arg.startsWith('--')) {
      throw CliUsageException('Unexpected argument: $arg');
    }

    final eqIdx = arg.indexOf('=');
    final flag = eqIdx >= 0 ? arg.substring(0, eqIdx) : arg;
    final inlineValue = eqIdx >= 0 ? arg.substring(eqIdx + 1) : null;

    switch (flag) {
      case '--assets':
        final raw = requireValue(flag, i, inlineValue);
        if (inlineValue == null) i++;
        assets = _parseAssets(raw);
      case '--max-dte':
        final raw = requireValue(flag, i, inlineValue);
        if (inlineValue == null) i++;
        final parsed = double.tryParse(raw);
        if (parsed == null || !parsed.isFinite || parsed <= 0) {
          throw CliUsageException(
            'Invalid --max-dte value "$raw": must be a positive number.',
          );
        }
        maxDteDays = parsed;
      case '--min-gap':
        final raw = requireValue(flag, i, inlineValue);
        if (inlineValue == null) i++;
        final parsed = double.tryParse(raw);
        if (parsed == null || !parsed.isFinite || parsed < 0 || parsed > 1) {
          throw CliUsageException(
            'Invalid --min-gap value "$raw": must be a number in [0.0, 1.0].',
          );
        }
        minGap = parsed;
      case '--shares':
        final raw = requireValue(flag, i, inlineValue);
        if (inlineValue == null) i++;
        final parsed = double.tryParse(raw);
        if (parsed == null || !parsed.isFinite || parsed <= 0) {
          throw CliUsageException(
            'Invalid --shares value "$raw": must be a positive number.',
          );
        }
        shares = parsed;
      case '--format':
        final raw = requireValue(flag, i, inlineValue);
        if (inlineValue == null) i++;
        format = _parseFormat(raw);
      case '--output':
        final raw = requireValue(flag, i, inlineValue);
        if (inlineValue == null) i++;
        outputPath = raw;
      case '--fixtures':
        final raw = requireValue(flag, i, inlineValue);
        if (inlineValue == null) i++;
        fixturesDir = raw;
      case '--include-unsupported':
      case '--verbose':
      case '--help':
        throw CliUsageException('Flag $flag does not accept a value.');
      default:
        throw CliUsageException('Unknown option: $flag');
    }
  }

  return CliOptions(
    assets: assets,
    maxDteDays: maxDteDays,
    minGap: minGap,
    shares: shares,
    format: format,
    outputPath: outputPath,
    includeUnsupported: includeUnsupported,
    fixturesDir: fixturesDir,
    verbose: verbose,
    showHelp: showHelp,
  );
}

Set<CryptoAsset> _parseAssets(String raw) {
  final parts =
      raw.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
  if (parts.isEmpty) {
    throw const CliUsageException(
      'Invalid --assets value: must specify at least one asset (BTC,ETH).',
    );
  }
  final parsed = <CryptoAsset>{};
  for (final part in parts) {
    try {
      parsed.add(CryptoAsset.fromString(part));
    } on ArgumentError {
      throw CliUsageException(
        'Unsupported asset "$part" in --assets (supported: BTC, ETH).',
      );
    }
  }
  return parsed;
}

OutputFormat _parseFormat(String raw) {
  return switch (raw.trim().toLowerCase()) {
    'json' => OutputFormat.json,
    'csv' => OutputFormat.csv,
    _ => throw CliUsageException(
        'Invalid --format value "$raw": expected "json" or "csv".',
      ),
  };
}

/// Offline fixture bundle loaded from `--fixtures <dir>`.
class _FixtureBundle {
  final String gammaMarketsJson;
  final Map<String, Map<String, Object?>> clobBooksByTokenId;
  final String deribitInstrumentsJson;
  final String deribitBookSummaryJson;
  final Map<String, String> binanceSpotJsonBySymbol;
  final Map<String, List<List<Object?>>> binanceKlinesBySymbol;
  final DateTime alignedNowUtc;

  const _FixtureBundle({
    required this.gammaMarketsJson,
    required this.clobBooksByTokenId,
    required this.deribitInstrumentsJson,
    required this.deribitBookSummaryJson,
    required this.binanceSpotJsonBySymbol,
    required this.binanceKlinesBySymbol,
    required this.alignedNowUtc,
  });

  factory _FixtureBundle.load(String dirPath) {
    final dir = Directory(dirPath);
    if (!dir.existsSync()) {
      throw FileSystemException('Fixtures directory does not exist', dirPath);
    }

    String readRequired(String relative) {
      final file = File('${dir.path}/$relative');
      if (!file.existsSync()) {
        throw FileSystemException('Missing required fixture file', file.path);
      }
      return file.readAsStringSync();
    }

    String? readOptional(String relative) {
      final file = File('${dir.path}/$relative');
      if (!file.existsSync()) {
        return null;
      }
      return file.readAsStringSync();
    }

    final gammaMarketsJson =
        readRequired('polymarket/gamma_markets_sample.json');
    final clobBooksRaw = readRequired('polymarket/clob_books_sample.json');
    final deribitInstrumentsJson =
        readRequired('deribit/instruments_usdc_sample.json');
    final deribitBookSummaryJson =
        readRequired('deribit/book_summary_usdc_sample.json');

    final decodedBooks = jsonDecode(clobBooksRaw);
    if (decodedBooks is! Map) {
      throw const FormatException(
        'clob_books_sample.json must be a JSON object keyed by token_id',
      );
    }
    final clobBooksByTokenId = <String, Map<String, Object?>>{};
    for (final entry in decodedBooks.entries) {
      if (entry.value is Map) {
        clobBooksByTokenId[entry.key.toString()] =
            Map<String, Object?>.from(entry.value as Map);
      }
    }

    final binanceSpotJsonBySymbol = <String, String>{};
    final binanceKlinesBySymbol = <String, List<List<Object?>>>{};
    for (final asset in CryptoAsset.values) {
      final symbol = asset.binanceSymbol;
      final spotRaw = readOptional('binance/spot_$symbol.json');
      if (spotRaw != null) {
        binanceSpotJsonBySymbol[symbol] = spotRaw;
      }
      final klinesRaw = readOptional('binance/klines_${symbol}_1m.json');
      if (klinesRaw != null) {
        final decodedKlines = jsonDecode(klinesRaw);
        if (decodedKlines is List) {
          binanceKlinesBySymbol[symbol] = decodedKlines
              .whereType<List>()
              .map((row) => List<Object?>.from(row))
              .toList(growable: false);
        }
      }
    }

    final alignedNowUtc = _inferAlignedClockUtc(
      clobBooksByTokenId: clobBooksByTokenId,
      deribitBookSummaryJson: deribitBookSummaryJson,
      binanceKlinesBySymbol: binanceKlinesBySymbol,
    );

    return _FixtureBundle(
      gammaMarketsJson: gammaMarketsJson,
      clobBooksByTokenId: clobBooksByTokenId,
      deribitInstrumentsJson: deribitInstrumentsJson,
      deribitBookSummaryJson: deribitBookSummaryJson,
      binanceSpotJsonBySymbol: binanceSpotJsonBySymbol,
      binanceKlinesBySymbol: binanceKlinesBySymbol,
      alignedNowUtc: alignedNowUtc,
    );
  }

  static DateTime _inferAlignedClockUtc({
    required Map<String, Map<String, Object?>> clobBooksByTokenId,
    required String deribitBookSummaryJson,
    required Map<String, List<List<Object?>>> binanceKlinesBySymbol,
  }) {
    int? maxTimestampMs;

    void considerMs(Object? raw) {
      int? ms;
      if (raw is int) {
        ms = raw;
      } else if (raw is num) {
        ms = raw.toInt();
      } else if (raw is String) {
        ms = int.tryParse(raw.trim());
      }
      if (ms != null && ms > 0) {
        if (maxTimestampMs == null || ms > maxTimestampMs!) {
          maxTimestampMs = ms;
        }
      }
    }

    for (final book in clobBooksByTokenId.values) {
      considerMs(book['timestamp']);
    }

    final decodedSummary = jsonDecode(deribitBookSummaryJson);
    if (decodedSummary is Map && decodedSummary['result'] is List) {
      for (final item in decodedSummary['result'] as List) {
        if (item is Map) {
          considerMs(item['creation_timestamp']);
        }
      }
    }

    for (final klines in binanceKlinesBySymbol.values) {
      for (final row in klines) {
        if (row.length >= 7) {
          considerMs(row[6]);
        }
      }
    }

    if (maxTimestampMs == null) {
      return DateTime.now().toUtc();
    }
    return DateTime.fromMillisecondsSinceEpoch(
      maxTimestampMs! + 1000,
      isUtc: true,
    );
  }
}

/// Offline [http.Client] serving deterministic fixture payloads for Polymarket,
/// Deribit, and Binance endpoints.
class _FixtureHttpClient extends http.BaseClient {
  final _FixtureBundle _bundle;

  _FixtureHttpClient(this._bundle);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final uri = request.url;
    final host = uri.host.toLowerCase();
    final path = uri.path;

    if (host.contains('gamma-api.polymarket.com') &&
        path.endsWith('/markets')) {
      final offset = int.tryParse(uri.queryParameters['offset'] ?? '0') ?? 0;
      if (offset == 0) {
        return _jsonResponse(_bundle.gammaMarketsJson, 200);
      }
      return _jsonResponse('[]', 200);
    }

    if (host.contains('clob.polymarket.com') && path.endsWith('/book')) {
      final tokenId = uri.queryParameters['token_id'];
      final book = tokenId == null ? null : _bundle.clobBooksByTokenId[tokenId];
      if (book == null) {
        return _jsonResponse(
            '{"error":"Order book not found in fixtures"}', 404);
      }
      return _jsonResponse(jsonEncode(book), 200);
    }

    if (host.contains('deribit.com') && path.endsWith('/get_instruments')) {
      return _jsonResponse(_bundle.deribitInstrumentsJson, 200);
    }

    if (host.contains('deribit.com') &&
        path.endsWith('/get_book_summary_by_currency')) {
      return _jsonResponse(_bundle.deribitBookSummaryJson, 200);
    }

    if (host.contains('binance') && path.endsWith('/ticker/price')) {
      final symbol = uri.queryParameters['symbol']?.toUpperCase();
      final spotJson =
          symbol == null ? null : _bundle.binanceSpotJsonBySymbol[symbol];
      if (spotJson == null) {
        return _jsonResponse('{"error":"Spot fixture not found"}', 404);
      }
      return _jsonResponse(spotJson, 200);
    }

    if (host.contains('binance') && path.endsWith('/klines')) {
      final symbol = uri.queryParameters['symbol']?.toUpperCase();
      final allKlines =
          symbol == null ? null : _bundle.binanceKlinesBySymbol[symbol];
      if (allKlines == null) {
        return _jsonResponse('[]', 200);
      }
      final startTime = int.tryParse(uri.queryParameters['startTime'] ?? '');
      final endTime = int.tryParse(uri.queryParameters['endTime'] ?? '');
      final limit =
          int.tryParse(uri.queryParameters['limit'] ?? '1000') ?? 1000;

      final filtered = <List<Object?>>[];
      for (final row in allKlines) {
        if (row.isEmpty) continue;
        final openMs =
            row[0] is int ? row[0] as int : int.tryParse(row[0].toString());
        if (openMs == null) continue;
        if (startTime != null && openMs < startTime) continue;
        if (endTime != null && openMs > endTime) continue;
        filtered.add(row);
        if (filtered.length >= limit) break;
      }
      return _jsonResponse(jsonEncode(filtered), 200);
    }

    return _jsonResponse('{"error":"Unmapped fixture URL: $uri"}', 404);
  }

  static http.StreamedResponse _jsonResponse(String body, int statusCode) {
    final bytes = utf8.encode(body);
    return http.StreamedResponse(
      Stream<List<int>>.value(bytes),
      statusCode,
      headers: const {'content-type': 'application/json; charset=utf-8'},
    );
  }
}
