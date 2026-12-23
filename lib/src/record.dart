/// One stored counter: how many uses, and in which period.
class UsageRecord {
  /// Creates a record of [used] uses in [period].
  const UsageRecord({required this.period, required this.used});

  /// Reads a record written by [toJson].
  ///
  /// Throws a [FormatException] when the data isn't a valid record. A counter
  /// that can't be read is unknown, which is not the same as unused.
  factory UsageRecord.fromJson(Map<String, Object?> json) {
    final period = json['period'];
    final used = json['used'];
    if (period is! String || period.isEmpty || used is! int || used < 0) {
      throw FormatException('Not a usage record', json);
    }
    return UsageRecord(period: period, used: used);
  }

  /// The period this counter belongs to. See `Allowance.periodOf`.
  final String period;

  /// Uses counted in [period].
  final int used;

  /// This record as JSON-ready data.
  Map<String, Object?> toJson() => {'period': period, 'used': used};

  /// The stricter of two counters for the same pool: the later period, and the
  /// higher count when the period is the same.
  ///
  /// Use it to combine a counter kept on the device with one kept on a server,
  /// so that reinstalling the app doesn't hand out a fresh allowance.
  static UsageRecord? stricter(UsageRecord? a, UsageRecord? b) {
    if (a == null) return b;
    if (b == null) return a;
    final order = a.period.compareTo(b.period);
    if (order != 0) return order > 0 ? a : b;
    return a.used >= b.used ? a : b;
  }

  @override
  bool operator ==(Object other) =>
      other is UsageRecord && other.period == period && other.used == used;

  @override
  int get hashCode => Object.hash(period, used);

  @override
  String toString() => 'UsageRecord($period, $used)';
}
