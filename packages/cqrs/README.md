# cqrs

Build applications that record commands and events and derive state from that
history. Supply domain commands, event codecs, and projections to the runtime.

Use memory storage for tests and temporary data, or SQLite for persistence. Open
and migrate SQLite stores before use; closing a store also closes its supplied
database.

For commands that use blobs, supply a blob store from `cqrs_blob.dart` to
the runtime. Save or delete blobs alongside an event in the same command.
Use the ID returned by `context.blob.save` to read the bytes later with
`runtime.readBlob`.

For peer transport and replication, see [sync](../sync/README.md). Actor
identifiers do not provide authentication.
