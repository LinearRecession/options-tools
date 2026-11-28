import 'dart:convert';

import '../models.dart';

/// Matched YES and NO CLOB token identifiers for a binary Polymarket market.
class BinaryTokenIds {
  final String yesTokenId;
  final String noTokenId;

  const BinaryTokenIds({
    required this.yesTokenId,
    required this.noTokenId,
  });
}

/// Stateless DTO parser for Polymarket Gamma and CLOB JSON payloads.
class PolymarketDto {
  const PolymarketDto._();

  /// Parses a single Gamma `/markets` JSON object into a [RawPolymarketMarket].
  ///
  /// Throws [FormatException] if required identifiers are missing or if
  /// `outcomes` / `clobTokenIds` are malformed.
  static RawPolymarketMarket parseGammaMarket(Map<String, Object?> json) {
    final id = _requireNonEmptyString(json['id'], 'id');
    final conditionId =
        _requireNonEmptyString(json['conditionId'], 'conditionId');
    final slug = _optionalString(json['slug']) ?? '';
    final question = _requireNonEmptyString(json['question'], 'question');
    final description = _optionalString(json['description']) ?? '';
    final resolutionSource = _optionalTrimmedString(json['resolutionSource']);
    final eventSlug = _extractEventSlug(json);

    final startDate = _parseOptionalIsoUtc(json['startDate'], 'startDate');
    final endDate = _parseOptionalIsoUtc(json['endDate'], 'endDate');

    final outcomes = _parseStringListField(json['outcomes'], 'outcomes');
    final clobTokenIds =
        _parseStringListField(json['clobTokenIds'], 'clobTokenIds');

    final active = _parseBool(json['active'], defaultValue: false);
    final closed = _parseBool(json['closed'], defaultValue: false);
    final acceptingOrders =
        _parseBool(json['acceptingOrders'], defaultValue: false);
    final enableOrderBook =
        _parseBool(json['enableOrderBook'], defaultValue: false);

    final feesEnabled = _parseOptionalBool(json['feesEnabled'], 'feesEnabled');
    final feeType = _optionalTrimmedString(json['feeType']);
    final feeSchedule = _parseOptionalJsonMap(json['feeSchedule']);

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
      active: active,
      closed: closed,
      acceptingOrders: acceptingOrders,
      enableOrderBook: enableOrderBook,
      feesEnabled: feesEnabled,
      feeType: feeType,
      feeSchedule: feeSchedule,
      rawJson: json,
    );
  }

  /// Extracts `yesTokenId` and `noTokenId` by matching actual outcome labels
  /// (`"yes"` / `"no"`, case-insensitive) rather than assuming array order.
  ///
  /// Returns `null` if the market is not a clean binary Yes/No market, if the
  /// arrays have mismatched lengths, if labels are missing/duplicated, or if
  /// either token ID is empty or identical.
  static BinaryTokenIds? extractYesNoTokenIds(
    List<String> outcomes,
    List<String> clobTokenIds,
  ) {
    if (outcomes.length != 2 || clobTokenIds.length != 2) {
      return null;
    }

    String? yesTokenId;
    String? noTokenId;

    for (var i = 0; i < outcomes.length; i++) {
      final label = outcomes[i].trim().toLowerCase();
      final tokenId = clobTokenIds[i].trim();
      if (tokenId.isEmpty) {
        return null;
      }
      if (label == 'yes') {
        if (yesTokenId != null) {
          return null;
        }
        yesTokenId = tokenId;
      } else if (label == 'no') {
        if (noTokenId != null) {
          return null;
        }
        noTokenId = tokenId;
      } else {
        return null;
      }
    }

    if (yesTokenId == null || noTokenId == null || yesTokenId == noTokenId) {
      return null;
    }

    return BinaryTokenIds(yesTokenId: yesTokenId, noTokenId: noTokenId);
  }

  /// Convenience wrapper around [extractYesNoTokenIds] for a
  /// [RawPolymarketMarket].
  static BinaryTokenIds? extractYesNoTokenIdsFromMarket(
    RawPolymarketMarket market,
  ) =>
      extractYesNoTokenIds(market.outcomes, market.clobTokenIds);

  /// Parses a verified [FeeSchedule] from a [RawPolymarketMarket].
  ///
  /// - When `feesEnabled == false`, returns a zero-verified [FeeSchedule].
  /// - When `feesEnabled == true`, parses `feeSchedule` (`rate`, `exponent`,
  ///   `takerOnly`, `rebateRate`). If `feeSchedule` is missing or malformed,
  ///   returns `null` (never invents zero).
  /// - When `feesEnabled == null`, fails closed and returns `null`.
  static FeeSchedule? parseFeeSchedule(RawPolymarketMarket market) =>
      parseFeeScheduleFields(
        feesEnabled: market.feesEnabled,
        feeType: market.feeType,
        feeSchedule: market.feeSchedule,
      );

  /// Parses a verified [FeeSchedule] from raw Gamma fee fields.
  static FeeSchedule? parseFeeScheduleFields({
    required bool? feesEnabled,
    String? feeType,
    Map<String, Object?>? feeSchedule,
  }) {
    if (feesEnabled == null) {
      return null;
    }

    if (!feesEnabled) {
      return FeeSchedule(
        feeType: feeType,
        rate: 0.0,
        exponent: 1.0,
        takerOnly: true,
        rebateRate: 0.0,
        feesEnabled: false,
        isZeroVerified: true,
      );
    }

    if (feeSchedule == null) {
      return null;
    }

    final rate = _tryParseNonNegativeDouble(feeSchedule['rate']);
    if (rate == null) {
      return null;
    }

    double? exponent;
    if (feeSchedule.containsKey('exponent') &&
        feeSchedule['exponent'] != null) {
      exponent = _tryParseNonNegativeDouble(feeSchedule['exponent']);
      if (exponent == null) {
        return null;
      }
    }

    var takerOnly = true;
    if (feeSchedule.containsKey('takerOnly') &&
        feeSchedule['takerOnly'] != null) {
      final rawTakerOnly = feeSchedule['takerOnly'];
      if (rawTakerOnly is! bool) {
        return null;
      }
      takerOnly = rawTakerOnly;
    }

    double? rebateRate;
    if (feeSchedule.containsKey('rebateRate') &&
        feeSchedule['rebateRate'] != null) {
      rebateRate = _tryParseNonNegativeDouble(feeSchedule['rebateRate']);
      if (rebateRate == null) {
        return null;
      }
    }

    return FeeSchedule(
      feeType: feeType,
      rate: rate,
      exponent: exponent,
      takerOnly: takerOnly,
      rebateRate: rebateRate,
      feesEnabled: true,
      isZeroVerified: rate == 0.0,
    );
  }

  /// Parses a Polymarket CLOB `/book` JSON object into an [OrderBookSnapshot].
  ///
  /// Handles numeric fields arriving as either JSON strings or numbers, sorts
  /// bids descending and asks ascending, preserves crossed books without
  /// swapping levels, and throws [FormatException] on malformed levels or
  /// mismatched `asset_id`.
  static OrderBookSnapshot parseOrderBook(
    Map<String, Object?> json, {
    required String tokenId,
    required DateTime receivedAtUtc,
  }) {
    final normalizedTokenId = tokenId.trim();
    if (normalizedTokenId.isEmpty) {
      throw ArgumentError.value(tokenId, 'tokenId', 'must not be empty');
    }

    final assetId = _optionalTrimmedString(json['asset_id']);
    if (assetId != null && assetId != normalizedTokenId) {
      throw FormatException(
        'Order book asset_id ($assetId) does not match requested tokenId '
        '($normalizedTokenId)',
      );
    }

    final bids = _parseOrderBookLevels(json['bids'], 'bids')
      ..sort((a, b) => b.price.compareTo(a.price));
    final asks = _parseOrderBookLevels(json['asks'], 'asks')
      ..sort((a, b) => a.price.compareTo(b.price));

    final exchangeTimestampUtc = _parseOrderBookTimestamp(json['timestamp']);
    final tickSize = _parseOptionalPositiveDouble(
      json['tick_size'],
      'tick_size',
    );
    final minimumOrderSize = _parseOptionalPositiveDouble(
      json['min_order_size'],
      'min_order_size',
    );

    return OrderBookSnapshot(
      tokenId: normalizedTokenId,
      exchangeTimestampUtc: exchangeTimestampUtc,
      receivedAtUtc: receivedAtUtc.toUtc(),
      bids: bids,
      asks: asks,
      tickSize: tickSize,
      minimumOrderSize: minimumOrderSize,
    );
  }

  static List<OrderBookLevel> _parseOrderBookLevels(
    Object? raw,
    String fieldName,
  ) {
    if (raw == null) {
      return <OrderBookLevel>[];
    }
    if (raw is! List) {
      throw FormatException('Expected List for $fieldName');
    }
    final levels = <OrderBookLevel>[];
    for (var i = 0; i < raw.length; i++) {
      final entry = raw[i];
      if (entry is! Map) {
        throw FormatException(
          'Malformed order book level at $fieldName[$i]: expected Map',
        );
      }
      final price = _parseRequiredDouble(
        entry['price'],
        '$fieldName[$i].price',
      );
      final size = _parseRequiredDouble(
        entry['size'],
        '$fieldName[$i].size',
      );
      if (price < 0.0 || price > 1.0) {
        throw FormatException(
          'Out-of-range price ($price) at $fieldName[$i]',
        );
      }
      if (size <= 0.0) {
        throw FormatException(
          'Non-positive size ($size) at $fieldName[$i]',
        );
      }
      levels.add(OrderBookLevel(price: price, size: size));
    }
    return levels;
  }

  static DateTime? _parseOrderBookTimestamp(Object? raw) {
    if (raw == null) {
      return null;
    }
    if (raw is int) {
      return _epochToUtc(raw);
    }
    if (raw is num) {
      if (!raw.isFinite) {
        throw const FormatException('Order book timestamp must be finite');
      }
      return _epochToUtc(raw.round());
    }
    if (raw is String) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) {
        return null;
      }
      final asInt = int.tryParse(trimmed);
      if (asInt != null) {
        return _epochToUtc(asInt);
      }
      final asIso = DateTime.tryParse(trimmed);
      if (asIso != null) {
        return asIso.toUtc();
      }
      throw FormatException('Invalid order book timestamp: "$raw"');
    }
    throw FormatException('Unsupported order book timestamp type: $raw');
  }

  static DateTime _epochToUtc(int value) {
    if (value < 0) {
      throw FormatException('Negative order book timestamp: $value');
    }
    // 10^11 ms is year 1973; smaller positive values are epoch seconds.
    final epochMs = value >= 100000000000 ? value : value * 1000;
    return DateTime.fromMillisecondsSinceEpoch(epochMs, isUtc: true);
  }

  static List<String> _parseStringListField(Object? raw, String fieldName) {
    if (raw == null) {
      return const <String>[];
    }
    Object? value = raw;
    if (value is String) {
      final trimmed = value.trim();
      if (trimmed.isEmpty) {
        return const <String>[];
      }
      try {
        value = jsonDecode(trimmed);
      } on FormatException catch (error) {
        throw FormatException(
          'Malformed JSON-encoded array in $fieldName: ${error.message}',
        );
      }
    }
    if (value is! List) {
      throw FormatException(
        'Expected array or JSON-encoded array for $fieldName',
      );
    }
    final result = <String>[];
    for (var i = 0; i < value.length; i++) {
      final item = value[i];
      if (item is String) {
        result.add(item);
      } else if (item is int || item is num) {
        result.add(item.toString());
      } else {
        throw FormatException(
          'Unsupported element at $fieldName[$i]: $item',
        );
      }
    }
    return result;
  }

  static String? _extractEventSlug(Map<String, Object?> json) {
    final direct = _optionalTrimmedString(json['eventSlug']);
    if (direct != null) {
      return direct;
    }
    final events = json['events'];
    if (events is List && events.isNotEmpty) {
      final first = events.first;
      if (first is Map) {
        return _optionalTrimmedString(first['slug']);
      }
    }
    return null;
  }

  static Map<String, Object?>? _parseOptionalJsonMap(Object? raw) {
    if (raw == null) {
      return null;
    }
    if (raw is Map) {
      return Map<String, Object?>.from(raw);
    }
    if (raw is String) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) {
        return null;
      }
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map) {
          return Map<String, Object?>.from(decoded);
        }
      } on FormatException {
        return null;
      }
    }
    return null;
  }

  static String _requireNonEmptyString(Object? raw, String fieldName) {
    if (raw is String) {
      final trimmed = raw.trim();
      if (trimmed.isNotEmpty) {
        return trimmed;
      }
    } else if (raw is int) {
      return raw.toString();
    }
    throw FormatException('Missing or empty required field "$fieldName"');
  }

  static String? _optionalString(Object? raw) {
    if (raw == null) {
      return null;
    }
    if (raw is String) {
      return raw;
    }
    return raw.toString();
  }

  static String? _optionalTrimmedString(Object? raw) {
    if (raw == null) {
      return null;
    }
    final str = raw is String ? raw.trim() : raw.toString().trim();
    return str.isEmpty ? null : str;
  }

  static DateTime? _parseOptionalIsoUtc(Object? raw, String fieldName) {
    if (raw == null) {
      return null;
    }
    if (raw is String) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) {
        return null;
      }
      final parsed = DateTime.tryParse(trimmed);
      if (parsed == null) {
        throw FormatException('Invalid ISO-8601 timestamp in $fieldName: $raw');
      }
      return parsed.toUtc();
    }
    throw FormatException('Unsupported timestamp type in $fieldName: $raw');
  }

  static bool _parseBool(Object? raw, {required bool defaultValue}) {
    if (raw == null) {
      return defaultValue;
    }
    if (raw is bool) {
      return raw;
    }
    if (raw is String) {
      final lower = raw.trim().toLowerCase();
      if (lower == 'true') return true;
      if (lower == 'false') return false;
    }
    return defaultValue;
  }

  static bool? _parseOptionalBool(Object? raw, String fieldName) {
    if (raw == null) {
      return null;
    }
    if (raw is bool) {
      return raw;
    }
    if (raw is String) {
      final lower = raw.trim().toLowerCase();
      if (lower == 'true') return true;
      if (lower == 'false') return false;
    }
    throw FormatException('Invalid boolean value in $fieldName: $raw');
  }

  static double _parseRequiredDouble(Object? raw, String fieldName) {
    final parsed = _tryParseFiniteDouble(raw);
    if (parsed == null) {
      throw FormatException('Invalid numeric value for $fieldName: $raw');
    }
    return parsed;
  }

  static double? _parseOptionalPositiveDouble(Object? raw, String fieldName) {
    if (raw == null) {
      return null;
    }
    if (raw is String && raw.trim().isEmpty) {
      return null;
    }
    final parsed = _tryParseFiniteDouble(raw);
    if (parsed == null || parsed <= 0.0) {
      throw FormatException(
        'Invalid positive numeric value for $fieldName: $raw',
      );
    }
    return parsed;
  }

  static double? _tryParseNonNegativeDouble(Object? raw) {
    final parsed = _tryParseFiniteDouble(raw);
    if (parsed == null || parsed < 0.0) {
      return null;
    }
    return parsed;
  }

  static double? _tryParseFiniteDouble(Object? raw) {
    if (raw is num) {
      final value = raw.toDouble();
      return value.isFinite ? value : null;
    }
    if (raw is String) {
      final parsed = double.tryParse(raw.trim());
      return (parsed != null && parsed.isFinite) ? parsed : null;
    }
    return null;
  }
}
