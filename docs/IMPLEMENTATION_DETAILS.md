# Implementation Details

The packages under `packages/*` are application-independent. The Dart Notes core
in `apps/notes` consumes them, and the Flutter prototype in `frontends/notes`
consumes that core. Neither defines shared package APIs.

## Package ownership

Important workspace packages are listed below.

| Package | Ownership |
| --- | --- |
| `cqrs` | Commands, events, blobs, projections, and runtime |
| `crdt` | Text CRDT, editor binding, and timestamp helpers |
| `peering` | Actor identities, pairing, and peer membership |
| `sync` | Command and blob replication, protocol multiplexing |
| `transport` | Peer discovery and binary channels |
| `id_generator` | ID generation |
| `time_provider` | System and deterministic clocks |
| `claudare_logging` | Explicit logging contracts and implementations |
| `isolate_sqlite` | SQLite library |

Shared packages do not depend on applications. Consumers use public package
entrypoints. Coding rules are in [CONVENTIONS.md](../CONVENTIONS.md).

See [App Development Guide](APP_DEVELOPMENT_GUIDE.md) for application
composition and [Security](SECURITY.md) for the current security posture.

## CQRS data model

Claudare applications use CQRS and event sourcing for data modeling and
replication.

### Event sourcing

`CqrsRuntime` executes commands and resolves read models from events. A command
reads typed event streams, validates a change, and appends events. `EventStore`
persists an accepted command and its events atomically. Failed commands do not
commit events.

Events, not read models, are authoritative application state. Each concrete
event type has an application-owned `EventCodec` with a stable persisted kind.

Projections maintain read models used to query application data. Use
`resolveProjection()` for a latest state or `liveProjection()` to keep a model
updated. The caller starts and stops live projections and can await `catchUp()`
after a command before reading its changes.

### Large file storage

Supply a `BlobStore` to `CqrsRuntime` to store blob bytes separately from
events. Commands use `context.blob.save` and `context.blob.delete` alongside
an event. The event store commits the blob metadata with that event. Use
`runtime.readBlob` to read the bytes by ID.

### Replication

The `sync` package coordinates cross-device replication over `Transport`. Stored
commands and their events are replicated together; optional blob replication
transfers bytes separately. Replication has not been finalized yet.
