# ess - Event Stream Sourcing

A much simpler implementation of "CQRS". Only one stream and one state is
supported. The `Ess` also exposes replication capabilities.

Use `MemoryEventLog` for transient history or `SqliteEventLog` for persistence.
Open the database and await `log.migrate()` before using the SQLite log.

The state factory must provide an empty projection so ESS can replay the
committed log after a failed save.

This functionality should not be used by the apps, as it is part of the
core framework.
