import 'dart:convert';

import 'record.dart';

/// Changes a stored counter. Must not have side effects: a database may run it
/// more than once.
typedef UsageChange = UsageRecord Function(UsageRecord? current);

/// Where the counters live.
abstract interface class UsageStore {
  /// The counter stored under [key], or null when there isn't one.
  ///
  /// Throw when the read fails. Never return null for a failure, because null
  /// means "nothing used yet".
  Future<UsageRecord?> read(String key);

  /// Applies [change] to the counter under [key] and returns the new value.
  ///
  /// Read and write in one transaction, so two devices can't both turn 4 into 5.
  Future<UsageRecord> update(String key, UsageChange change);
}

/// Keeps counters in memory. For tests and demos: they're gone on restart.
class MemoryUsageStore implements UsageStore {
  final Map<String, UsageRecord> _records = {};

  @override
  Future<UsageRecord?> read(String key) async => _records[key];

  @override
  Future<UsageRecord> update(String key, UsageChange change) async =>
      _records[key] = change(_records[key]);
}

/// Keeps counters as text in any key-value storage, such as
/// `shared_preferences`.
///
/// Updates run one after another inside this object. That covers one app on one
/// device. A user can clear local storage, so use a database with access rules
/// when the limit protects real money.
class KeyValueUsageStore implements UsageStore {
  /// Creates a store on top of a pair of functions.
  KeyValueUsageStore({
    required Future<String?> Function(String key) read,
    required Future<void> Function(String key, String value) write,
  })  : _read = read,
        _write = write;

  final Future<String?> Function(String key) _read;
  final Future<void> Function(String key, String value) _write;
  Future<void> _last = Future.value();

  @override
  Future<UsageRecord?> read(String key) async {
    final text = await _read(key);
    if (text == null) return null;
    final json = jsonDecode(text);
    if (json is! Map<String, Object?>) {
      throw FormatException('Not a usage record', text);
    }
    return UsageRecord.fromJson(json);
  }

  @override
  Future<UsageRecord> update(String key, UsageChange change) {
    final result = _last.then((_) async {
      final next = change(await read(key));
      await _write(key, jsonEncode(next.toJson()));
      return next;
    });
    // A failed update must not block the ones after it.
    _last = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }
}
