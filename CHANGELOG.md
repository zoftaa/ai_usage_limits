## 0.1.0

First release.

- `UsageLimiter.guard` checks an allowance, runs a generation, checks and saves the result, then counts it.
- Daily, monthly, lifetime and unlimited allowances.
- Cancelling, and retiring an older run when a new one starts.
- `raise` for returning users, and `remoteLimit` for limits from remote config.
- `MemoryUsageStore`, `KeyValueUsageStore` and the `UsageStore` interface.
