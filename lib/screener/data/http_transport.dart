import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;

import 'package:http/http.dart' as http;

import '../providers.dart';

/// Exception thrown by [HttpTransport] on HTTP, network, timeout, or JSON
/// decoding failures.
class HttpTransportException implements Exception {
  final String message;
  final Uri uri;
  final int? statusCode;
  final Object? cause;
  final bool isRetryable;

  const HttpTransportException(
    this.message, {
    required this.uri,
    this.statusCode,
    this.cause,
    this.isRetryable = false,
  });

  @override
  String toString() {
    final statusPart = statusCode != null ? ' (HTTP $statusCode)' : '';
    final causePart = cause != null ? ': $cause' : '';
    return 'HttpTransportException$statusPart for $uri: $message$causePart';
  }
}

/// Asynchronous counting semaphore bounding concurrent HTTP requests.
class _AsyncSemaphore {
  final int maxConcurrent;
  int _inFlight = 0;
  final Queue<Completer<void>> _waiters = Queue<Completer<void>>();

  _AsyncSemaphore(this.maxConcurrent) {
    if (maxConcurrent <= 0) {
      throw ArgumentError.value(
        maxConcurrent,
        'maxConcurrent',
        'must be > 0',
      );
    }
  }

  Future<T> withPermit<T>(Future<T> Function() action) async {
    await _acquire();
    try {
      return await action();
    } finally {
      _release();
    }
  }

  Future<void> _acquire() {
    if (_inFlight < maxConcurrent) {
      _inFlight++;
      return Future<void>.value();
    }
    final completer = Completer<void>();
    _waiters.addLast(completer);
    return completer.future;
  }

  void _release() {
    if (_waiters.isNotEmpty) {
      final next = _waiters.removeFirst();
      next.complete();
    } else {
      _inFlight--;
    }
  }
}

/// Strictly read-only GET HTTP transport with concurrency limiting, timeouts,
/// bounded retries (5xx, 429 with `Retry-After`, timeouts, network errors),
/// and JSON decoding.
class HttpTransport {
  static const Duration defaultTimeout = Duration(seconds: 15);
  static const int defaultMaxRetries = 2;
  static const int defaultMaxConcurrentRequests = 4;
  static const Duration defaultBaseBackoff = Duration(milliseconds: 250);
  static const Duration defaultMaxBackoff = Duration(seconds: 10);

  final http.Client _client;
  final bool _ownsClient;
  final Clock clock;
  final Duration timeout;
  final int maxRetries;
  final int maxConcurrentRequests;
  final Duration baseBackoff;
  final Duration maxBackoff;
  final Future<void> Function(Duration) _delay;
  final Map<String, String> _defaultHeaders;
  final _AsyncSemaphore _semaphore;

  HttpTransport({
    http.Client? client,
    Clock? clock,
    this.timeout = defaultTimeout,
    this.maxRetries = defaultMaxRetries,
    this.maxConcurrentRequests = defaultMaxConcurrentRequests,
    this.baseBackoff = defaultBaseBackoff,
    this.maxBackoff = defaultMaxBackoff,
    Future<void> Function(Duration)? delay,
    Map<String, String> defaultHeaders = const {
      'Accept': 'application/json',
    },
  })  : _client = client ?? http.Client(),
        _ownsClient = client == null,
        clock = clock ?? const SystemClock(),
        _delay = delay ?? Future<void>.delayed,
        _defaultHeaders = Map<String, String>.unmodifiable(defaultHeaders),
        _semaphore = _AsyncSemaphore(maxConcurrentRequests) {
    if (timeout <= Duration.zero) {
      throw ArgumentError.value(timeout, 'timeout', 'must be > Duration.zero');
    }
    if (maxRetries < 0) {
      throw ArgumentError.value(maxRetries, 'maxRetries', 'must be >= 0');
    }
    if (baseBackoff < Duration.zero) {
      throw ArgumentError.value(
        baseBackoff,
        'baseBackoff',
        'must be >= Duration.zero',
      );
    }
    if (maxBackoff < Duration.zero) {
      throw ArgumentError.value(
        maxBackoff,
        'maxBackoff',
        'must be >= Duration.zero',
      );
    }
  }

  /// Performs a read-only HTTP GET and returns the raw response body string.
  Future<String> getString(
    Uri uri, {
    Map<String, String>? headers,
  }) async {
    final mergedHeaders = <String, String>{
      ..._defaultHeaders,
      if (headers != null) ...headers,
    };

    for (var attempt = 0; attempt <= maxRetries; attempt++) {
      final hasRetryRemaining = attempt < maxRetries;
      try {
        final response = await _semaphore.withPermit(
          () => _client.get(uri, headers: mergedHeaders).timeout(timeout),
        );

        final statusCode = response.statusCode;
        if (statusCode >= 200 && statusCode < 300) {
          return utf8.decode(response.bodyBytes);
        }

        if (statusCode == 429) {
          if (hasRetryRemaining) {
            final wait = _computeRetryAfterDelay(response.headers, attempt);
            await _delay(wait);
            continue;
          }
          throw HttpTransportException(
            'Rate limited after ${attempt + 1} attempt(s)',
            uri: uri,
            statusCode: statusCode,
            isRetryable: true,
          );
        }

        if (statusCode >= 500 && statusCode < 600) {
          if (hasRetryRemaining) {
            await _delay(_computeExponentialBackoff(attempt));
            continue;
          }
          throw HttpTransportException(
            'Server error after ${attempt + 1} attempt(s)',
            uri: uri,
            statusCode: statusCode,
            isRetryable: true,
          );
        }

        throw HttpTransportException(
          'Unexpected HTTP status $statusCode',
          uri: uri,
          statusCode: statusCode,
          isRetryable: false,
        );
      } on HttpTransportException {
        rethrow;
      } on TimeoutException catch (error) {
        if (hasRetryRemaining) {
          await _delay(_computeExponentialBackoff(attempt));
          continue;
        }
        throw HttpTransportException(
          'Request timed out after ${timeout.inMilliseconds}ms',
          uri: uri,
          cause: error,
          isRetryable: true,
        );
      } on http.ClientException catch (error) {
        if (hasRetryRemaining) {
          await _delay(_computeExponentialBackoff(attempt));
          continue;
        }
        throw HttpTransportException(
          'Network error during GET request',
          uri: uri,
          cause: error,
          isRetryable: true,
        );
      } catch (error) {
        if (hasRetryRemaining) {
          await _delay(_computeExponentialBackoff(attempt));
          continue;
        }
        throw HttpTransportException(
          'Unexpected transport error during GET request',
          uri: uri,
          cause: error,
          isRetryable: true,
        );
      }
    }

    // Unreachable because the loop always returns or throws on the last attempt.
    throw HttpTransportException(
      'Exhausted retries for GET request',
      uri: uri,
      isRetryable: true,
    );
  }

  /// Performs a read-only HTTP GET and decodes the response body as JSON.
  Future<Object?> getJson(
    Uri uri, {
    Map<String, String>? headers,
  }) async {
    final body = await getString(uri, headers: headers);
    try {
      return jsonDecode(body);
    } on FormatException catch (error) {
      throw HttpTransportException(
        'Malformed JSON response',
        uri: uri,
        cause: error,
        isRetryable: false,
      );
    }
  }

  /// Performs a read-only HTTP GET and validates that the decoded JSON root is
  /// a JSON object (`Map<String, Object?>`).
  Future<Map<String, Object?>> getJsonObject(
    Uri uri, {
    Map<String, String>? headers,
  }) async {
    final decoded = await getJson(uri, headers: headers);
    if (decoded is! Map) {
      throw HttpTransportException(
        'Expected JSON object but got ${decoded.runtimeType}',
        uri: uri,
        isRetryable: false,
      );
    }
    return Map<String, Object?>.from(decoded);
  }

  /// Performs a read-only HTTP GET and validates that the decoded JSON root is
  /// a JSON array (`List<Object?>`).
  Future<List<Object?>> getJsonList(
    Uri uri, {
    Map<String, String>? headers,
  }) async {
    final decoded = await getJson(uri, headers: headers);
    if (decoded is! List) {
      throw HttpTransportException(
        'Expected JSON array but got ${decoded.runtimeType}',
        uri: uri,
        isRetryable: false,
      );
    }
    return List<Object?>.from(decoded);
  }

  /// Closes the underlying [http.Client] if owned by this transport.
  void close() {
    if (_ownsClient) {
      _client.close();
    }
  }

  Duration _computeExponentialBackoff(int attempt) {
    final factor = math.pow(2, attempt).toInt();
    final rawMs = baseBackoff.inMilliseconds * factor;
    return _clampDuration(Duration(milliseconds: rawMs));
  }

  Duration _computeRetryAfterDelay(
    Map<String, String> headers,
    int attempt,
  ) {
    final rawHeader = _lookupHeaderCaseInsensitive(headers, 'retry-after');
    if (rawHeader != null) {
      final parsed = _parseRetryAfter(rawHeader, clock.nowUtc());
      if (parsed != null) {
        return _clampDuration(parsed);
      }
    }
    return _computeExponentialBackoff(attempt);
  }

  Duration _clampDuration(Duration value) {
    if (value < Duration.zero) {
      return Duration.zero;
    }
    if (value > maxBackoff) {
      return maxBackoff;
    }
    return value;
  }

  static String? _lookupHeaderCaseInsensitive(
    Map<String, String> headers,
    String targetLowerCase,
  ) {
    final direct = headers[targetLowerCase];
    if (direct != null) {
      return direct;
    }
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == targetLowerCase) {
        return entry.value;
      }
    }
    return null;
  }

  static Duration? _parseRetryAfter(String raw, DateTime nowUtc) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return null;
    }

    final seconds = int.tryParse(trimmed);
    if (seconds != null) {
      return seconds <= 0 ? Duration.zero : Duration(seconds: seconds);
    }

    final httpDate = _parseHttpDate(trimmed);
    if (httpDate != null) {
      final diff = httpDate.difference(nowUtc.toUtc());
      return diff.isNegative ? Duration.zero : diff;
    }

    return null;
  }

  /// Parses an RFC 1123 HTTP-date string (e.g. `Wed, 21 Oct 2015 07:28:00 GMT`)
  /// without relying on `dart:io`, preserving web compatibility.
  static DateTime? _parseHttpDate(String value) {
    final match = _rfc1123Regex.firstMatch(value);
    if (match == null) {
      return null;
    }
    final day = int.tryParse(match.group(1)!);
    final month = _httpMonths[match.group(2)!.toLowerCase()];
    final year = int.tryParse(match.group(3)!);
    final hour = int.tryParse(match.group(4)!);
    final minute = int.tryParse(match.group(5)!);
    final second = int.tryParse(match.group(6)!);
    if (day == null ||
        month == null ||
        year == null ||
        hour == null ||
        minute == null ||
        second == null) {
      return null;
    }
    if (day < 1 || day > 31 || hour > 23 || minute > 59 || second > 60) {
      return null;
    }
    return DateTime.utc(year, month, day, hour, minute, second);
  }

  static final RegExp _rfc1123Regex = RegExp(
    r'^[A-Za-z]{3},\s+(\d{1,2})\s+([A-Za-z]{3})\s+(\d{4})\s+'
    r'(\d{2}):(\d{2}):(\d{2})\s+GMT$',
  );

  static const Map<String, int> _httpMonths = {
    'jan': 1,
    'feb': 2,
    'mar': 3,
    'apr': 4,
    'may': 5,
    'jun': 6,
    'jul': 7,
    'aug': 8,
    'sep': 9,
    'oct': 10,
    'nov': 11,
    'dec': 12,
  };
}
