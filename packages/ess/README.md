# ess

Use ESS to maintain and replicate event-sourced state. Pass a
`MemoryEventLog()` as the `store` argument to `Ess` for in-memory use.
Reuse that log instance to replay its events in another `Ess` instance.
