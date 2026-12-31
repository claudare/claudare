# Transport

Contracts for discovering peers by discovery ID and exchanging
ordered binary records. Subscribe to `candidateConnections`, start the
transport, then enable discovery with the local ID and known peer IDs.
The peer list controls dialing only. Identify incoming peers before use.
Disabling discovery preserves open channels and blocks new connections.
