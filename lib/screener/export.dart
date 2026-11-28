import 'dart:convert';

import 'models.dart';

/// Pure Dart serializer for exporting [ScanResult] payloads to JSON and
/// RFC-4180 compliant CSV.
///
/// Web-compatible (no `dart:io` imports).
class ScreenerExporter {
  /// Canonical CSV header column order.
  static const List<String> csvColumns = <String>[
    'conditionId',
    'marketId',
    'asset',
    'contractType',
    'strike',
    'expiryUtc',
    'barrierState',
    'status',
    'pricingModel',
    'matchType',
    'deribitProbYes',
    'yesBestAsk',
    'yesVwap',
    'yesFeePerShare',
    'yesBufferedGap',
    'noBestAsk',
    'noVwap',
    'noFeePerShare',
    'noBufferedGap',
    'qualityFlags',
    'question',
    'eventSlug',
  ];

  const ScreenerExporter();

  /// Serializes [result] into a JSON string.
  ///
  /// When [includeUnsupported] is `false`, rows with
  /// [SignalStatus.unsupported] are excluded and `rejectedMarkets` is emitted
  /// as an empty list. When [pretty] is `true`, the JSON is indented with two
  /// spaces.
  String toJsonString(
    ScanResult result, {
    bool includeUnsupported = false,
    bool pretty = true,
  }) {
    final rows = includeUnsupported
        ? result.rows
        : result.rows
            .where((row) => row.status != SignalStatus.unsupported)
            .toList(growable: false);

    final rejectedMarkets =
        includeUnsupported ? result.rejectedMarkets : const <RejectedMarket>[];

    final payload = <String, Object?>{
      'scannedAtUtc': result.scannedAtUtc.toUtc().toIso8601String(),
      'config': result.config.toJson(),
      'rows': rows.map((r) => r.toJson()).toList(growable: false),
      'rejectedMarkets':
          rejectedMarkets.map((m) => m.toJson()).toList(growable: false),
      'diagnostics': result.diagnostics,
      'sourcesUsed': result.sourcesUsed,
    };

    if (pretty) {
      return const JsonEncoder.withIndent('  ').convert(payload);
    }
    return jsonEncode(payload);
  }

  /// Serializes [result] into an RFC-4180 compliant CSV string.
  ///
  /// Missing or non-finite numeric values are always rendered as empty string
  /// `""`, never `0` or `-1`. When [includeUnsupported] is `true`, rows with
  /// [SignalStatus.unsupported] and any [ScanResult.rejectedMarkets] entries
  /// are included.
  String toCsvString(
    ScanResult result, {
    bool includeUnsupported = false,
  }) {
    final buffer = StringBuffer();
    buffer.writeln(_encodeCsvRow(csvColumns));

    for (final row in result.rows) {
      if (!includeUnsupported && row.status == SignalStatus.unsupported) {
        continue;
      }
      buffer.writeln(_encodeCsvRow(_rowToCsvFields(row)));
    }

    if (includeUnsupported) {
      for (final rejected in result.rejectedMarkets) {
        buffer.writeln(_encodeCsvRow(_rejectedToCsvFields(rejected)));
      }
    }

    return buffer.toString();
  }

  static List<String> _rowToCsvFields(ScreenerRow row) {
    return <String>[
      row.contract.conditionId,
      row.contract.marketId,
      row.contract.asset.symbol,
      row.contract.type.name,
      _formatNumeric(row.contract.strike),
      row.contract.expiryUtc.toUtc().toIso8601String(),
      row.barrierState.name,
      row.status.name,
      row.pricing?.model?.name ?? '',
      row.pricing?.matchType.name ?? '',
      _formatNumeric(row.pricing?.probabilityYes),
      _formatNumeric(row.yes?.bestAsk),
      _formatNumeric(row.yes?.executableAveragePrice),
      _formatNumeric(row.yes?.feePerShare),
      _formatNumeric(row.yes?.bufferedGap),
      _formatNumeric(row.no?.bestAsk),
      _formatNumeric(row.no?.executableAveragePrice),
      _formatNumeric(row.no?.feePerShare),
      _formatNumeric(row.no?.bufferedGap),
      _formatFlags(row.qualityFlags),
      row.contract.question,
      row.contract.eventSlug ?? '',
    ];
  }

  static List<String> _rejectedToCsvFields(RejectedMarket rejected) {
    return <String>[
      rejected.conditionId ?? '',
      rejected.marketId,
      '',
      '',
      '',
      '',
      '',
      SignalStatus.unsupported.name,
      '',
      '',
      '',
      '',
      '',
      '',
      '',
      '',
      '',
      '',
      '',
      _formatFlags(rejected.qualityFlags),
      rejected.question ?? '',
      rejected.slug ?? '',
    ];
  }

  static String _formatNumeric(double? value) {
    if (value == null || !value.isFinite) {
      return '';
    }
    return value.toString();
  }

  static String _formatFlags(Set<QualityFlag> flags) {
    if (flags.isEmpty) {
      return '';
    }
    final sorted = flags.map((f) => f.name).toList()..sort();
    return sorted.join(';');
  }

  static String _encodeCsvRow(List<String> fields) {
    return fields.map(_escapeCsvField).join(',');
  }

  /// Escapes a single CSV field according to RFC-4180.
  static String _escapeCsvField(String value) {
    final needsQuoting = value.contains(',') ||
        value.contains('"') ||
        value.contains('\n') ||
        value.contains('\r');
    if (!needsQuoting) {
      return value;
    }
    final doubledQuotes = value.replaceAll('"', '""');
    return '"$doubledQuotes"';
  }
}
