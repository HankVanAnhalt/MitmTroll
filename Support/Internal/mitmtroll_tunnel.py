"""
The tunnel's addresses, for MitmTroll's internal addons. Keep in sync with WireGuard.swift.

Not an addon: imported by the addons next to it. The name is unique because Python keeps
one module per name for all addons.
"""

from __future__ import annotations

import ipaddress

from mitmproxy import dns
from mitmproxy.proxy import mode_specs

# mitmproxy's DNS server in the tunnel, which isn't on the local network.
DNS_SERVER = ("10.0.0.53", 53)

# The stand-in addresses that SplitTunnel.py hands out for decrypted hosts. 198.18.0.0/15
# is reserved for benchmarking (RFC 2544), so no real server uses it.
STAND_INS = ipaddress.IPv4Network("198.18.0.0/15")

# StatusPage.py's address and name. The address is one of the stand-ins, so that it goes
# through the tunnel in both configurations, but beyond those SplitTunnel.py hands out.
STATUS_ADDRESS = "198.19.255.254"
STATUS_HOST = "mitmtroll.internal"


def is_tunnel_dns(flow: dns.DNSFlow) -> bool:
    """The same check as mitmproxy's own resolver: lookups sent to the tunnel's DNS server."""
    return isinstance(flow.client_conn.proxy_mode, mode_specs.WireGuardMode) and flow.server_conn.address == DNS_SERVER
