/// What a counter said when it was checked. Show these numbers to the user.
class UsageStatus {
  /// Creates a status.
  const UsageStatus({
    required this.used,
    required this.limit,
    required this.resetsAt,
    this.isKnown = true,
  });

  /// Uses counted in the current period.
  final int used;

  /// The limit it was checked against, or null when there is no limit.
  final int? limit;

  /// When the counter starts again, or null when it never does.
  final DateTime? resetsAt;

  /// False when the counter couldn't be read, so [used] is the last count this
  /// limiter saw, or 0 when it never saw one.
  final bool isKnown;

  /// Uses left, never below zero. Null when there is no limit.
  int? get remaining {
    final max = limit;
    if (max == null) return null;
    return used >= max ? 0 : max - used;
  }

  /// Whether another use is allowed.
  bool get isAllowed => remaining != 0;

  @override
  String toString() =>
      'UsageStatus($used of ${limit ?? 'unlimited'}, resets $resetsAt)';
}

/// How one guarded generation ended.
sealed class UsageOutcome<T> {
  const UsageOutcome();
}

/// The result was generated, passed its check and was saved.
final class UsageDelivered<T> extends UsageOutcome<T> {
  /// Creates a delivered outcome.
  const UsageDelivered(this.value, this.status, {required this.wasCounted});

  /// The generated result.
  final T value;

  /// The counter after this use.
  final UsageStatus status;

  /// False on an unlimited allowance, and when the result was delivered but the
  /// counter couldn't be written. The user keeps the result either way.
  final bool wasCounted;
}

/// The allowance is used up. Nothing was generated.
final class UsageLimitReached<T> extends UsageOutcome<T> {
  /// Creates a limit-reached outcome.
  const UsageLimitReached(this.status);

  /// The numbers the decision was based on.
  final UsageStatus status;
}

/// Something went wrong. Nothing was counted.
final class UsageFailed<T> extends UsageOutcome<T> {
  /// Creates a failed outcome.
  const UsageFailed(this.error, this.stackTrace);

  /// What `generate`, `isValid` or `save` threw, or an [InvalidResultException].
  final Object error;

  /// Where it was thrown.
  final StackTrace stackTrace;
}

/// The run was cancelled, or a newer run replaced it. Nothing was counted.
final class UsageCancelled<T> extends UsageOutcome<T> {
  /// Creates a cancelled outcome.
  const UsageCancelled();
}

/// The model answered, but `isValid` turned the result down.
class InvalidResultException implements Exception {
  /// Creates the exception for [result].
  const InvalidResultException(this.result);

  /// The result that was turned down.
  final Object? result;

  @override
  String toString() => 'InvalidResultException: the result failed its check';
}
