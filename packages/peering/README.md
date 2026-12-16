# peering

Stores device identity, trusted peer membership, and proxy configuration.

Open one `Peering` per store with the public key from the identity store.
Use `MemoryPeeringStore` for temporary state or `SqlitePeeringStore` for
persistent membership.

Only merge snapshots from trusted devices. Each snapshot shares the entire
membership, permanent removals and proxy configuration. Exchange snapshots
in both directions to pair two devices.
