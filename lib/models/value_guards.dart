/// Maximum JavaScript/DateTime epoch-millisecond bound (`±8.64e15`).
const int kMaxJsDateMs = 8640000000000000;

final RegExp _asciiDigits = RegExp(r'^[0-9]+$');

/// Whether [value] consists of one or more ASCII decimal digits (`0-9`).
bool isAsciiDigits(String value) => _asciiDigits.hasMatch(value);

/// Formats a calendar date as the unpadded storage day key (`YYYY-M-D`).
String formatReadingDayKey(DateTime d) => '${d.year}-${d.month}-${d.day}';
