"""
Block local — loaded by MitmTroll itself, not listed in the addons window
=========================================================================

Refuses connections from the tunnel to this Mac's loopback addresses (127.0.0.0/8, ::1),
and to 0.0.0.0/8 and ::, which reach the same services. Services that listen there, such as
mitmweb or a development server, are meant to be reachable from this Mac only. mitmproxy
connects wherever a device asks, so without this, anyone with the tunnel's key could reach
them.

The rest of the network stays reachable through the tunnel, as from any device on it,
unless MitmTroll sets block_local_network: then private, link-local and multicast addresses
are refused too, such as the router, a NAS, this Mac's own address on the network and a
relay's tunnel. Devices reach the internet only, as in a guest network.

SplitTunnel.py asks `refusal` too, for the addresses it connects decrypted hosts to.

Addons can still send flows to such addresses on purpose, e.g. with
flow.request.host = "127.0.0.1": this only looks at where the device itself connected.
"""

from __future__ import annotations

import ipaddress
import logging

from mitmproxy import connection, ctx
from mitmproxy.proxy import mode_specs

log = logging.getLogger(__name__)

LOCAL_NETWORKS = [
    ipaddress.ip_network(network)
    for network in (
        "10.0.0.0/8",
        "172.16.0.0/12",
        "192.168.0.0/16",
        "100.64.0.0/10",  # shared by carriers, and used by Tailscale
        "169.254.0.0/16",
        "255.255.255.255/32",
        "fc00::/7",
        "fe80::/10",
    )
]

# "This network": 0.0.0.0 reaches this Mac's own services, and the rest of it is no
# destination anywhere.
THIS_NETWORK = ipaddress.ip_network("0.0.0.0/8")

# mitmproxy's DNS server in the tunnel, which isn't on the local network.
# Keep in sync with WireGuard.swift.
TUNNEL_DNS = ("10.0.0.53", 53)


class BlockLocal:
    # mitmproxy names addons after their class, once each: a user's addon with a class of the
    # same name, loaded first, would take this one's place.
    name = "mitmtroll_blocklocal"

    def __init__(self) -> None:
        # Local network addresses already logged: devices keep trying, e.g. to discover others.
        self.logged: set[str] = set()

    def load(self, loader) -> None:
        loader.add_option(
            "block_local_network",
            bool,
            False,
            "Also refuse connections from the tunnel to the local network, set by MitmTroll.",
        )

    def client_connected(self, client: connection.Client) -> None:
        if not isinstance(client.proxy_mode, mode_specs.WireGuardMode) or not client.sockname:
            return
        # For connections from the tunnel, this is where the device connected to.
        host, port, *_ = client.sockname
        if (host, port) == TUNNEL_DNS:
            return
        if not (where := self.refusal(host)):
            return
        # Setting an error makes mitmproxy close the connection right away.
        client.error = f"Connections to {host} are refused"
        if where == "this Mac" or host not in self.logged:
            self.logged.add(host)
            log.warning(f"Refused a connection from the tunnel to {host}:{port} on {where}")

    @staticmethod
    def refusal(host: str) -> str | None:
        """Where `host`, an IP address, is, if the tunnel may not reach it."""
        try:
            address = ipaddress.ip_address(host.split("%")[0])
        except ValueError:
            return None
        if isinstance(address, ipaddress.IPv6Address) and address.ipv4_mapped:
            address = address.ipv4_mapped
        # 0.0.0.0 and :: reach this Mac's own services too.
        if address.is_loopback or address.is_unspecified or address in THIS_NETWORK:
            return "this Mac"
        if ctx.options.block_local_network and (
            address.is_multicast or any(address in network for network in LOCAL_NETWORKS)
        ):
            return "the local network"
        return None


addons = [BlockLocal()]
