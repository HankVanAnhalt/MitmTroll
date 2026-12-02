"""
Block loopback — loaded by MitmTroll itself, not listed in the addons window
============================================================================

Refuses connections from the tunnel to this Mac's loopback addresses (127.0.0.0/8, ::1),
and to 0.0.0.0 and ::, which reach the same services. Services that listen there, such as
mitmweb or a development server, are meant to be reachable from this Mac only. mitmproxy
connects wherever a device asks, so without this, anyone with the tunnel's key could reach
them. SplitTunnel.py does the same for stand-in addresses whose name points at this Mac.

The rest of the network stays reachable through the tunnel, as from any device on it.

Addons can still send flows to such a service on purpose, e.g. with
flow.request.host = "127.0.0.1": this only looks at where the device itself connected.
"""

from __future__ import annotations

import ipaddress
import logging

from mitmproxy import connection
from mitmproxy.proxy import mode_specs

log = logging.getLogger(__name__)


class BlockLoopback:
    def client_connected(self, client: connection.Client) -> None:
        if not isinstance(client.proxy_mode, mode_specs.WireGuardMode) or not client.sockname:
            return
        # For connections from the tunnel, this is where the device connected to.
        host, port, *_ = client.sockname
        try:
            address = ipaddress.ip_address(host)
        except ValueError:
            return
        # 0.0.0.0 and :: reach this Mac's own services too.
        if address.is_loopback or address.is_unspecified:
            # Setting an error makes mitmproxy close the connection right away.
            client.error = f"Connections to {host} are refused"
            log.warning(f"Refused a connection from the tunnel to {host}:{port}, an address of this Mac itself")


addons = [BlockLoopback()]
