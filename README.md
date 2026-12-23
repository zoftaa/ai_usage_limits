# ai_usage_limits

Usage limits for AI features in Dart and Flutter. Give each user a daily, monthly or lifetime allowance, and count a generation only when its result has been delivered.

Errors, empty answers, cancelled requests and late answers are never counted. When the app isn't sure the user got something, the user isn't charged for it.

- Pure Dart, no dependencies. Works in Flutter apps and on a Dart server.
- One call, `guard`, checks the limit, runs your request, checks and saves the result, then counts it.
- Starting a new generation retires the one before it, so an old answer can't arrive late and be saved or counted.
- Turning the phone's clock back doesn't reset a limit.
- Bring your own storage: local storage, Firestore, or your own server.

## Install

```sh
dart pub add ai_usage_limits
```

## Use it

```dart
final limiter = UsageLimiter(store: store);

final outcome = await limiter.guard<String>(
  user: userId,
  feature: 'summary',
  allowance: const Allowance.daily(5),
  generate: () => backend.summarise(text),
  isValid: (result) => result.trim().isNotEmpty,
  save: (result) => database.saveSummary(result),
);

switch (outcome) {
  case UsageDelivered(:final value, :final status):
    showSummary(value, left: status.remaining);
  case UsageLimitReached(:final status):
    showLimitDialog(status.used, status.limit, status.resetsAt);
  case UsageFailed():
    showMessage("That didn't work. It did not use any of your summaries.");
  case UsageCancelled():
    break;
}
```

Call `limiter.cancel(user: userId, feature: 'summary')` when the user leaves the screen or the connection drops.

## What counts

| What happened | Counted? | Outcome |
|---|---|---|
| Result checked and saved | Yes | `UsageDelivered` |
| `generate` threw an error or timed out | No | `UsageFailed` |
| `isValid` returned false (empty or cut off) | No | `UsageFailed` |
| `save` threw an error | No | `UsageFailed` |
| `cancel` was called | No | `UsageCancelled` |
| A newer run started for the same user and feature | No | `UsageCancelled` |
| The allowance was already used up | No | `UsageLimitReached` |
| `Allowance.unlimited()` | Never | `UsageDelivered` |

Your model provider may still bill you for requests that failed or were cancelled.

## Pick an allowance

```dart
const guest = Allowance.lifetime(3);    // a trial, never resets
const free = Allowance.daily(5);        // resets at the user's midnight
const starter = Allowance.monthly(100); // resets on the 1st
const paid = Allowance.unlimited();     // never counted
```

Each kind of allowance keeps its own counter. What a guest used up before signing up doesn't come out of their daily allowance.

If the number comes from remote config, clean it up first. A value that hasn't loaded yet then can't block everyone, and a typo can't open the limit:

```dart
Allowance.daily(
  Allowance.remoteLimit(config.dailyLimit, fallback: 5, ceiling: 50),
);
```

## Storage

### On the device

`KeyValueUsageStore` works with any key-value storage. With [shared_preferences](https://pub.dev/packages/shared_preferences):

```dart
final prefs = SharedPreferencesAsync();

final store = KeyValueUsageStore(
  read: prefs.getString,
  write: prefs.setString,
);
```

This is fine for a soft limit. A user can clear it by reinstalling the app.

### In a database

Implement `UsageStore` with a transaction. With [cloud_firestore](https://pub.dev/packages/cloud_firestore):

```dart
class FirestoreUsageStore implements UsageStore {
  FirestoreUsageStore(this.db);

  final FirebaseFirestore db;

  // Keys contain slashes, and a document name can't.
  DocumentReference<Map<String, dynamic>> _doc(String key) =>
      db.collection('usage').doc(key.replaceAll('/', '|'));

  UsageRecord? _record(DocumentSnapshot<Map<String, dynamic>> snapshot) {
    final data = snapshot.data();
    return data == null ? null : UsageRecord.fromJson(data);
  }

  @override
  Future<UsageRecord?> read(String key) async => _record(await _doc(key).get());

  @override
  Future<UsageRecord> update(String key, UsageChange change) =>
      db.runTransaction((transaction) async {
        final next = change(_record(await transaction.get(_doc(key))));
        transaction.set(_doc(key), next.toJson());
        return next;
      });
}
```

Write security rules that let users touch only their own counter, and that refuse a lower count for the same period. Then deploy them.

### When storage fails

A counter that can't be read is unknown, which isn't the same as unused. The limiter falls back to the last number it saw and sets `status.isKnown` to false. If it never saw one, it lets the user go on. Pass `allowWhenUnknown: false` to block instead.

If the result was delivered but the count couldn't be written, the user keeps the result and `wasCounted` is false.

## After a reinstall

If you recognise a returning device or email on your server, raise the new counter to what was used before. It never goes down:

```dart
await limiter.raise(
  user: userId,
  feature: 'summary',
  allowance: const Allowance.lifetime(3),
  known: UsageRecord(period: 'ever', used: 3),
);
```

## What it can't do

- **Protect an open endpoint.** This runs where you run it. If your AI endpoint can be called without the app, check and count on the server as well. The same package works there.
- **Stop two devices at the same second.** Each may start its last generation, and both are counted, so a user can pass the limit by one.
- **Fix a clock that's set to the future.** A use counted on a future date holds until that date. Pass your own `clock` if you have a trusted time.
- **Limit requests per minute.** That's a rate limit, and it belongs on your server.

To see what an allowance costs you, multiply it by your price per generation. Our free [AI chatbot cost calculator](https://zoftaa.com/tools/ai-chatbot-cost-calculator/) and [model price list](https://zoftaa.com/tools/ai-model-prices/) can help.

## Made by

[Zoftaa](https://zoftaa.com), a software studio in Lahore, Pakistan. Questions and bugs: open an issue, or write to hello@zoftaa.com.
