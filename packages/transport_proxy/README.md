# Transport Proxy

A peer transport that discovers and connects peers through a WebSocket proxy
implemented in `backend/proxy`.

A room supports eight simultaneous connections. Discovery IDs may be shared by
multiple connections. Changing filters or stopping discovery leaves established
connections open.
