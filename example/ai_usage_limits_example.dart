import 'package:ai_usage_limits/ai_usage_limits.dart';

Future<void> main() async {
  final limiter = UsageLimiter(store: MemoryUsageStore());

  // Guests get a small trial. Signed-in users get a daily allowance.
  // Subscribers get Allowance.unlimited().
  const allowance = Allowance.daily(2);

  for (var tap = 1; tap <= 3; tap++) {
    final outcome = await limiter.guard<String>(
      user: 'user-1',
      feature: 'summary',
      allowance: allowance,
      generate: () => callYourBackend('Summarise this page'),
      isValid: (text) => text.trim().isNotEmpty,
      save: (text) async {/* write it to your database */},
    );

    switch (outcome) {
      case UsageDelivered(:final value, :final status):
        print('$value (${status.remaining} left)');
      case UsageLimitReached(:final status):
        print('Used ${status.used} of ${status.limit}. '
            'Resets at ${status.resetsAt}.');
      case UsageFailed(:final error):
        print('That did not work, and it was not counted: $error');
      case UsageCancelled():
        break;
    }
  }
}

Future<String> callYourBackend(String prompt) async => 'A short summary.';
