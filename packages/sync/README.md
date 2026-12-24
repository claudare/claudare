# Sync

Command, blob, and peering replication. Pass `Connectivity` to
`SyncCoordinator` for background operation. Start the coordinator first so it
can subscribe before discovery begins. The application owns both instances
and their stores.

```dart
// At startup:
coordinator.start();
connectivity.start();

// At shutdown:
await coordinator.close();
await connectivity.close();
```

Command, blob, and peering replication run independently. To sync blobs, supply
a blob store on both devices.

For direct use, subscribe to `Connectivity.peerConnectionStream` before
starting discovery. Both endpoints must agree on the protocol carried by each
admitted channel. Connection status does not indicate synchronization progress.

Connectivity reapplies saved proxy settings as they change. A transport
factory can return null to keep sync idle until settings are available.

This is not a complete synchronization system. Authentication, identity
verification, and encryption are not provided.
