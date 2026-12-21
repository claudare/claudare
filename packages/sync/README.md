# Sync

Command, blob, and peering replication. Use a coordinator for background
operation, or combine a transport and replicator directly when the application
needs to control them.

For direct use, create a `ReplicationSessionContext` for each peer channel.
Start it with the matching replication factory and observe `done` for failures
and cleanup. Reuse the factory across connections.

Use the `transport` package for peer connections and multiplexing. Injected
stores remain caller-owned, and connection status does not indicate
synchronization progress.

The coordinator reapplies saved proxy settings as they change. A transport
factory can return null to keep sync idle until settings are available.

Supply the runtime’s `BlobStore` to `SyncCoordinator` to exchange blob bytes.
Each peer session pulls missing bytes in local blob log order, retrying blobs
the peer could not supply. Without storage, the coordinator replies missing.

This is not a complete synchronization system. Authentication, identity
verification, and encryption are not provided.
