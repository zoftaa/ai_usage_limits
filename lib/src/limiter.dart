import 'dart:async';

import 'allowance.dart';
import 'outcome.dart';
import 'record.dart';
import 'store.dart';

/// Checks an allowance before an AI call, and counts the call only once its
/// result has been delivered.
///
/// Create one limiter and send every button that starts a generation through
/// [guard]. A path that skips it is unlimited and uncounted.
class UsageLimiter {
  /// Creates a limiter on top of [store].
  ///
  /// [allowWhenUnknown] decides what happens when a counter can't be read and
  /// this limiter has never seen its value: true (the default) lets the user go
  /// on, so an outage doesn't block new users.
  UsageLimiter({
    required UsageStore store,
    this.allowWhenUnknown = true,
    DateTime Function()? clock,
  })  : _store = store,
        _clock = clock ?? DateTime.now;

  /// Whether to allow a use when nothing is known about the counter.
  final bool allowWhenUnknown;

  final UsageStore _store;
  final DateTime Function() _clock;
  final Map<String, UsageRecord> _seen = {};
  final Map<String, _Run> _runs = {};

  /// The current numbers for one user and feature. Reads, never writes.
  ///
  /// When the read fails this uses the last count it saw and sets
  /// `isKnown` to false.
  Future<UsageStatus> status({
    required String user,
    required String feature,
    required Allowance allowance,
  }) async {
    if (allowance.isUnlimited) {
      return const UsageStatus(used: 0, limit: null, resetsAt: null);
    }
    final key = _key(user, feature, allowance);
    try {
      final record = await _store.read(key);
      final result = _statusOf(record, allowance);
      if (record == null) {
        _seen.remove(key);
      } else {
        _seen[key] = record;
      }
      return result;
    } catch (_) {
      return _statusOf(_seen[key], allowance, isKnown: false);
    }
  }

  /// Runs [generate] if the allowance has room, and counts it if it delivers.
  ///
  /// The order is: check the allowance, [generate], [isValid], [save], count.
  /// An error, a result that fails [isValid], a [cancel] or a newer run for the
  /// same [user] and [feature] all leave the counter alone.
  ///
  /// Starting a run retires the one before it. The older call returns
  /// [UsageCancelled] without waiting for its answer, which is neither saved nor
  /// counted. Once [save] has started, the run finishes, and a newer run waits
  /// for its count.
  Future<UsageOutcome<T>> guard<T>({
    required String user,
    required String feature,
    required Allowance allowance,
    required Future<T> Function() generate,
    bool Function(T result)? isValid,
    Future<void> Function(T result)? save,
  }) async {
    final slot = _slot(user, feature);
    final run = _Run();
    final earlier = _runs[slot];
    _runs[slot] = run;
    earlier?.retire();

    try {
      // A run that is already saving will count, so wait for its number. A
      // retired run ends at once, unless it is waiting for such a run itself.
      await earlier?.done;
      if (run.isRetired) return UsageCancelled<T>();
      final before = await status(
        user: user,
        feature: feature,
        allowance: allowance,
      );
      if (run.isRetired) return UsageCancelled<T>();
      final isBlind =
          !before.isKnown && !_seen.containsKey(_key(user, feature, allowance));
      if (isBlind ? !allowWhenUnknown : !before.isAllowed) {
        return UsageLimitReached<T>(before);
      }

      final T result;
      try {
        final answer = Future<T>.sync(generate);
        // Whichever comes first. The late one is ignored, errors included.
        final first = await Future.any<Object?>([
          answer.then((value) => (value,)),
          run.retired,
        ]);
        if (run.isRetired || first is! (T,)) return UsageCancelled<T>();
        result = first.$1;
        if (isValid != null && !isValid(result)) {
          throw InvalidResultException(result);
        }
        run.isCommitted = true;
        await save?.call(result);
      } catch (error, stackTrace) {
        if (run.isRetired) return UsageCancelled<T>();
        return UsageFailed<T>(error, stackTrace);
      }

      if (allowance.isUnlimited) {
        return UsageDelivered<T>(result, before, wasCounted: false);
      }
      try {
        final after = await _count(user, feature, allowance);
        return UsageDelivered<T>(result, after, wasCounted: true);
      } catch (_) {
        // The user has the result. A lost count is cheaper than a lost result.
        return UsageDelivered<T>(result, before, wasCounted: false);
      }
    } finally {
      if (identical(_runs[slot], run)) _runs.remove(slot);
      run.finish();
    }
  }

  /// Cancels the current run for [user] and [feature].
  ///
  /// Call it when the user leaves the screen or the connection drops. Returns
  /// false when there is nothing to cancel, or when the result is already being
  /// saved. The model provider may still bill the request.
  bool cancel({required String user, required String feature}) =>
      _runs[_slot(user, feature)]?.retire() ?? false;

  /// Raises a counter to at least [known], and never lowers it.
  ///
  /// Use it when you recognise a returning device or email, so that a reinstall
  /// or a new account doesn't hand out a fresh allowance. Throws an
  /// [ArgumentError] when [known] belongs to another kind of period.
  Future<UsageStatus> raise({
    required String user,
    required String feature,
    required Allowance allowance,
    required UsageRecord known,
  }) async {
    if (allowance.isUnlimited) {
      return const UsageStatus(used: 0, limit: null, resetsAt: null);
    }
    if (!allowance.isPeriod(known.period)) {
      throw ArgumentError.value(
          known, 'known', 'Not a ${allowance.period.name}');
    }
    final key = _key(user, feature, allowance);
    final record = await _store.update(
      key,
      (current) => UsageRecord.stricter(current, known)!,
    );
    _seen[key] = record;
    return _statusOf(record, allowance);
  }

  Future<UsageStatus> _count(
    String user,
    String feature,
    Allowance allowance,
  ) async {
    final key = _key(user, feature, allowance);
    final record = await _store.update(key, (current) {
      final now = _current(current, allowance);
      return UsageRecord(period: now.period, used: now.used + 1);
    });
    _seen[key] = record;
    return _statusOf(record, allowance);
  }

  /// The counter for the current period. It starts again only when a later
  /// period begins, so turning the clock back doesn't reset it.
  UsageRecord _current(UsageRecord? stored, Allowance allowance) {
    if (stored != null && !allowance.isPeriod(stored.period)) {
      throw FormatException('Not a ${allowance.period.name}', stored.period);
    }
    final period = allowance.periodOf(_clock());
    if (stored != null && stored.period.compareTo(period) >= 0) return stored;
    return UsageRecord(period: period, used: 0);
  }

  UsageStatus _statusOf(
    UsageRecord? stored,
    Allowance allowance, {
    bool isKnown = true,
  }) {
    final now = _current(stored, allowance);
    return UsageStatus(
      used: now.used,
      limit: allowance.limit,
      resetsAt: allowance.endOf(now.period),
      isKnown: isKnown,
    );
  }

  // The period is part of the key, so a guest's lifetime pool and the daily
  // pool they get after signing up never mix.
  static String _key(String user, String feature, Allowance allowance) =>
      '${_slot(user, feature)}/${allowance.period.name}';

  static String _slot(String user, String feature) =>
      '${Uri.encodeComponent(user)}/${Uri.encodeComponent(feature)}';
}

class _Run {
  final Completer<void> _retired = Completer<void>();
  final Completer<void> _done = Completer<void>();

  /// True once the result is being saved. From then on the run finishes.
  bool isCommitted = false;

  bool get isRetired => _retired.isCompleted;

  Future<void> get retired => _retired.future;

  Future<void> get done => _done.future;

  void finish() => _done.complete();

  bool retire() {
    if (isCommitted || isRetired) return false;
    _retired.complete();
    return true;
  }
}
