/// Compact relative time without "about" or "ago" — Dart port of the web
/// app's `formatCompactTime` (`src/lib/format-time.ts`), kept in lockstep
/// so the native feed shows the same labels as the web feed.
///
/// Examples: "now", "5min", "2hr", "3d", "1w", "2month+", "1yr+".
String formatCompactTime(int epochMillis, {int? nowMillis}) {
  final now = nowMillis ?? DateTime.now().millisecondsSinceEpoch;
  final diffMs = now - epochMillis;

  final diffSecs = diffMs ~/ 1000;
  final diffMins = diffMs ~/ 60000;
  final diffHours = diffMs ~/ 3600000;
  final diffDays = diffMs ~/ 86400000;
  final diffWeeks = diffDays ~/ 7;
  final diffMonths = diffDays ~/ 30;
  final diffYears = diffDays ~/ 365;

  if (diffSecs < 60) return 'now';
  if (diffMins < 60) return '${diffMins}min';
  if (diffHours < 24) return '${diffHours}hr';
  if (diffDays < 7) return '${diffDays}d';
  if (diffWeeks < 4) return '${diffWeeks}w';
  if (diffMonths < 12) return '${diffMonths}month+';
  return '${diffYears}yr+';
}
