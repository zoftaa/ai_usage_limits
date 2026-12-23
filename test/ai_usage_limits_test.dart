import 'dart:async';

import 'package:ai_usage_limits/ai_usage_limits.dart';
import 'package:test/test.dart';

/// A store that can be told to fail.
class FlakyStore extends MemoryUsageStore {
  bool failReads = false;
  bool failWrites = false;

  @override
  Future<UsageRecord?> read(String key) =>
      failReads ? Future.error(StateError('offline')) : super.read(key);

  @override
  Future<UsageRecord> update(String key, UsageChange change) => failWrites
      ? Future.error(StateError('offline'))
      : super.update(key, change);
}

void main() {
  late FlakyStore store;
  late DateTime now;
  late UsageLimiter limiter;

  setUp(() {
    store = FlakyStore();
    now = DateTime(2027, 1, 31, 10);
    limiter = UsageLimiter(store: store, clock: () => now);
  });

  Future<UsageOutcome<String>> run(
    Allowance allowance, {
    String user = 'ana',
    String feature = 'summary',
    Future<String> Function()? generate,
    bool Function(String)? isValid,
    Future<void> Function(String)? save,
  }) =>
      limiter.guard(
        user: user,
        feature: feature,
        allowance: allowance,
        generate: generate ?? () async => 'text',
        isValid: isValid,
        save: save,
      );

  Future<int> used(Allowance allowance, {String user = 'ana'}) async =>
      (await limiter.status(
        user: user,
        feature: 'summary',
        allowance: allowance,
      ))
          .used;

  group('counting', () {
    test('a delivered result counts once and is saved first', () async {
      final log = <String>[];
      final outcome = await run(
        const Allowance.daily(3),
        generate: () async {
          log.add('generate');
          return 'text';
        },
        save: (_) async =>
            log.add('save, used ${await used(const Allowance.daily(3))}'),
      );
      expect(log, ['generate', 'save, used 0']);
      final delivered = outcome as UsageDelivered<String>;
      expect(delivered.value, 'text');
      expect(delivered.wasCounted, isTrue);
      expect(delivered.status.used, 1);
      expect(delivered.status.remaining, 2);
    });

    test('an error is not counted', () async {
      final outcome = await run(
        const Allowance.daily(3),
        generate: () => Future.error(StateError('timeout')),
      );
      expect((outcome as UsageFailed<String>).error, isA<StateError>());
      expect(await used(const Allowance.daily(3)), 0);
    });

    test('an error thrown before the first await is not counted', () async {
      final outcome = await run(
        const Allowance.daily(3),
        generate: () => throw StateError('bad input'),
      );
      expect(outcome, isA<UsageFailed<String>>());
      expect(await used(const Allowance.daily(3)), 0);
    });

    test('a result that fails its check is not saved or counted', () async {
      var saved = false;
      final outcome = await run(
        const Allowance.daily(3),
        generate: () async => '',
        isValid: (text) => text.isNotEmpty,
        save: (_) async => saved = true,
      );
      expect(
        (outcome as UsageFailed<String>).error,
        isA<InvalidResultException>(),
      );
      expect(saved, isFalse);
      expect(await used(const Allowance.daily(3)), 0);
    });

    test('a result that cannot be saved is not counted', () async {
      final outcome = await run(
        const Allowance.daily(3),
        save: (_) => Future.error(StateError('disk full')),
      );
      expect(outcome, isA<UsageFailed<String>>());
      expect(await used(const Allowance.daily(3)), 0);
    });

    test('the limit stops the call before anything is generated', () async {
      const allowance = Allowance.daily(1);
      await run(allowance);
      var called = false;
      final outcome = await run(
        allowance,
        generate: () async {
          called = true;
          return 'text';
        },
      );
      expect(called, isFalse);
      final status = (outcome as UsageLimitReached<String>).status;
      expect((status.used, status.limit, status.remaining), (1, 1, 0));
      expect(status.resetsAt, DateTime(2027, 2));
    });

    test('an unlimited allowance is never counted', () async {
      final outcome = await run(const Allowance.unlimited());
      final delivered = outcome as UsageDelivered<String>;
      expect(delivered.wasCounted, isFalse);
      expect(delivered.status.remaining, isNull);
      expect(await used(const Allowance.lifetime(5)), 0);
    });

    test('null is a valid result', () async {
      final outcome = await limiter.guard<String?>(
        user: 'ana',
        feature: 'summary',
        allowance: const Allowance.daily(3),
        generate: () async => null,
      );
      expect((outcome as UsageDelivered<String?>).value, isNull);
    });

    test('users, features and periods have their own pools', () async {
      await run(const Allowance.lifetime(2));
      expect(await used(const Allowance.lifetime(2)), 1);
      expect(await used(const Allowance.daily(2)), 0);
      expect(await used(const Allowance.lifetime(2), user: 'ben'), 0);
      await run(const Allowance.daily(2), user: 'a/b', feature: 'c');
      final other = await limiter.status(
        user: 'a',
        feature: 'b/c',
        allowance: const Allowance.daily(2),
      );
      expect(other.used, 0);
    });
  });

  group('cancelling', () {
    test('cancel returns at once and drops the late answer', () async {
      final answer = Completer<String>();
      var saved = false;
      final outcome = run(
        const Allowance.daily(3),
        generate: () => answer.future,
        save: (_) async => saved = true,
      );
      await pumpEventQueue();
      expect(limiter.cancel(user: 'ana', feature: 'summary'), isTrue);
      expect(await outcome, isA<UsageCancelled<String>>());
      answer.complete('late');
      await pumpEventQueue();
      expect(saved, isFalse);
      expect(await used(const Allowance.daily(3)), 0);
      expect(limiter.cancel(user: 'ana', feature: 'summary'), isFalse);
    });

    test('a late error after a cancel goes nowhere', () async {
      final answer = Completer<String>();
      final outcome = run(
        const Allowance.daily(3),
        generate: () => answer.future,
      );
      await pumpEventQueue();
      limiter.cancel(user: 'ana', feature: 'summary');
      expect(await outcome, isA<UsageCancelled<String>>());
      answer.completeError(StateError('late'));
      await pumpEventQueue();
    });

    test('a new run retires the one before it', () async {
      final slow = Completer<String>();
      final first = run(const Allowance.daily(3), generate: () => slow.future);
      await pumpEventQueue();
      final second = await run(const Allowance.daily(3));
      slow.complete('late');
      expect(await first, isA<UsageCancelled<String>>());
      expect(second, isA<UsageDelivered<String>>());
      expect(await used(const Allowance.daily(3)), 1);
    });

    test('two taps in the same moment generate once', () async {
      var calls = 0;
      Future<String> generate() async {
        calls++;
        return 'text';
      }

      final outcomes = await Future.wait([
        run(const Allowance.daily(3), generate: generate),
        run(const Allowance.daily(3), generate: generate),
      ]);
      expect(calls, 1);
      expect(outcomes.first, isA<UsageCancelled<String>>());
      expect(outcomes.last, isA<UsageDelivered<String>>());
    });

    test('a run that is saving finishes, and the next one sees its count',
        () async {
      final saving = Completer<void>();
      const allowance = Allowance.daily(1);
      final first = run(allowance, save: (_) => saving.future);
      await pumpEventQueue();
      expect(limiter.cancel(user: 'ana', feature: 'summary'), isFalse);
      final second = run(allowance);
      await pumpEventQueue();
      saving.complete();
      expect(await first, isA<UsageDelivered<String>>());
      expect(await second, isA<UsageLimitReached<String>>());
      expect(await used(allowance), 1);
    });
  });

  test('a third run still sees the count of the first', () async {
    final saving = Completer<void>();
    const allowance = Allowance.daily(1);
    final first = run(allowance, save: (_) => saving.future);
    await pumpEventQueue();
    final second = run(allowance);
    await pumpEventQueue();
    final third = run(allowance);
    await pumpEventQueue();
    saving.complete();
    expect(await first, isA<UsageDelivered<String>>());
    expect(await second, isA<UsageCancelled<String>>());
    expect(await third, isA<UsageLimitReached<String>>());
    expect(await used(allowance), 1);
  });

  group('periods', () {
    test('a daily allowance resets on the next day only', () async {
      const allowance = Allowance.daily(1);
      await run(allowance);
      now = DateTime(2027, 1, 31, 23, 59);
      expect(await used(allowance), 1);
      now = DateTime(2027, 2);
      expect(await used(allowance), 0);
    });

    test('turning the clock back does not reset it', () async {
      const allowance = Allowance.daily(1);
      await run(allowance);
      now = DateTime(2027, 1, 20);
      expect(await run(allowance), isA<UsageLimitReached<String>>());
    });

    test('a monthly allowance rolls over the year', () async {
      now = DateTime(2027, 12, 31);
      const allowance = Allowance.monthly(1);
      final outcome = await run(allowance) as UsageDelivered<String>;
      expect(outcome.status.resetsAt, DateTime(2028));
      now = DateTime(2028);
      expect(await used(allowance), 0);
    });

    test('a lifetime allowance never resets', () async {
      const allowance = Allowance.lifetime(1);
      final outcome = await run(allowance) as UsageDelivered<String>;
      expect(outcome.status.resetsAt, isNull);
      now = DateTime(2037);
      expect(await used(allowance), 1);
    });

    test('a UTC day starts at midnight UTC', () {
      const allowance = Allowance.daily(1, utc: true);
      final late = DateTime.utc(2027, 1, 31, 23, 59);
      expect(allowance.periodOf(late), '2027-01-31');
      expect(allowance.endOf('2027-01-31'), DateTime.utc(2027, 2));
    });
  });

  group('when the store fails', () {
    test('a read failure falls back to the last count it saw', () async {
      const allowance = Allowance.daily(1);
      await run(allowance);
      store.failReads = true;
      final outcome = await run(allowance);
      expect((outcome as UsageLimitReached<String>).status.isKnown, isFalse);
    });

    test('an unknown counter allows by default', () async {
      store.failReads = true;
      expect(
        await run(const Allowance.daily(1)),
        isA<UsageDelivered<String>>(),
      );
    });

    test('an unknown counter blocks when asked to', () async {
      store.failReads = true;
      limiter = UsageLimiter(
        store: store,
        clock: () => now,
        allowWhenUnknown: false,
      );
      final outcome = await run(const Allowance.daily(1));
      expect((outcome as UsageLimitReached<String>).status.isKnown, isFalse);
    });

    test('a write failure still delivers the result', () async {
      store.failWrites = true;
      final outcome = await run(const Allowance.daily(1));
      final delivered = outcome as UsageDelivered<String>;
      expect(delivered.value, 'text');
      expect(delivered.wasCounted, isFalse);
    });
  });

  group('raise', () {
    test('raises and never lowers', () async {
      const allowance = Allowance.lifetime(5);
      Future<int> raiseTo(int n) async => (await limiter.raise(
            user: 'ana',
            feature: 'summary',
            allowance: allowance,
            known: UsageRecord(period: 'ever', used: n),
          ))
              .used;
      expect(await raiseTo(3), 3);
      expect(await raiseTo(1), 3);
    });

    test('refuses a record from another kind of period', () {
      expect(
        () => limiter.raise(
          user: 'ana',
          feature: 'summary',
          allowance: const Allowance.daily(5),
          known: const UsageRecord(period: 'ever', used: 1),
        ),
        throwsArgumentError,
      );
    });

    test('stricter takes the later period, then the higher count', () {
      const old = UsageRecord(period: '2027-01-30', used: 9);
      const today = UsageRecord(period: '2027-01-31', used: 1);
      const more = UsageRecord(period: '2027-01-31', used: 2);
      expect(UsageRecord.stricter(old, today), today);
      expect(UsageRecord.stricter(today, more), more);
      expect(UsageRecord.stricter(null, old), old);
      expect(UsageRecord.stricter(null, null), isNull);
    });
  });

  group('remoteLimit', () {
    int read(int? remote) =>
        Allowance.remoteLimit(remote, fallback: 5, ceiling: 20);

    test('uses the fallback until a real value arrives', () {
      expect([read(null), read(0), read(-1)], [5, 5, 5]);
    });

    test('never passes the ceiling', () {
      expect([read(8), read(500)], [8, 20]);
    });
  });

  group('KeyValueUsageStore', () {
    late Map<String, String> disk;
    late KeyValueUsageStore keyValue;

    setUp(() {
      disk = {};
      keyValue = KeyValueUsageStore(
        read: (key) async => disk[key],
        write: (key, value) async {
          await Future<void>.delayed(Duration.zero);
          disk[key] = value;
        },
      );
    });

    UsageRecord addOne(UsageRecord? r) =>
        UsageRecord(period: 'ever', used: (r?.used ?? 0) + 1);

    test('updates at the same time all count', () async {
      await Future.wait([
        for (var i = 0; i < 5; i++) keyValue.update('k', addOne),
      ]);
      expect((await keyValue.read('k'))!.used, 5);
    });

    test('a broken value is an error, not an unused counter', () async {
      disk['k'] = '{"period":"ever","used":"many"}';
      await expectLater(keyValue.read('k'), throwsFormatException);
      await expectLater(keyValue.update('k', addOne), throwsFormatException);
      disk.remove('k');
      expect((await keyValue.update('k', addOne)).used, 1);
    });

    test('a counter of the wrong kind is unknown', () async {
      disk['ana/summary/day'] = '{"period":"ever","used":3}';
      final status = await UsageLimiter(store: keyValue).status(
        user: 'ana',
        feature: 'summary',
        allowance: const Allowance.daily(5),
      );
      expect(status.isKnown, isFalse);
    });
  });
}
