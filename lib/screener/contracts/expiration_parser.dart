import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

/// Diagnostic classification for deterministic Eastern/UTC timestamp resolution.
enum ExpirationErrorKind {
  invalidCalendarDate,
  nonExistentDstTime,
  ambiguousDstTime,
  missingDate,
  missingTime,
  missingYear,
  missingTimezone,
  unsupportedTimezone,
  conflictingDates,
  conflictingTimes,
  missingObservationStart,
  invalidWindowOrder,
}

/// Result of resolving an Eastern (`America/New_York`) wall-clock timestamp or
/// standalone date-time string to UTC.
class TimeResolutionResult {
  final DateTime? utc;
  final ExpirationErrorKind? errorKind;
  final String? errorMessage;

  const TimeResolutionResult._({
    this.utc,
    this.errorKind,
    this.errorMessage,
  });

  factory TimeResolutionResult.valid(DateTime utc) {
    return TimeResolutionResult._(utc: utc.toUtc());
  }

  factory TimeResolutionResult.failure(
    ExpirationErrorKind kind,
    String message,
  ) {
    return TimeResolutionResult._(
      errorKind: kind,
      errorMessage: message,
    );
  }

  bool get isValid => utc != null && errorKind == null;
}

/// Result of parsing a terminal contract's observation deadline.
class ExpiryDeadlineResult {
  final DateTime? expiryUtc;
  final ExpirationErrorKind? errorKind;
  final String? errorMessage;

  const ExpiryDeadlineResult._({
    this.expiryUtc,
    this.errorKind,
    this.errorMessage,
  });

  factory ExpiryDeadlineResult.valid(DateTime expiryUtc) {
    return ExpiryDeadlineResult._(expiryUtc: expiryUtc.toUtc());
  }

  factory ExpiryDeadlineResult.failure(
    ExpirationErrorKind kind,
    String message,
  ) {
    return ExpiryDeadlineResult._(
      errorKind: kind,
      errorMessage: message,
    );
  }

  bool get isValid => expiryUtc != null && errorKind == null;
}

/// Result of parsing a touch contract's observation window `[start, end]`.
class TouchWindowResult {
  final DateTime? observationStartUtc;
  final DateTime? expiryUtc;
  final ExpirationErrorKind? errorKind;
  final String? errorMessage;

  const TouchWindowResult._({
    this.observationStartUtc,
    this.expiryUtc,
    this.errorKind,
    this.errorMessage,
  });

  factory TouchWindowResult.valid({
    required DateTime observationStartUtc,
    required DateTime expiryUtc,
  }) {
    return TouchWindowResult._(
      observationStartUtc: observationStartUtc.toUtc(),
      expiryUtc: expiryUtc.toUtc(),
    );
  }

  factory TouchWindowResult.failure(
    ExpirationErrorKind kind,
    String message,
  ) {
    return TouchWindowResult._(
      errorKind: kind,
      errorMessage: message,
    );
  }

  bool get isValid =>
      observationStartUtc != null && expiryUtc != null && errorKind == null;
}

class _ParsedDate {
  final int? year;
  final int month;
  final int? day;
  final bool hasDay;

  const _ParsedDate({
    this.year,
    required this.month,
    this.day,
  }) : hasDay = day != null;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is _ParsedDate &&
            year == other.year &&
            month == other.month &&
            day == other.day;
  }

  @override
  int get hashCode => Object.hash(year, month, day);
}

enum _TzKind { eastern, utc }

class _ParsedTime {
  final int hour;
  final int minute;
  final int second;
  final _TzKind? tzKind;

  const _ParsedTime({
    required this.hour,
    required this.minute,
    this.second = 0,
    this.tzKind,
  });

  bool sameWallClockAndZone(_ParsedTime other) =>
      hour == other.hour &&
      minute == other.minute &&
      second == other.second &&
      tzKind == other.tzKind;
}

/// Deterministic IANA timezone (`America/New_York`) and Polymarket expiration
/// / observation-window parser.
class ExpirationParser {
  static const String easternTimeZoneName = 'America/New_York';
  static bool _timeZonesInitialized = false;

  const ExpirationParser();

  /// Idempotently initializes the embedded IANA timezone database.
  static void ensureTimeZonesInitialized() {
    if (!_timeZonesInitialized || tz.timeZoneDatabase.locations.isEmpty) {
      tz_data.initializeTimeZones();
      _timeZonesInitialized = true;
    }
  }

  /// Returns the `America/New_York` IANA [tz.Location].
  static tz.Location get easternLocation {
    ensureTimeZonesInitialized();
    return tz.getLocation(easternTimeZoneName);
  }

  static const Map<String, int> _monthNames = {
    'january': 1,
    'jan': 1,
    'february': 2,
    'feb': 2,
    'march': 3,
    'mar': 3,
    'april': 4,
    'apr': 4,
    'may': 5,
    'june': 6,
    'jun': 6,
    'july': 7,
    'jul': 7,
    'august': 8,
    'aug': 8,
    'september': 9,
    'sept': 9,
    'sep': 9,
    'october': 10,
    'oct': 10,
    'november': 11,
    'nov': 11,
    'december': 12,
    'dec': 12,
  };

  static const String _monthPattern =
      r'(?:January|Jan|February|Feb|March|Mar|April|Apr|May|June|Jun|July|Jul|August|Aug|September|Sept|Sep|October|Oct|November|Nov|December|Dec)';

  static final RegExp _isoTimestampRegex = RegExp(
    r'\b(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(?::(\d{2}))?(?:\.\d+)?(Z|[+-]\d{2}:?\d{2})\b',
  );

  static final RegExp _monthDayYearRegex = RegExp(
    '\\b($_monthPattern)\\.?\\s+(\\d{1,2})(?:st|nd|rd|th)?(?:\\s*,?\\s*(20\\d{2}))?\\b',
    caseSensitive: false,
  );

  static final RegExp _dayMonthYearRegex = RegExp(
    '\\b(\\d{1,2})(?:st|nd|rd|th)?\\s+(?:of\\s+)?($_monthPattern)\\.?(?:\\s*,?\\s*(20\\d{2}))?\\b',
    caseSensitive: false,
  );

  static final RegExp _isoDateRegex = RegExp(r'\b(20\d{2})-(\d{2})-(\d{2})\b');

  static final RegExp _slashDateRegex = RegExp(
    r'\b(\d{1,2})/(\d{1,2})/(20\d{2})\b',
  );

  static final RegExp _monthOnlyRegex = RegExp(
    '\\b(?:in|during|for)\\s+($_monthPattern)\\.?(?:\\s*,?\\s*(20\\d{2}))?(?!\\s+\\d)(?!\\s+(?:be|resolve|have|change|vary|not)\\b)',
    caseSensitive: false,
  );

  static final RegExp _monthYearStandaloneRegex = RegExp(
    '\\b($_monthPattern)\\.?\\s+(20\\d{2})\\b',
    caseSensitive: false,
  );

  static final RegExp _timeWithZoneRegex = RegExp(
    r'\b(?:(\d{1,2}):(\d{2})(?::(\d{2}))?\s*(AM|PM)?|(\d{1,2})\s*(AM|PM)|noon|12(?::00)?\s*noon)\s*(?:in\s+the\s+)?(ET|EST|EDT|Eastern(?:\s+Time)?|UTC|GMT|PST|PDT|PT|CST|CDT|CT|MST|MDT|MT|CET|CEST|BST|IST|JST|SGT)(?:\s+timezone)?(?:\s*\(\s*(noon|midnight)\s*\))?',
    caseSensitive: false,
  );

  static final RegExp _bareTimeRegex = RegExp(
    r'\b(?:at|closing\s+at|from|to|until)\s+(?:(\d{1,2}):(\d{2})(?::(\d{2}))?\s*(AM|PM)?|(\d{1,2})\s*(AM|PM)|noon|midnight)\b',
    caseSensitive: false,
  );

  static final RegExp _unprefixedBareTimeRegex = RegExp(
    r'\b(?:(\d{1,2}):(\d{2})(?::(\d{2}))?\s*(AM|PM)?|(\d{1,2})\s*(AM|PM)|noon|midnight)\b',
    caseSensitive: false,
  );

  static final RegExp _maskDatesForBareTimeRegex = RegExp(
    '\\b(?:20\\d{2}-\\d{2}-\\d{2}|\\d{1,2}/\\d{1,2}/20\\d{2}|$_monthPattern\\.?\\s+\\d{1,2}(?:st|nd|rd|th)?(?:\\s*,?\\s*20\\d{2})?|\\d{1,2}(?:st|nd|rd|th)?\\s+(?:of\\s+)?$_monthPattern\\.?(?:\\s*,?\\s*20\\d{2})?)\\b',
    caseSensitive: false,
  );

  static final RegExp _slugYearRegex = RegExp(
    r'(?:^|[-_/\s])(20\d{2})(?=$|[-_/\s])',
  );

  static final RegExp _monthlyRuleRegex = RegExp(
    r'during\s+the\s+month\s+specified\s+in\s+the\s+title|from\s+([^\n,;()]+?)\s+on\s+the\s+(?:first|1st)\s+day\s+to\s+([^\n,;()]+?)\s+on\s+the\s+last(?:\s+day)?',
    caseSensitive: false,
  );

  static final RegExp _monthlyBoundsRegex = RegExp(
    r'from\s+([^\n,;()]+?)\s+on\s+the\s+(?:first|1st)\s+day\s+to\s+([^\n,;()]+?)\s+on\s+the\s+last(?:\s+day)?',
    caseSensitive: false,
  );

  static final RegExp _explicitWindowFromToRegex = RegExp(
    r'\b(?:from|between)\s+([^\n.;]+?)\s+(?:to|and|through|until)\s+([^\n.;()]+)',
    caseSensitive: false,
  );

  static final RegExp _trailingTimeWindowRegex = RegExp(
    r'\(\s*(?:from\s+)?(\d{1,2}:\d{2}\s*(?:AM|PM)?\s*(?:ET|EST|EDT|UTC|GMT)?)\s+(?:to|-|through|until)\s+(\d{1,2}:\d{2}\s*(?:AM|PM)?\s*(?:ET|EST|EDT|UTC|GMT))\s*\)',
    caseSensitive: false,
  );

  static final RegExp _marketCreationStartRegex = RegExp(
    r'\b(?:market\s+creation|creation\s+of\s+(?:the|this)\s+market|start\s+date)\b',
    caseSensitive: false,
  );

  /// Converts an `America/New_York` wall-clock timestamp to UTC, failing closed
  /// (`null`) on invalid calendar dates, spring-forward gaps, or fall-back folds.
  DateTime? easternToUtc({
    required int year,
    required int month,
    required int day,
    required int hour,
    required int minute,
    int second = 0,
  }) {
    return resolveEasternToUtc(
      year: year,
      month: month,
      day: day,
      hour: hour,
      minute: minute,
      second: second,
    ).utc;
  }

  /// Resolves an `America/New_York` wall-clock timestamp to UTC with full
  /// DST transition diagnostics.
  ///
  /// Fails closed if the calendar date is invalid, falls inside a spring-forward
  /// DST gap (0 matching instants), or falls inside a fall-back DST fold
  /// (2 matching instants).
  TimeResolutionResult resolveEasternToUtc({
    required int year,
    required int month,
    required int day,
    required int hour,
    required int minute,
    int second = 0,
  }) {
    if (month < 1 ||
        month > 12 ||
        day < 1 ||
        day > 31 ||
        hour < 0 ||
        hour > 23 ||
        minute < 0 ||
        minute > 59 ||
        second < 0 ||
        second > 59) {
      return TimeResolutionResult.failure(
        ExpirationErrorKind.invalidCalendarDate,
        'Out-of-range date/time components: '
        '$year-$month-$day $hour:$minute:$second',
      );
    }

    final wallProbe = DateTime.utc(year, month, day, hour, minute, second);
    if (wallProbe.year != year ||
        wallProbe.month != month ||
        wallProbe.day != day ||
        wallProbe.hour != hour ||
        wallProbe.minute != minute ||
        wallProbe.second != second) {
      return TimeResolutionResult.failure(
        ExpirationErrorKind.invalidCalendarDate,
        'Invalid calendar date: $year-$month-$day $hour:$minute:$second',
      );
    }

    final location = easternLocation;
    final wallMs = wallProbe.millisecondsSinceEpoch;
    final distinctOffsets = location.zones.isEmpty
        ? const <int>{0}
        : location.zones.map((z) => z.offset).toSet();

    // Check every historical/active zone offset for this location to find all
    // UTC instants whose America/New_York local wall clock matches wallProbe.
    final matches = <int>[];
    for (final offsetMs in distinctOffsets) {
      final candidateUtcMs = wallMs - offsetMs;
      if (location.timeZone(candidateUtcMs).offset == offsetMs) {
        matches.add(candidateUtcMs);
      }
    }

    if (matches.isEmpty) {
      return TimeResolutionResult.failure(
        ExpirationErrorKind.nonExistentDstTime,
        'Non-existent America/New_York time (spring-forward gap): '
        '$year-${_two(month)}-${_two(day)} ${_two(hour)}:${_two(minute)}',
      );
    }
    if (matches.length > 1) {
      return TimeResolutionResult.failure(
        ExpirationErrorKind.ambiguousDstTime,
        'Ambiguous America/New_York time (fall-back fold): '
        '$year-${_two(month)}-${_two(day)} ${_two(hour)}:${_two(minute)}',
      );
    }

    final resolvedMs = matches.single;
    final tzDateTime = tz.TZDateTime.fromMillisecondsSinceEpoch(
      location,
      resolvedMs,
    );
    if (tzDateTime.year != year ||
        tzDateTime.month != month ||
        tzDateTime.day != day ||
        tzDateTime.hour != hour ||
        tzDateTime.minute != minute ||
        tzDateTime.second != second) {
      return TimeResolutionResult.failure(
        ExpirationErrorKind.nonExistentDstTime,
        'TZDateTime mismatch for $year-${_two(month)}-${_two(day)} '
        '${_two(hour)}:${_two(minute)}',
      );
    }

    return TimeResolutionResult.valid(
      DateTime.fromMillisecondsSinceEpoch(resolvedMs, isUtc: true),
    );
  }

  /// Parses a standalone date+time+timezone string such as
  /// `"Nov 30 2026 12:00 ET"`, `"July 15 2026 12:00 ET"`, or
  /// `"2026-11-30T17:00:00Z"`.
  TimeResolutionResult parseDateTimeText(
    String text, {
    int? fallbackYear,
  }) {
    final isoMatch = _isoTimestampRegex.firstMatch(text);
    if (isoMatch != null && isoMatch.group(0) == text.trim()) {
      final parsed = DateTime.tryParse(text.trim());
      if (parsed == null) {
        return TimeResolutionResult.failure(
          ExpirationErrorKind.invalidCalendarDate,
          'Invalid ISO-8601 timestamp: "$text"',
        );
      }
      return TimeResolutionResult.valid(parsed.toUtc());
    }

    final dateResult = _extractSingleDate(text, requireDay: true);
    if (dateResult.errorKind != null) {
      return TimeResolutionResult.failure(
        dateResult.errorKind!,
        dateResult.errorMessage!,
      );
    }
    final parsedDate = dateResult.date;
    if (parsedDate == null || !parsedDate.hasDay) {
      return TimeResolutionResult.failure(
        ExpirationErrorKind.missingDate,
        'Missing calendar date in "$text"',
      );
    }

    final timeResult = _extractSingleTime(text);
    if (timeResult.errorKind != null) {
      return TimeResolutionResult.failure(
        timeResult.errorKind!,
        timeResult.errorMessage!,
      );
    }
    final parsedTime = timeResult.time;
    if (parsedTime == null) {
      return TimeResolutionResult.failure(
        ExpirationErrorKind.missingTime,
        'Missing time in "$text"',
      );
    }

    final year = parsedDate.year ?? fallbackYear;
    if (year == null) {
      return TimeResolutionResult.failure(
        ExpirationErrorKind.missingYear,
        'Missing year in "$text"',
      );
    }

    return _resolveToUtc(
      year: year,
      month: parsedDate.month,
      day: parsedDate.day!,
      time: parsedTime,
    );
  }

  /// Parses a terminal expiry contract's observation deadline from [question],
  /// [description], and optional slug/date metadata for year disambiguation.
  ///
  /// Never falls back to administrative [endDate] as the observation time.
  ExpiryDeadlineResult parseExpiryDeadline({
    required String question,
    required String description,
    String? slug,
    String? eventSlug,
    DateTime? startDate,
    DateTime? endDate,
  }) {
    // Check if an explicit ISO-8601 timestamp appears directly in rules.
    final isoDeadline = _tryExtractSingleIsoDeadline(description);
    if (isoDeadline != null) {
      if (!isoDeadline.isValid) {
        return ExpiryDeadlineResult.failure(
          isoDeadline.errorKind!,
          isoDeadline.errorMessage!,
        );
      }
      return ExpiryDeadlineResult.valid(isoDeadline.utc!);
    }

    final qDateRes = _extractSingleDate(question, requireDay: true);
    if (qDateRes.errorKind != null) {
      return ExpiryDeadlineResult.failure(
        qDateRes.errorKind!,
        qDateRes.errorMessage!,
      );
    }

    final dDateRes = _extractSingleDate(
      description,
      requireDay: true,
      allowMonthOnly: false,
    );
    if (dDateRes.errorKind != null) {
      return ExpiryDeadlineResult.failure(
        dDateRes.errorKind!,
        dDateRes.errorMessage!,
      );
    }

    final mergedDateRes = _mergeDates(qDateRes.date, dDateRes.date);
    if (mergedDateRes.errorKind != null) {
      return ExpiryDeadlineResult.failure(
        mergedDateRes.errorKind!,
        mergedDateRes.errorMessage!,
      );
    }
    final targetDate = mergedDateRes.date;
    if (targetDate == null || !targetDate.hasDay) {
      return ExpiryDeadlineResult.failure(
        ExpirationErrorKind.missingDate,
        'Missing explicit observation date in question or rules',
      );
    }

    final qTimeRes = _extractSingleTime(question);
    if (qTimeRes.errorKind != null) {
      return ExpiryDeadlineResult.failure(
        qTimeRes.errorKind!,
        qTimeRes.errorMessage!,
      );
    }
    final dTimeRes = _extractSingleTime(description);
    if (dTimeRes.errorKind != null) {
      return ExpiryDeadlineResult.failure(
        dTimeRes.errorKind!,
        dTimeRes.errorMessage!,
      );
    }

    final mergedTimeRes = _mergeTimes(qTimeRes.time, dTimeRes.time);
    if (mergedTimeRes.errorKind != null) {
      return ExpiryDeadlineResult.failure(
        mergedTimeRes.errorKind!,
        mergedTimeRes.errorMessage!,
      );
    }
    final targetTime = mergedTimeRes.time;
    if (targetTime == null) {
      return ExpiryDeadlineResult.failure(
        ExpirationErrorKind.missingTime,
        'Missing explicit observation time in question or rules',
      );
    }

    final yearRes = _resolveYear(
      explicitYear: targetDate.year,
      targetMonth: targetDate.month,
      targetDay: targetDate.day,
      slug: slug,
      eventSlug: eventSlug,
      startDate: startDate,
      endDate: endDate,
    );
    if (yearRes.errorKind != null) {
      return ExpiryDeadlineResult.failure(
        yearRes.errorKind!,
        yearRes.errorMessage!,
      );
    }

    final resolved = _resolveToUtc(
      year: yearRes.year!,
      month: targetDate.month,
      day: targetDate.day!,
      time: targetTime,
    );
    if (!resolved.isValid) {
      return ExpiryDeadlineResult.failure(
        resolved.errorKind!,
        resolved.errorMessage!,
      );
    }
    return ExpiryDeadlineResult.valid(resolved.utc!);
  }

  /// Parses a touch contract's observation window (`observationStartUtc` and
  /// `expiryUtc`) from [question], [description], and metadata.
  TouchWindowResult parseTouchWindow({
    required String question,
    required String description,
    String? slug,
    String? eventSlug,
    DateTime? startDate,
    DateTime? endDate,
  }) {
    // 1. Check monthly window pattern:
    //    "during the month specified in the title (from 00:00 AM ET on the
    //    first day to 11:59 PM ET on the last)"
    final monthlyBoundsMatch = _monthlyBoundsRegex.firstMatch(description);
    final hasMonthlyTitleRef = _monthlyRuleRegex.hasMatch(description);
    if (monthlyBoundsMatch != null || hasMonthlyTitleRef) {
      return _parseMonthlyTouchWindow(
        monthlyBoundsMatch: monthlyBoundsMatch,
        question: question,
        description: description,
        slug: slug,
        eventSlug: eventSlug,
        startDate: startDate,
        endDate: endDate,
      );
    }

    // 2. Check explicit observation window: "from <start> to <end>" /
    //    "between <start> and <end>".
    final explicitRes = _parseExplicitTouchWindow(
      question: question,
      description: description,
      slug: slug,
      eventSlug: eventSlug,
      startDate: startDate,
      endDate: endDate,
    );
    if (explicitRes != null) {
      return explicitRes;
    }

    // 3. No observation window start was found. Check if there's even a
    //    parseable deadline; if deadline is missing too, surface missingExpiry,
    //    otherwise missingObservationStart.
    final deadlineAttempt = parseExpiryDeadline(
      question: question,
      description: description,
      slug: slug,
      eventSlug: eventSlug,
      startDate: startDate,
      endDate: endDate,
    );
    if (deadlineAttempt.isValid) {
      return TouchWindowResult.failure(
        ExpirationErrorKind.missingObservationStart,
        'Touch contract is missing observationStartUtc in resolution rules',
      );
    }
    if (deadlineAttempt.errorKind == ExpirationErrorKind.ambiguousDstTime ||
        deadlineAttempt.errorKind == ExpirationErrorKind.nonExistentDstTime ||
        deadlineAttempt.errorKind == ExpirationErrorKind.invalidCalendarDate ||
        deadlineAttempt.errorKind == ExpirationErrorKind.conflictingDates ||
        deadlineAttempt.errorKind == ExpirationErrorKind.conflictingTimes ||
        deadlineAttempt.errorKind == ExpirationErrorKind.unsupportedTimezone) {
      return TouchWindowResult.failure(
        deadlineAttempt.errorKind!,
        deadlineAttempt.errorMessage!,
      );
    }

    // Distinguish between a touch market with a month/date but missing
    // observation start vs completely missing expiry.
    final qDate = _extractSingleDate(question, requireDay: false);
    if (qDate.date != null) {
      return TouchWindowResult.failure(
        ExpirationErrorKind.missingObservationStart,
        'Touch contract is missing observation window start/end rules',
      );
    }

    return TouchWindowResult.failure(
      deadlineAttempt.errorKind ?? ExpirationErrorKind.missingDate,
      deadlineAttempt.errorMessage ??
          'Missing observation deadline and window in touch contract',
    );
  }

  TouchWindowResult _parseMonthlyTouchWindow({
    required RegExpMatch? monthlyBoundsMatch,
    required String question,
    required String description,
    String? slug,
    String? eventSlug,
    DateTime? startDate,
    DateTime? endDate,
  }) {
    final qDateRes = _extractSingleDate(
      question,
      requireDay: false,
      allowMonthOnly: true,
    );
    if (qDateRes.errorKind != null) {
      return TouchWindowResult.failure(
        qDateRes.errorKind!,
        qDateRes.errorMessage!,
      );
    }
    final dDateRes = _extractSingleDate(
      description,
      requireDay: false,
      allowMonthOnly: true,
    );
    if (dDateRes.errorKind != null) {
      return TouchWindowResult.failure(
        dDateRes.errorKind!,
        dDateRes.errorMessage!,
      );
    }

    final mergedDateRes = _mergeDates(qDateRes.date, dDateRes.date);
    if (mergedDateRes.errorKind != null) {
      return TouchWindowResult.failure(
        mergedDateRes.errorKind!,
        mergedDateRes.errorMessage!,
      );
    }
    final targetDate = mergedDateRes.date;
    if (targetDate == null) {
      return TouchWindowResult.failure(
        ExpirationErrorKind.missingDate,
        'Monthly touch market does not specify target month',
      );
    }
    if (targetDate.hasDay) {
      return TouchWindowResult.failure(
        ExpirationErrorKind.conflictingDates,
        'Title specifies a single day (${targetDate.month}/${targetDate.day}) '
        'while rules specify an entire month',
      );
    }

    final yearRes = _resolveYear(
      explicitYear: targetDate.year,
      targetMonth: targetDate.month,
      targetDay: null,
      slug: slug,
      eventSlug: eventSlug,
      startDate: startDate,
      endDate: endDate,
    );
    if (yearRes.errorKind != null) {
      return TouchWindowResult.failure(
        yearRes.errorKind!,
        yearRes.errorMessage!,
      );
    }
    final year = yearRes.year!;
    final month = targetDate.month;
    final lastDay = DateTime.utc(year, month + 1, 0).day;

    if (monthlyBoundsMatch == null) {
      return TouchWindowResult.failure(
        ExpirationErrorKind.missingObservationStart,
        'Monthly touch rule lacks explicit start/end times on first/last day',
      );
    }

    final startText = monthlyBoundsMatch.group(1)!;
    final endText = monthlyBoundsMatch.group(2)!;
    final startTimeRes = _extractSingleTime(startText);
    if (startTimeRes.errorKind != null) {
      return TouchWindowResult.failure(
        startTimeRes.errorKind!,
        startTimeRes.errorMessage!,
      );
    }
    final endTimeRes = _extractSingleTime(endText);
    if (endTimeRes.errorKind != null) {
      return TouchWindowResult.failure(
        endTimeRes.errorKind!,
        endTimeRes.errorMessage!,
      );
    }

    final startTime = startTimeRes.time;
    final endTime = endTimeRes.time;
    if (startTime == null) {
      return TouchWindowResult.failure(
        ExpirationErrorKind.missingObservationStart,
        'Missing start time in monthly touch window "$startText"',
      );
    }
    if (endTime == null) {
      return TouchWindowResult.failure(
        ExpirationErrorKind.missingTime,
        'Missing end time in monthly touch window "$endText"',
      );
    }

    final resolvedStart = _resolveToUtc(
      year: year,
      month: month,
      day: 1,
      time: startTime,
    );
    if (!resolvedStart.isValid) {
      return TouchWindowResult.failure(
        resolvedStart.errorKind!,
        resolvedStart.errorMessage!,
      );
    }

    final resolvedEnd = _resolveToUtc(
      year: year,
      month: month,
      day: lastDay,
      time: endTime,
    );
    if (!resolvedEnd.isValid) {
      return TouchWindowResult.failure(
        resolvedEnd.errorKind!,
        resolvedEnd.errorMessage!,
      );
    }

    if (resolvedStart.utc!.isAfter(resolvedEnd.utc!)) {
      return TouchWindowResult.failure(
        ExpirationErrorKind.invalidWindowOrder,
        'Observation start (${resolvedStart.utc}) is after expiry '
        '(${resolvedEnd.utc})',
      );
    }

    return TouchWindowResult.valid(
      observationStartUtc: resolvedStart.utc!,
      expiryUtc: resolvedEnd.utc!,
    );
  }

  TouchWindowResult? _parseExplicitTouchWindow({
    required String question,
    required String description,
    String? slug,
    String? eventSlug,
    DateTime? startDate,
    DateTime? endDate,
  }) {
    final trailingMatch = _trailingTimeWindowRegex.firstMatch(description);
    for (final match in _explicitWindowFromToRegex.allMatches(description)) {
      final rawStart = match.group(1)!.trim();
      final rawEnd = match.group(2)!.trim();

      // Skip false positives like "from other exchanges" or "from 1m to...".
      final startHasTemporalCue = _hasTemporalCue(rawStart) ||
          _marketCreationStartRegex.hasMatch(rawStart);
      final endHasTemporalCue = _hasTemporalCue(rawEnd);
      if (!startHasTemporalCue || !endHasTemporalCue) {
        continue;
      }

      // Parse end endpoint first so it can supply fallback year/timezone to start.
      DateTime? resolvedEndUtc;
      int? endYearHint;
      _TzKind? endTzHint;

      final endIsoMatch = _isoTimestampRegex.firstMatch(rawEnd);
      if (endIsoMatch != null && endIsoMatch.start == 0) {
        final parsed = DateTime.tryParse(endIsoMatch.group(0)!);
        if (parsed == null) {
          return TouchWindowResult.failure(
            ExpirationErrorKind.invalidCalendarDate,
            'Invalid ISO-8601 end timestamp: "${endIsoMatch.group(0)}"',
          );
        }
        resolvedEndUtc = parsed.toUtc();
        endYearHint = resolvedEndUtc.year;
      } else {
        final endDateRes = _extractSingleDate(rawEnd, requireDay: true);
        if (endDateRes.errorKind != null) {
          return TouchWindowResult.failure(
            endDateRes.errorKind!,
            endDateRes.errorMessage!,
          );
        }
        final endParsedDate = endDateRes.date;
        if (endParsedDate == null || !endParsedDate.hasDay) {
          continue;
        }

        var endTimeRes = _extractSingleTime(rawEnd);
        if (endTimeRes.errorKind != null) {
          return TouchWindowResult.failure(
            endTimeRes.errorKind!,
            endTimeRes.errorMessage!,
          );
        }
        if (endTimeRes.time == null && trailingMatch != null) {
          endTimeRes = _extractSingleTime(
            trailingMatch.group(2)!,
            allowUnprefixedBare: true,
          );
          if (endTimeRes.errorKind != null) {
            return TouchWindowResult.failure(
              endTimeRes.errorKind!,
              endTimeRes.errorMessage!,
            );
          }
        }
        if (endTimeRes.time == null) {
          return TouchWindowResult.failure(
            ExpirationErrorKind.missingTime,
            'Missing end time in touch observation window "$rawEnd"',
          );
        }

        final yearRes = _resolveYear(
          explicitYear: endParsedDate.year,
          targetMonth: endParsedDate.month,
          targetDay: endParsedDate.day,
          slug: slug,
          eventSlug: eventSlug,
          startDate: startDate,
          endDate: endDate,
        );
        if (yearRes.errorKind != null) {
          return TouchWindowResult.failure(
            yearRes.errorKind!,
            yearRes.errorMessage!,
          );
        }
        endYearHint = yearRes.year!;
        endTzHint = endTimeRes.time!.tzKind;

        final endResolved = _resolveToUtc(
          year: endYearHint,
          month: endParsedDate.month,
          day: endParsedDate.day!,
          time: endTimeRes.time!,
        );
        if (!endResolved.isValid) {
          return TouchWindowResult.failure(
            endResolved.errorKind!,
            endResolved.errorMessage!,
          );
        }
        resolvedEndUtc = endResolved.utc!;
      }

      // Parse start endpoint.
      DateTime? resolvedStartUtc;
      if (_marketCreationStartRegex.hasMatch(rawStart) &&
          _extractSingleDate(rawStart, requireDay: true).date == null) {
        if (startDate == null) {
          return TouchWindowResult.failure(
            ExpirationErrorKind.missingObservationStart,
            'Touch window references market creation but startDate is null',
          );
        }
        resolvedStartUtc = startDate.toUtc();
      } else {
        final startIsoMatch = _isoTimestampRegex.firstMatch(rawStart);
        if (startIsoMatch != null && startIsoMatch.start == 0) {
          final parsed = DateTime.tryParse(startIsoMatch.group(0)!);
          if (parsed == null) {
            return TouchWindowResult.failure(
              ExpirationErrorKind.invalidCalendarDate,
              'Invalid ISO-8601 start timestamp: "${startIsoMatch.group(0)}"',
            );
          }
          resolvedStartUtc = parsed.toUtc();
        } else {
          final startDateRes = _extractSingleDate(rawStart, requireDay: true);
          if (startDateRes.errorKind != null) {
            return TouchWindowResult.failure(
              startDateRes.errorKind!,
              startDateRes.errorMessage!,
            );
          }
          final startParsedDate = startDateRes.date;
          if (startParsedDate == null || !startParsedDate.hasDay) {
            return TouchWindowResult.failure(
              ExpirationErrorKind.missingObservationStart,
              'Missing explicit observation start date in "$rawStart"',
            );
          }

          var startTimeRes = _extractSingleTime(
            rawStart,
            fallbackTzKind: endTzHint,
            allowUnprefixedBare: true,
          );
          if (startTimeRes.errorKind != null) {
            return TouchWindowResult.failure(
              startTimeRes.errorKind!,
              startTimeRes.errorMessage!,
            );
          }
          if (startTimeRes.time == null && trailingMatch != null) {
            startTimeRes = _extractSingleTime(
              trailingMatch.group(1)!,
              fallbackTzKind: endTzHint,
              allowUnprefixedBare: true,
            );
            if (startTimeRes.errorKind != null) {
              return TouchWindowResult.failure(
                startTimeRes.errorKind!,
                startTimeRes.errorMessage!,
              );
            }
          }
          if (startTimeRes.time == null) {
            return TouchWindowResult.failure(
              ExpirationErrorKind.missingObservationStart,
              'Missing start time in touch observation window "$rawStart"',
            );
          }

          final startYear = startParsedDate.year ?? endYearHint;
          final startResolved = _resolveToUtc(
            year: startYear,
            month: startParsedDate.month,
            day: startParsedDate.day!,
            time: startTimeRes.time!,
          );
          if (!startResolved.isValid) {
            return TouchWindowResult.failure(
              startResolved.errorKind!,
              startResolved.errorMessage!,
            );
          }
          resolvedStartUtc = startResolved.utc!;
        }
      }

      if (resolvedStartUtc.isAfter(resolvedEndUtc)) {
        return TouchWindowResult.failure(
          ExpirationErrorKind.invalidWindowOrder,
          'Observation start ($resolvedStartUtc) is after expiry '
          '($resolvedEndUtc)',
        );
      }

      // Check question date consistency if question also specifies a date/month.
      final qDateRes = _extractSingleDate(
        question,
        requireDay: false,
        allowMonthOnly: true,
      );
      if (qDateRes.errorKind != null) {
        return TouchWindowResult.failure(
          qDateRes.errorKind!,
          qDateRes.errorMessage!,
        );
      }
      if (qDateRes.date != null) {
        final qd = qDateRes.date!;
        final endNy = tz.TZDateTime.from(resolvedEndUtc, easternLocation);
        if (qd.year != null && qd.year != endNy.year) {
          return TouchWindowResult.failure(
            ExpirationErrorKind.conflictingDates,
            'Question year (${qd.year}) conflicts with window end year '
            '(${endNy.year})',
          );
        }
        if (qd.hasDay) {
          if (qd.month != endNy.month || qd.day != endNy.day) {
            return TouchWindowResult.failure(
              ExpirationErrorKind.conflictingDates,
              'Question date (${qd.month}/${qd.day}) conflicts with window end '
              '(${endNy.month}/${endNy.day})',
            );
          }
        } else if (qd.month != endNy.month) {
          return TouchWindowResult.failure(
            ExpirationErrorKind.conflictingDates,
            'Question month (${qd.month}) conflicts with window end month '
            '(${endNy.month})',
          );
        }
      }

      return TouchWindowResult.valid(
        observationStartUtc: resolvedStartUtc,
        expiryUtc: resolvedEndUtc,
      );
    }

    return null;
  }

  TimeResolutionResult? _tryExtractSingleIsoDeadline(String text) {
    final matches = _isoTimestampRegex.allMatches(text).toList();
    if (matches.isEmpty) {
      return null;
    }
    if (matches.length > 1) {
      return TimeResolutionResult.failure(
        ExpirationErrorKind.conflictingTimes,
        'Multiple ISO-8601 timestamps found in rules',
      );
    }
    final parsed = DateTime.tryParse(matches.single.group(0)!);
    if (parsed == null) {
      return TimeResolutionResult.failure(
        ExpirationErrorKind.invalidCalendarDate,
        'Invalid ISO-8601 timestamp: "${matches.single.group(0)}"',
      );
    }
    return TimeResolutionResult.valid(parsed.toUtc());
  }

  bool _hasTemporalCue(String text) {
    return _isoTimestampRegex.hasMatch(text) ||
        _monthDayYearRegex.hasMatch(text) ||
        _dayMonthYearRegex.hasMatch(text) ||
        _isoDateRegex.hasMatch(text) ||
        _slashDateRegex.hasMatch(text) ||
        _timeWithZoneRegex.hasMatch(text) ||
        _bareTimeRegex.hasMatch(text);
  }

  TimeResolutionResult _resolveToUtc({
    required int year,
    required int month,
    required int day,
    required _ParsedTime time,
  }) {
    if (time.tzKind == _TzKind.utc) {
      final probe = DateTime.utc(
        year,
        month,
        day,
        time.hour,
        time.minute,
        time.second,
      );
      if (probe.year != year ||
          probe.month != month ||
          probe.day != day ||
          probe.hour != time.hour ||
          probe.minute != time.minute ||
          probe.second != time.second) {
        return TimeResolutionResult.failure(
          ExpirationErrorKind.invalidCalendarDate,
          'Invalid UTC calendar date: $year-$month-$day '
          '${time.hour}:${time.minute}:${time.second}',
        );
      }
      return TimeResolutionResult.valid(probe);
    }

    if (time.tzKind == _TzKind.eastern) {
      return resolveEasternToUtc(
        year: year,
        month: month,
        day: day,
        hour: time.hour,
        minute: time.minute,
        second: time.second,
      );
    }

    return TimeResolutionResult.failure(
      ExpirationErrorKind.missingTimezone,
      'Missing timezone for $year-$month-$day ${time.hour}:${time.minute}',
    );
  }

  ({
    _ParsedDate? date,
    ExpirationErrorKind? errorKind,
    String? errorMessage,
  }) _extractSingleDate(
    String text, {
    required bool requireDay,
    bool allowMonthOnly = false,
  }) {
    final matches = <({int start, int end, _ParsedDate date})>[];

    void addMatch(int start, int end, _ParsedDate date) {
      for (final existing in matches) {
        final overlaps = start < existing.end && end > existing.start;
        if (overlaps) return;
      }
      matches.add((start: start, end: end, date: date));
    }

    for (final m in _isoDateRegex.allMatches(text)) {
      final year = int.parse(m.group(1)!);
      final month = int.parse(m.group(2)!);
      final day = int.parse(m.group(3)!);
      if (month < 1 || month > 12 || day < 1 || day > 31) {
        return (
          date: null,
          errorKind: ExpirationErrorKind.invalidCalendarDate,
          errorMessage: 'Invalid ISO calendar date "${m.group(0)}"',
        );
      }
      addMatch(
        m.start,
        m.end,
        _ParsedDate(year: year, month: month, day: day),
      );
    }

    for (final m in _slashDateRegex.allMatches(text)) {
      final first = int.parse(m.group(1)!);
      final second = int.parse(m.group(2)!);
      final year = int.parse(m.group(3)!);
      if (first >= 1 &&
          first <= 12 &&
          second >= 1 &&
          second <= 12 &&
          first != second) {
        return (
          date: null,
          errorKind: ExpirationErrorKind.conflictingDates,
          errorMessage: 'Ambiguous numeric slash date "${m.group(0)}"',
        );
      }
      if (first < 1 || first > 12 || second < 1 || second > 31) {
        return (
          date: null,
          errorKind: ExpirationErrorKind.invalidCalendarDate,
          errorMessage: 'Invalid calendar date "${m.group(0)}"',
        );
      }
      addMatch(
        m.start,
        m.end,
        _ParsedDate(year: year, month: first, day: second),
      );
    }

    for (final m in _monthDayYearRegex.allMatches(text)) {
      final month = _monthNames[m.group(1)!.toLowerCase()]!;
      final day = int.parse(m.group(2)!);
      final yearStr = m.group(3);
      if (day < 1 || day > 31) {
        return (
          date: null,
          errorKind: ExpirationErrorKind.invalidCalendarDate,
          errorMessage: 'Invalid day $day in "${m.group(0)}"',
        );
      }
      addMatch(
        m.start,
        m.end,
        _ParsedDate(
          year: yearStr != null ? int.parse(yearStr) : null,
          month: month,
          day: day,
        ),
      );
    }

    for (final m in _dayMonthYearRegex.allMatches(text)) {
      final day = int.parse(m.group(1)!);
      final month = _monthNames[m.group(2)!.toLowerCase()]!;
      final yearStr = m.group(3);
      if (day < 1 || day > 31) {
        return (
          date: null,
          errorKind: ExpirationErrorKind.invalidCalendarDate,
          errorMessage: 'Invalid day $day in "${m.group(0)}"',
        );
      }
      addMatch(
        m.start,
        m.end,
        _ParsedDate(
          year: yearStr != null ? int.parse(yearStr) : null,
          month: month,
          day: day,
        ),
      );
    }

    if (allowMonthOnly) {
      for (final m in _monthOnlyRegex.allMatches(text)) {
        final month = _monthNames[m.group(1)!.toLowerCase()]!;
        final yearStr = m.group(2);
        addMatch(
          m.start,
          m.end,
          _ParsedDate(
            year: yearStr != null ? int.parse(yearStr) : null,
            month: month,
          ),
        );
      }
      for (final m in _monthYearStandaloneRegex.allMatches(text)) {
        final month = _monthNames[m.group(1)!.toLowerCase()]!;
        final year = int.parse(m.group(2)!);
        addMatch(m.start, m.end, _ParsedDate(year: year, month: month));
      }
    }

    if (matches.isEmpty) {
      return (date: null, errorKind: null, errorMessage: null);
    }

    final distinct = matches.map((e) => e.date).toSet();
    if (distinct.length > 1) {
      return (
        date: null,
        errorKind: ExpirationErrorKind.conflictingDates,
        errorMessage: 'Conflicting dates found in "$text"',
      );
    }

    final chosen = distinct.single;
    if (requireDay && !chosen.hasDay) {
      return (
        date: null,
        errorKind: ExpirationErrorKind.missingDate,
        errorMessage: 'Missing day of month in "$text"',
      );
    }
    return (date: chosen, errorKind: null, errorMessage: null);
  }

  ({
    _ParsedDate? date,
    ExpirationErrorKind? errorKind,
    String? errorMessage,
  }) _mergeDates(_ParsedDate? fromQuestion, _ParsedDate? fromDescription) {
    if (fromQuestion == null) {
      return (date: fromDescription, errorKind: null, errorMessage: null);
    }
    if (fromDescription == null) {
      return (date: fromQuestion, errorKind: null, errorMessage: null);
    }
    if (fromQuestion.month != fromDescription.month ||
        fromQuestion.day != fromDescription.day) {
      return (
        date: null,
        errorKind: ExpirationErrorKind.conflictingDates,
        errorMessage:
            'Title date (${fromQuestion.month}/${fromQuestion.day}) conflicts '
                'with rules date (${fromDescription.month}/${fromDescription.day})',
      );
    }
    if (fromQuestion.year != null &&
        fromDescription.year != null &&
        fromQuestion.year != fromDescription.year) {
      return (
        date: null,
        errorKind: ExpirationErrorKind.conflictingDates,
        errorMessage:
            'Title year (${fromQuestion.year}) conflicts with rules year '
                '(${fromDescription.year})',
      );
    }
    return (
      date: _ParsedDate(
        year: fromDescription.year ?? fromQuestion.year,
        month: fromQuestion.month,
        day: fromQuestion.day,
      ),
      errorKind: null,
      errorMessage: null,
    );
  }

  ({
    _ParsedTime? time,
    ExpirationErrorKind? errorKind,
    String? errorMessage,
  }) _extractSingleTime(
    String text, {
    _TzKind? fallbackTzKind,
    bool allowUnprefixedBare = false,
  }) {
    final parsedTimes = <_ParsedTime>[];
    final matchedSpans = <({int start, int end})>[];

    for (final m in _timeWithZoneRegex.allMatches(text)) {
      matchedSpans.add((start: m.start, end: m.end));
      final tzRaw = m.group(7)!.toLowerCase();
      final (_TzKind? tzKind, String? unsupportedTz) = _classifyTimezone(tzRaw);
      if (unsupportedTz != null) {
        return (
          time: null,
          errorKind: ExpirationErrorKind.unsupportedTimezone,
          errorMessage: 'Unsupported timezone "$unsupportedTz" in "$text"',
        );
      }

      final parsedClock = _parseClockComponents(
        hourStr: m.group(1) ?? m.group(5),
        minuteStr: m.group(2),
        secondStr: m.group(3),
        ampm: m.group(4) ?? m.group(6),
        isNoonWord: m.group(1) == null &&
            m.group(5) == null &&
            m.group(0)!.toLowerCase().contains('noon'),
        parentheticalNote: m.group(8),
      );
      if (parsedClock.errorKind != null) {
        return (
          time: null,
          errorKind: parsedClock.errorKind,
          errorMessage: parsedClock.errorMessage,
        );
      }

      parsedTimes.add(
        _ParsedTime(
          hour: parsedClock.hour!,
          minute: parsedClock.minute!,
          second: parsedClock.second,
          tzKind: tzKind,
        ),
      );
    }

    if (parsedTimes.isEmpty) {
      final bareSource = allowUnprefixedBare
          ? text.replaceAll(_maskDatesForBareTimeRegex, ' ')
          : text;
      final bareRegex =
          allowUnprefixedBare ? _unprefixedBareTimeRegex : _bareTimeRegex;
      for (final m in bareRegex.allMatches(bareSource)) {
        final overlaps = !allowUnprefixedBare &&
            matchedSpans.any(
              (span) => m.start < span.end && m.end > span.start,
            );
        if (overlaps) continue;

        final rawLower = m.group(0)!.toLowerCase();
        if (rawLower.contains('midnight')) {
          return (
            time: null,
            errorKind: ExpirationErrorKind.conflictingTimes,
            errorMessage: 'Ambiguous "midnight" time without clock digits',
          );
        }

        if (fallbackTzKind == null) {
          return (
            time: null,
            errorKind: ExpirationErrorKind.missingTimezone,
            errorMessage: 'Time "${m.group(0)}" is missing timezone',
          );
        }

        final parsedClock = _parseClockComponents(
          hourStr: m.group(1) ?? m.group(5),
          minuteStr: m.group(2),
          secondStr: m.group(3),
          ampm: m.group(4) ?? m.group(6),
          isNoonWord: rawLower.contains('noon'),
        );
        if (parsedClock.errorKind != null) {
          return (
            time: null,
            errorKind: parsedClock.errorKind,
            errorMessage: parsedClock.errorMessage,
          );
        }
        parsedTimes.add(
          _ParsedTime(
            hour: parsedClock.hour!,
            minute: parsedClock.minute!,
            second: parsedClock.second,
            tzKind: fallbackTzKind,
          ),
        );
      }
    }

    if (parsedTimes.isEmpty) {
      return (time: null, errorKind: null, errorMessage: null);
    }

    final first = parsedTimes.first;
    for (final other in parsedTimes.skip(1)) {
      if (!first.sameWallClockAndZone(other)) {
        return (
          time: null,
          errorKind: ExpirationErrorKind.conflictingTimes,
          errorMessage: 'Conflicting times found in "$text"',
        );
      }
    }
    return (time: first, errorKind: null, errorMessage: null);
  }

  ({
    _ParsedTime? time,
    ExpirationErrorKind? errorKind,
    String? errorMessage,
  }) _mergeTimes(_ParsedTime? fromQuestion, _ParsedTime? fromDescription) {
    if (fromQuestion == null) {
      return (time: fromDescription, errorKind: null, errorMessage: null);
    }
    if (fromDescription == null) {
      return (time: fromQuestion, errorKind: null, errorMessage: null);
    }
    if (!fromQuestion.sameWallClockAndZone(fromDescription)) {
      return (
        time: null,
        errorKind: ExpirationErrorKind.conflictingTimes,
        errorMessage: 'Title time conflicts with resolution rules time',
      );
    }
    return (time: fromDescription, errorKind: null, errorMessage: null);
  }

  (_TzKind?, String?) _classifyTimezone(String tzLower) {
    if (tzLower == 'et' ||
        tzLower == 'est' ||
        tzLower == 'edt' ||
        tzLower.startsWith('eastern')) {
      return (_TzKind.eastern, null);
    }
    if (tzLower == 'utc' || tzLower == 'gmt') {
      return (_TzKind.utc, null);
    }
    return (null, tzLower.toUpperCase());
  }

  ({
    int? hour,
    int? minute,
    int second,
    ExpirationErrorKind? errorKind,
    String? errorMessage,
  }) _parseClockComponents({
    required String? hourStr,
    required String? minuteStr,
    required String? secondStr,
    required String? ampm,
    required bool isNoonWord,
    String? parentheticalNote,
  }) {
    if (isNoonWord && hourStr == null) {
      return (
        hour: 12,
        minute: 0,
        second: 0,
        errorKind: null,
        errorMessage: null,
      );
    }
    if (hourStr == null) {
      return (
        hour: null,
        minute: null,
        second: 0,
        errorKind: ExpirationErrorKind.missingTime,
        errorMessage: 'Unparseable clock time',
      );
    }

    var hour = int.parse(hourStr);
    final minute = minuteStr != null ? int.parse(minuteStr) : 0;
    final second = secondStr != null ? int.parse(secondStr) : 0;

    if (minute < 0 || minute > 59 || second < 0 || second > 59) {
      return (
        hour: null,
        minute: null,
        second: 0,
        errorKind: ExpirationErrorKind.invalidCalendarDate,
        errorMessage: 'Invalid minute/second in time $hour:$minute:$second',
      );
    }

    if (ampm != null) {
      final period = ampm.toUpperCase();
      // Polymarket uses "00:00 AM ET" for midnight at start of day.
      if (period == 'AM') {
        if (hour > 12) {
          return (
            hour: null,
            minute: null,
            second: 0,
            errorKind: ExpirationErrorKind.invalidCalendarDate,
            errorMessage: 'Invalid AM hour: $hour',
          );
        }
        if (hour == 12) {
          hour = 0;
        }
      } else if (period == 'PM') {
        if (hour < 1 || hour > 12) {
          return (
            hour: null,
            minute: null,
            second: 0,
            errorKind: ExpirationErrorKind.invalidCalendarDate,
            errorMessage: 'Invalid PM hour: $hour',
          );
        }
        if (hour < 12) {
          hour += 12;
        }
      }
    } else if (hour < 0 || hour > 23) {
      return (
        hour: null,
        minute: null,
        second: 0,
        errorKind: ExpirationErrorKind.invalidCalendarDate,
        errorMessage: 'Invalid 24-hour clock hour: $hour',
      );
    }

    if (parentheticalNote != null) {
      final note = parentheticalNote.toLowerCase();
      if (note == 'noon' && (hour != 12 || minute != 0)) {
        return (
          hour: null,
          minute: null,
          second: 0,
          errorKind: ExpirationErrorKind.conflictingTimes,
          errorMessage: 'Time $hour:${_two(minute)} conflicts with (noon)',
        );
      }
      if (note == 'midnight' && (hour != 0 || minute != 0)) {
        return (
          hour: null,
          minute: null,
          second: 0,
          errorKind: ExpirationErrorKind.conflictingTimes,
          errorMessage: 'Time $hour:${_two(minute)} conflicts with (midnight)',
        );
      }
    }

    return (
      hour: hour,
      minute: minute,
      second: second,
      errorKind: null,
      errorMessage: null,
    );
  }

  ({
    int? year,
    ExpirationErrorKind? errorKind,
    String? errorMessage,
  }) _resolveYear({
    required int? explicitYear,
    required int targetMonth,
    required int? targetDay,
    String? slug,
    String? eventSlug,
    DateTime? startDate,
    DateTime? endDate,
  }) {
    if (explicitYear != null) {
      return (year: explicitYear, errorKind: null, errorMessage: null);
    }

    final slugYears = <int>{};
    for (final candidate in [slug, eventSlug]) {
      if (candidate == null || candidate.isEmpty) continue;
      for (final m in _slugYearRegex.allMatches(candidate)) {
        slugYears.add(int.parse(m.group(1)!));
      }
    }
    if (slugYears.length > 1) {
      return (
        year: null,
        errorKind: ExpirationErrorKind.conflictingDates,
        errorMessage: 'Conflicting years in slug metadata: $slugYears',
      );
    }
    if (slugYears.length == 1) {
      return (year: slugYears.single, errorKind: null, errorMessage: null);
    }

    // Fallback to administrative startDate/endDate ONLY for the calendar year
    // when the month matches in America/New_York.
    final location = easternLocation;
    if (endDate != null) {
      final endNy = tz.TZDateTime.from(endDate.toUtc(), location);
      if (endNy.month == targetMonth &&
          (targetDay == null || endNy.day == targetDay)) {
        return (year: endNy.year, errorKind: null, errorMessage: null);
      }
      // Handle monthly endDate at 00:00 ET on the 1st of the following month
      // (e.g. 2026-12-01 00:00 EST for November 2026).
      final endMinusOneMinute = endNy.subtract(const Duration(minutes: 1));
      if (endMinusOneMinute.month == targetMonth &&
          (targetDay == null || endMinusOneMinute.day == targetDay)) {
        return (
          year: endMinusOneMinute.year,
          errorKind: null,
          errorMessage: null,
        );
      }
    }

    if (startDate != null) {
      final startNy = tz.TZDateTime.from(startDate.toUtc(), location);
      if (startNy.month == targetMonth &&
          (targetDay == null || startNy.day == targetDay)) {
        return (year: startNy.year, errorKind: null, errorMessage: null);
      }
    }

    if (startDate != null && endDate != null && !startDate.isAfter(endDate)) {
      final startNy = tz.TZDateTime.from(startDate.toUtc(), location);
      final endNy = tz.TZDateTime.from(endDate.toUtc(), location);
      final matchingYears = <int>[];
      for (var y = startNy.year; y <= endNy.year; y++) {
        final day = targetDay ?? 1;
        final candidate = DateTime.utc(y, targetMonth, day);
        if (candidate.month == targetMonth &&
            candidate.day == day &&
            !candidate.isBefore(DateTime.utc(startNy.year, startNy.month, 1)) &&
            !candidate.isAfter(DateTime.utc(endNy.year, endNy.month, 31))) {
          matchingYears.add(y);
        }
      }
      if (matchingYears.length == 1) {
        return (
          year: matchingYears.single,
          errorKind: null,
          errorMessage: null
        );
      }
    }

    return (
      year: null,
      errorKind: ExpirationErrorKind.missingYear,
      errorMessage: 'Unable to determine calendar year for $targetMonth/'
          '${targetDay ?? "*"}',
    );
  }

  static String _two(int n) => n < 10 ? '0$n' : '$n';
}
