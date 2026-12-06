# Coding conventions

These conventions apply to new and modified shared code. `apps/notes` consumes
the shared packages, and `frontends/notes` consumes the Notes core. Neither
defines the architecture or APIs of shared packages.

## Contracts and implementations

- Treat public package entrypoints as consumer boundaries. Consumers must not
  import `src`. Package implementations and white-box tests may do so when
  needed.
- Prefer small, composable `abstract interface class` contracts.
- Name contracts for their domain without suffixes such as `Repository`,
  `Service`, or `Implementation`. Prefix concrete types with their role or
  mechanism, such as `MemoryEventStore`.
- Inject side-effects such as storage, time, IDs, logging, and similar
  collaborators through constructors.
- Treat in-memory implementations as behavioral references. Database backed
  implementations must match them. Use table-driven tests with multiple
  backends.
- Prefer one class per file. But related interfaces or cohesive domain types
  should share a file. Use nested implementation folders only when they clarify
  ownership.
- Put invariant enforcement and exception translation in the public owner of the
  operation. Keep raw persistence adapters free of ID and clock allocation.

## Logging

- Pass `Logger` explicitly through constructors. Use `NoopLogger` when output is
  suppressed and `RecordingLogger` when tests inspect diagnostics.
- Do not expose a global logger or use `print`. Do not log domain payloads,
  credentials, keys, or raw event data.

## Errors and invariants

- Unless specified explicity, treat `Error` as fatal and let it reach the
  application boundary. Use an `Exception` for validation, rejected commands,
  and other expected non-fatal outcomes.
- Handle an `Exception` only where recovery, reporting, or translation is
  needed. Preserve stack traces when translating, add context narrowly, and do
  not hide unrelated failures.
- Throw `Error` when the implemented systems are misused in consumer. If unsure
  about these boundaries, please ask.

## Tests

- Limit encoding and decoding tests to round trips for each message type and a
  few representative error cases.
