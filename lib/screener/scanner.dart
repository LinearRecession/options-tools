import 'dart:async';
import 'dart:collection';

import 'config.dart';
import 'contracts/barrier_state_service.dart';
import 'contracts/contract_parser.dart';
import 'evaluation/discrepancy_calculator.dart';
import 'models.dart';
import 'pricing/terminal_pricer.dart';
import 'pricing/touch_pricer.dart';
import 'providers.dart';

/// Orchestrates end-to-end read-only Polymarket x Deribit screening scans.
///
/// Coordinates market discovery, deterministic contract parsing, per-asset
/// Deribit surface and Binance spot/candle fetches, bounded-concurrency order
/// book and fee schedule fetches, pricing, and discrepancy evaluation without
/// owning mathematical pricing rules or performing direct network/file I/O.
class PolymarketScanner {
  final PolymarketProvider _polymarketProvider;
  final DeribitProbabilityProvider _deribitProvider;
  final ResolutionPriceProvider _resolutionPriceProvider;
  final Clock _clock;
  final ContractParser _contractParser;
  final BarrierStateService _barrierStateService;
  final TerminalPricer _terminalPricer;
  final TouchPricer _touchPricer;
  final DiscrepancyCalculator _discrepancyCalculator;

  Future<void> _scanQueue = Future<void>.value();
  int _scanGeneration = 0;
  bool _scanInProgress = false;

  List<RawPolymarketMarket>? _cachedMarkets;
  DateTime? _cachedMarketsAtUtc;
  Duration? _cachedMaxContractDte;

  PolymarketScanner({
    required PolymarketProvider polymarketProvider,
    required DeribitProbabilityProvider deribitProvider,
    required ResolutionPriceProvider resolutionPriceProvider,
    required Clock clock,
    ContractParser contractParser = const ContractParser(),
    BarrierStateService? barrierStateService,
    TerminalPricer terminalPricer = const TerminalPricer(),
    TouchPricer touchPricer = const TouchPricer(),
    DiscrepancyCalculator discrepancyCalculator = const DiscrepancyCalculator(),
  })  : _polymarketProvider = polymarketProvider,
        _deribitProvider = deribitProvider,
        _resolutionPriceProvider = resolutionPriceProvider,
        _clock = clock,
        _contractParser = contractParser,
        _barrierStateService = barrierStateService ?? BarrierStateService(),
        _terminalPricer = terminalPricer,
        _touchPricer = touchPricer,
        _discrepancyCalculator = discrepancyCalculator;

  /// Monotonically increasing counter incremented each time a scan starts.
  ///
  /// Callers can compare this value before and after an async boundary to
  /// detect superseded scans.
  int get scanGeneration => _scanGeneration;

  /// Whether a scan is currently executing on this scanner instance.
  bool get isScanInProgress => _scanInProgress;

  /// Clears the in-memory Polymarket market discovery cache.
  void clearDiscoveryCache() {
    _cachedMarkets = null;
    _cachedMarketsAtUtc = null;
    _cachedMaxContractDte = null;
  }

  /// Runs a full screening scan using [config].
  ///
  /// Overlapping calls on the same [PolymarketScanner] instance are serialized
  /// deterministically in FIFO order so provider calls and discovery cache
  /// state never race.
  Future<ScanResult> scan(
    ScanConfig config, {
    bool forceRefreshMarkets = false,
  }) {
    // 1. Validate configuration before acquiring the scan queue.
    config.validate();

    // 2. Serialize overlapping scans deterministically.
    final previousTurn = _scanQueue;
    final turnDone = Completer<void>();
    _scanQueue = turnDone.future;

    return _runSerialized(
      previousTurn: previousTurn,
      turnDone: turnDone,
      config: config,
      forceRefreshMarkets: forceRefreshMarkets,
    );
  }

  Future<ScanResult> _runSerialized({
    required Future<void> previousTurn,
    required Completer<void> turnDone,
    required ScanConfig config,
    required bool forceRefreshMarkets,
  }) async {
    await previousTurn;
    _scanGeneration++;
    _scanInProgress = true;
    try {
      return await _executeScan(
        config,
        forceRefreshMarkets: forceRefreshMarkets,
      );
    } finally {
      _scanInProgress = false;
      turnDone.complete();
    }
  }

  Future<ScanResult> _executeScan(
    ScanConfig config, {
    required bool forceRefreshMarkets,
  }) async {
    // 3. Record canonical UTC evaluation timestamp.
    final asOfUtc = _clock.nowUtc().toUtc();
    final diagnostics = <String>[];
    final rejectedMarkets = <RejectedMarket>[];
    final sourcesUsed = <String>{};

    // 4. Discover Polymarket markets (respecting in-memory discovery cache).
    final List<RawPolymarketMarket> rawMarkets;
    try {
      rawMarkets = await _discoverMarketsWithCache(
        asOfUtc: asOfUtc,
        config: config,
        forceRefreshMarkets: forceRefreshMarkets,
        sourcesUsed: sourcesUsed,
      );
    } catch (e) {
      diagnostics.add('Polymarket market discovery failed: $e');
      return ScanResult(
        scannedAtUtc: asOfUtc,
        config: config,
        rows: const [],
        rejectedMarkets: rejectedMarkets,
        diagnostics: diagnostics,
        sourcesUsed: sourcesUsed.toList()..sort(),
      );
    }

    // 5. Normalize, filter by asset/horizon, and deduplicate by conditionId.
    final accepted = <_AcceptedContract>[];
    final seenConditionIds = <String>{};

    for (final raw in rawMarkets) {
      final parseResult = _contractParser.parse(raw);
      if (!parseResult.isSupported || parseResult.contract == null) {
        rejectedMarkets.add(
          RejectedMarket(
            marketId: raw.id,
            conditionId: raw.conditionId,
            slug: raw.slug,
            question: raw.question,
            reason: parseResult.rejectionReason ?? 'Unsupported contract',
            qualityFlags: parseResult.qualityFlags,
          ),
        );
        continue;
      }

      final contract = parseResult.contract!;
      if (!seenConditionIds.add(contract.conditionId)) {
        diagnostics.add(
          'Duplicate market for conditionId ${contract.conditionId} '
          '(marketId ${raw.id}) skipped.',
        );
        continue;
      }

      if (!config.assets.contains(contract.asset)) {
        rejectedMarkets.add(
          RejectedMarket(
            marketId: raw.id,
            conditionId: contract.conditionId,
            slug: contract.marketSlug,
            question: contract.question,
            reason: 'Asset ${contract.asset.symbol} is excluded by scan '
                'configuration.',
          ),
        );
        continue;
      }

      final remaining = contract.expiryUtc.difference(asOfUtc);
      if (remaining < config.minRemainingDuration) {
        rejectedMarkets.add(
          RejectedMarket(
            marketId: raw.id,
            conditionId: contract.conditionId,
            slug: contract.marketSlug,
            question: contract.question,
            reason: 'Remaining duration (${remaining.inMinutes}m) is below '
                'minRemainingDuration '
                '(${config.minRemainingDuration.inMinutes}m).',
          ),
        );
        continue;
      }

      if (remaining > config.maxContractDte) {
        rejectedMarkets.add(
          RejectedMarket(
            marketId: raw.id,
            conditionId: contract.conditionId,
            slug: contract.marketSlug,
            question: contract.question,
            reason: 'Remaining duration (${remaining.inHours}h) exceeds '
                'maxContractDte (${config.maxContractDte.inHours}h).',
          ),
        );
        continue;
      }

      accepted.add(
        _AcceptedContract(
          contract: contract,
          parseFlags: parseResult.qualityFlags,
        ),
      );
    }

    if (accepted.isEmpty) {
      return ScanResult(
        scannedAtUtc: asOfUtc,
        config: config,
        rows: const [],
        rejectedMarkets: rejectedMarkets,
        diagnostics: diagnostics,
        sourcesUsed: sourcesUsed.toList()..sort(),
      );
    }

    // Bounded concurrency pool shared across all provider HTTP calls.
    final pool = _BoundedAsyncPool(config.maxConcurrentHttpCalls);

    // 6. Group accepted contracts by CryptoAsset and fetch per-asset data once.
    final contractsByAsset = <CryptoAsset, List<CryptoContract>>{};
    for (final item in accepted) {
      contractsByAsset
          .putIfAbsent(item.contract.asset, () => <CryptoContract>[])
          .add(item.contract);
    }
    final activeAssets = contractsByAsset.keys.toList()
      ..sort((a, b) => a.index.compareTo(b.index));

    final assetDataByAsset = <CryptoAsset, _AssetMarketData>{};
    await Future.wait<void>(
      activeAssets.map((asset) async {
        assetDataByAsset[asset] = await _fetchAssetData(
          asset: asset,
          contracts: contractsByAsset[asset]!,
          asOfUtc: asOfUtc,
          config: config,
          pool: pool,
          diagnostics: diagnostics,
          sourcesUsed: sourcesUsed,
        );
      }),
    );

    // 7. Fetch independent YES/NO order books and fee schedules with bounded
    //    concurrency, isolating any single-market failure to that row.
    final marketDataList = await Future.wait<_ContractMarketData>(
      accepted.map(
        (item) => _fetchContractMarketData(
          contract: item.contract,
          pool: pool,
          sourcesUsed: sourcesUsed,
        ),
      ),
    );

    // 8. Evaluate barrier state, price, and compute discrepancies per contract.
    final rows = <ScreenerRow>[];
    for (var i = 0; i < accepted.length; i++) {
      final item = accepted[i];
      final contract = item.contract;
      final assetData = assetDataByAsset[contract.asset]!;
      final marketData = marketDataList[i];

      rows.add(
        _evaluateContract(
          contract: contract,
          parseFlags: item.parseFlags,
          assetData: assetData,
          marketData: marketData,
          asOfUtc: asOfUtc,
          config: config,
        ),
      );
    }

    // 9. Sort rows deterministically: signals first, then best buffered gap
    //    descending, nulls last, tie-break by conditionId.
    rows.sort(_compareRows);

    // 10. Return immutable ScanResult.
    final sortedSources = sourcesUsed.toList()..sort();
    return ScanResult(
      scannedAtUtc: asOfUtc,
      config: config,
      rows: rows,
      rejectedMarkets: rejectedMarkets,
      diagnostics: diagnostics,
      sourcesUsed: sortedSources,
    );
  }

  Future<List<RawPolymarketMarket>> _discoverMarketsWithCache({
    required DateTime asOfUtc,
    required ScanConfig config,
    required bool forceRefreshMarkets,
    required Set<String> sourcesUsed,
  }) async {
    final canUseCache = !forceRefreshMarkets &&
        _cachedMarkets != null &&
        _cachedMarketsAtUtc != null &&
        _cachedMaxContractDte == config.maxContractDte;

    if (canUseCache) {
      final age = asOfUtc.difference(_cachedMarketsAtUtc!);
      if (!age.isNegative && age < config.marketDiscoveryRefresh) {
        sourcesUsed.add('polymarket:gamma');
        return _cachedMarkets!;
      }
    }

    final discovered = await _polymarketProvider.discoverMarkets(
      asOfUtc,
      asOfUtc.add(config.maxContractDte),
    );
    _cachedMarkets = List<RawPolymarketMarket>.unmodifiable(discovered);
    _cachedMarketsAtUtc = asOfUtc;
    _cachedMaxContractDte = config.maxContractDte;
    sourcesUsed.add('polymarket:gamma');
    return _cachedMarkets!;
  }

  Future<_AssetMarketData> _fetchAssetData({
    required CryptoAsset asset,
    required List<CryptoContract> contracts,
    required DateTime asOfUtc,
    required ScanConfig config,
    required _BoundedAsyncPool pool,
    required List<String> diagnostics,
    required Set<String> sourcesUsed,
  }) async {
    ProbabilitySurface? surface;
    String? surfaceError;

    double? spotPrice;
    String? spotError;

    List<PriceCandle> candles = const [];
    String? candleError;

    final surfaceFuture = pool.run(() async {
      try {
        surface = await _deribitProvider.getSurface(
          asset,
          asOfUtc,
          config.maxContractDte,
        );
        sourcesUsed.add('deribit:options');
      } catch (e) {
        surfaceError =
            'Failed to fetch Deribit option surface for ${asset.symbol}: $e';
        diagnostics.add(surfaceError!);
      }
    });

    final spotFuture = pool.run(() async {
      try {
        spotPrice = await _resolutionPriceProvider.getSpotPrice(asset);
        sourcesUsed.add('binance:spot');
      } catch (e) {
        spotError =
            'Failed to fetch resolution spot price for ${asset.symbol}: $e';
        diagnostics.add(spotError!);
      }
    });

    final candleWindow = _computeUnionTouchWindow(
      contracts: contracts,
      asOfUtc: asOfUtc,
    );
    final Future<void> candlesFuture;
    if (candleWindow != null) {
      candlesFuture = pool.run(() async {
        try {
          candles = await _resolutionPriceProvider.getCandles(
            asset,
            candleWindow.startUtc,
            candleWindow.endUtc,
          );
          sourcesUsed.add('binance:klines');
        } catch (e) {
          candleError =
              'Failed to fetch Binance 1m candles for ${asset.symbol} '
              '(${candleWindow.startUtc.toIso8601String()} to '
              '${candleWindow.endUtc.toIso8601String()}): $e';
          diagnostics.add(candleError!);
        }
      });
    } else {
      candlesFuture = Future<void>.value();
    }

    await Future.wait<void>([surfaceFuture, spotFuture, candlesFuture]);

    return _AssetMarketData(
      surface: surface,
      surfaceError: surfaceError,
      spotPrice: spotPrice,
      spotError: spotError,
      candles: candles,
      candleError: candleError,
    );
  }

  _TimeWindow? _computeUnionTouchWindow({
    required List<CryptoContract> contracts,
    required DateTime asOfUtc,
  }) {
    DateTime? minStart;
    DateTime? maxEnd;

    for (final contract in contracts) {
      if (!contract.type.isTouch) continue;
      if (_barrierStateService.isVerifiedHit(contract.conditionId)) continue;
      final obsStart = contract.observationStartUtc;
      if (obsStart == null) continue;

      final effectiveEnd =
          asOfUtc.isBefore(contract.expiryUtc) ? asOfUtc : contract.expiryUtc;
      if (effectiveEnd.isBefore(obsStart)) continue;

      if (minStart == null || obsStart.isBefore(minStart)) {
        minStart = obsStart;
      }
      if (maxEnd == null || effectiveEnd.isAfter(maxEnd)) {
        maxEnd = effectiveEnd;
      }
    }

    if (minStart == null || maxEnd == null || maxEnd.isBefore(minStart)) {
      return null;
    }
    return _TimeWindow(startUtc: minStart, endUtc: maxEnd);
  }

  Future<_ContractMarketData> _fetchContractMarketData({
    required CryptoContract contract,
    required _BoundedAsyncPool pool,
    required Set<String> sourcesUsed,
  }) async {
    OrderBookSnapshot? yesOrderBook;
    OrderBookSnapshot? noOrderBook;
    FeeSchedule? feeSchedule;
    final rowDiagnostics = <String>[];

    final yesFuture = pool.run(() async {
      try {
        yesOrderBook =
            await _polymarketProvider.getOrderBook(contract.yesTokenId);
        sourcesUsed.add('polymarket:clob');
      } catch (e) {
        rowDiagnostics.add(
          'Failed to fetch YES order book (${contract.yesTokenId}): $e',
        );
      }
    });

    final noFuture = pool.run(() async {
      try {
        noOrderBook =
            await _polymarketProvider.getOrderBook(contract.noTokenId);
        sourcesUsed.add('polymarket:clob');
      } catch (e) {
        rowDiagnostics.add(
          'Failed to fetch NO order book (${contract.noTokenId}): $e',
        );
      }
    });

    final feeFuture = pool.run(() async {
      try {
        feeSchedule =
            await _polymarketProvider.getFeeSchedule(contract.conditionId);
      } catch (e) {
        rowDiagnostics.add(
          'Failed to fetch fee schedule (${contract.conditionId}): $e',
        );
      }
    });

    await Future.wait<void>([yesFuture, noFuture, feeFuture]);

    return _ContractMarketData(
      yesOrderBook: yesOrderBook,
      noOrderBook: noOrderBook,
      feeSchedule: feeSchedule,
      diagnostics: rowDiagnostics,
    );
  }

  ScreenerRow _evaluateContract({
    required CryptoContract contract,
    required Set<QualityFlag> parseFlags,
    required _AssetMarketData assetData,
    required _ContractMarketData marketData,
    required DateTime asOfUtc,
    required ScanConfig config,
  }) {
    final additionalFlags = <QualityFlag>{...parseFlags};
    final additionalDiagnostics = <String>[...marketData.diagnostics];

    if (assetData.surfaceError != null) {
      additionalDiagnostics.add(assetData.surfaceError!);
    }
    if (assetData.spotError != null) {
      additionalDiagnostics.add(assetData.spotError!);
    }

    // Evaluate barrier state.
    final BarrierState barrierState;
    if (!contract.type.isTouch) {
      barrierState = BarrierState.notApplicable;
    } else if (_barrierStateService.isVerifiedHit(contract.conditionId)) {
      final cachedEval = _barrierStateService.evaluate(
        contract: contract,
        candles: const [],
        asOfUtc: asOfUtc,
      );
      barrierState = cachedEval.state;
      additionalFlags.addAll(cachedEval.qualityFlags);
      additionalDiagnostics.addAll(cachedEval.diagnostics);
    } else if (assetData.candleError != null) {
      barrierState = BarrierState.unknown;
      additionalFlags.add(QualityFlag.incompletePriceHistory);
      additionalDiagnostics.add(assetData.candleError!);
    } else {
      final barrierEval = _barrierStateService.evaluate(
        contract: contract,
        candles: assetData.candles,
        asOfUtc: asOfUtc,
      );
      barrierState = barrierEval.state;
      additionalFlags.addAll(barrierEval.qualityFlags);
      additionalDiagnostics.addAll(barrierEval.diagnostics);
    }

    // Price against Deribit option surface.
    PricingEstimate? pricing;
    final surface = assetData.surface;
    if (surface != null) {
      if (!contract.type.isTouch) {
        final outcome = _terminalPricer.priceWithDiagnostics(
          contract: contract,
          surface: surface,
          asOfUtc: asOfUtc,
          config: config,
        );
        pricing = outcome.estimate;
        additionalFlags.addAll(outcome.qualityFlags);
        additionalDiagnostics.addAll(outcome.diagnostics);
      } else {
        final outcome = _touchPricer.price(
          contract: contract,
          surface: surface,
          barrierState: barrierState,
          resolutionSpotPrice: assetData.spotPrice,
          asOfUtc: asOfUtc,
          config: config,
        );
        pricing = outcome.estimate;
        additionalFlags.addAll(outcome.qualityFlags);
        additionalDiagnostics.addAll(outcome.diagnostics);
      }
    }

    // Evaluate YES/NO discrepancies and quality gates.
    return _discrepancyCalculator.evaluate(
      contract: contract,
      barrierState: barrierState,
      asOfUtc: asOfUtc,
      config: config,
      pricing: pricing,
      surface: surface,
      yesOrderBook: marketData.yesOrderBook,
      noOrderBook: marketData.noOrderBook,
      feeSchedule: marketData.feeSchedule,
      resolutionSpotPrice: assetData.spotPrice,
      additionalFlags: additionalFlags,
      additionalDiagnostics: additionalDiagnostics,
    );
  }

  static int _compareRows(ScreenerRow a, ScreenerRow b) {
    final aIsSignal = a.status == SignalStatus.researchSignal;
    final bIsSignal = b.status == SignalStatus.researchSignal;
    if (aIsSignal != bIsSignal) {
      return aIsSignal ? -1 : 1;
    }

    final aGap = _bestBufferedGap(a);
    final bGap = _bestBufferedGap(b);
    if (aGap != null && bGap != null) {
      final cmp = bGap.compareTo(aGap);
      if (cmp != 0) return cmp;
    } else if (aGap != null) {
      return -1;
    } else if (bGap != null) {
      return 1;
    }

    return a.contract.conditionId.compareTo(b.contract.conditionId);
  }

  static double? _bestBufferedGap(ScreenerRow row) {
    final yesGap = row.yes?.bufferedGap;
    final noGap = row.no?.bufferedGap;
    if (yesGap == null) return noGap;
    if (noGap == null) return yesGap;
    return yesGap >= noGap ? yesGap : noGap;
  }
}

class _AcceptedContract {
  final CryptoContract contract;
  final Set<QualityFlag> parseFlags;

  const _AcceptedContract({
    required this.contract,
    required this.parseFlags,
  });
}

class _TimeWindow {
  final DateTime startUtc;
  final DateTime endUtc;

  const _TimeWindow({
    required this.startUtc,
    required this.endUtc,
  });
}

class _AssetMarketData {
  final ProbabilitySurface? surface;
  final String? surfaceError;
  final double? spotPrice;
  final String? spotError;
  final List<PriceCandle> candles;
  final String? candleError;

  const _AssetMarketData({
    required this.surface,
    required this.surfaceError,
    required this.spotPrice,
    required this.spotError,
    required this.candles,
    required this.candleError,
  });
}

class _ContractMarketData {
  final OrderBookSnapshot? yesOrderBook;
  final OrderBookSnapshot? noOrderBook;
  final FeeSchedule? feeSchedule;
  final List<String> diagnostics;

  const _ContractMarketData({
    required this.yesOrderBook,
    required this.noOrderBook,
    required this.feeSchedule,
    required this.diagnostics,
  });
}

/// Strictly bounded FIFO async concurrency pool.
class _BoundedAsyncPool {
  final int maxConcurrent;
  int _running = 0;
  final Queue<Completer<void>> _waiters = Queue<Completer<void>>();

  _BoundedAsyncPool(this.maxConcurrent) {
    if (maxConcurrent <= 0) {
      throw ArgumentError.value(maxConcurrent, 'maxConcurrent', 'must be > 0');
    }
  }

  Future<T> run<T>(Future<T> Function() task) async {
    if (_running >= maxConcurrent) {
      final waiter = Completer<void>();
      _waiters.addLast(waiter);
      await waiter.future;
    } else {
      _running++;
    }
    try {
      return await task();
    } finally {
      if (_waiters.isNotEmpty) {
        // Transfer the active slot directly to the next queued waiter.
        _waiters.removeFirst().complete();
      } else {
        _running--;
      }
    }
  }
}
