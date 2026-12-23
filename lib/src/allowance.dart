/// How often a counter starts again from zero.
enum UsagePeriod {
  /// Every day at midnight.
  day,

  /// On the first day of every month.
  month,

  /// Never. One pool for the life of the account.
  lifetime,
}

/// How much one user may use, and when it resets.
class Allowance {
  const Allowance._(this.limit, this.period, {this.utc = false});

  /// [limit] uses a day. Resets at the user's local midnight, or at midnight
  /// UTC when [utc] is true.
  const Allowance.daily(int limit, {bool utc = false})
      : this._(limit, UsagePeriod.day, utc: utc);

  /// [limit] uses a calendar month.
  const Allowance.monthly(int limit, {bool utc = false})
      : this._(limit, UsagePeriod.month, utc: utc);

  /// [limit] uses in total. It never resets. Good for a guest trial.
  const Allowance.lifetime(int limit) : this._(limit, UsagePeriod.lifetime);

  /// No limit, and nothing is counted. Good for a paid plan.
  const Allowance.unlimited() : this._(null, UsagePeriod.lifetime);

  /// The most uses in one period, or null when there is no limit.
  final int? limit;

  /// When the counter starts again.
  final UsagePeriod period;

  /// Whether days and months start at midnight UTC instead of local midnight.
  final bool utc;

  /// Whether this allowance has no limit.
  bool get isUnlimited => limit == null;

  /// Reads a limit that comes from a server or remote config.
  ///
  /// A missing, zero or negative [remote] value becomes [fallback], so a config
  /// that hasn't loaded yet doesn't block everyone. A value above [ceiling]
  /// becomes [ceiling]. Use the same ceiling in your database rules: if the app
  /// allows more than the rules accept, the counter stops being written and the
  /// limit stops working.
  static int remoteLimit(
    int? remote, {
    required int fallback,
    required int ceiling,
  }) {
    final value = remote == null || remote <= 0 ? fallback : remote;
    return value > ceiling ? ceiling : value;
  }

  /// The name of the period that contains [now], such as `2027-01-31`,
  /// `2027-01` or `ever`. Later periods sort after earlier ones.
  String periodOf(DateTime now) {
    final t = utc ? now.toUtc() : now.toLocal();
    final y = t.year.toString().padLeft(4, '0');
    final m = t.month.toString().padLeft(2, '0');
    return switch (period) {
      UsagePeriod.day => '$y-$m-${t.day.toString().padLeft(2, '0')}',
      UsagePeriod.month => '$y-$m',
      UsagePeriod.lifetime => 'ever',
    };
  }

  /// Whether [name] is a period of this allowance's kind.
  bool isPeriod(String name) => switch (period) {
        UsagePeriod.day => _dayName.hasMatch(name),
        UsagePeriod.month => _monthName.hasMatch(name),
        UsagePeriod.lifetime => name == 'ever',
      };

  static final RegExp _dayName = RegExp(r'^\d{4}-\d{2}-\d{2}$');
  static final RegExp _monthName = RegExp(r'^\d{4}-\d{2}$');

  /// When the period called [name] ends, or null for a lifetime allowance.
  DateTime? endOf(String name) {
    if (period == UsagePeriod.lifetime) return null;
    final parts = name.split('-').map(int.parse).toList();
    final month = period == UsagePeriod.month ? parts[1] + 1 : parts[1];
    final day = period == UsagePeriod.month ? 1 : parts[2] + 1;
    return utc
        ? DateTime.utc(parts[0], month, day)
        : DateTime(parts[0], month, day);
  }
}
