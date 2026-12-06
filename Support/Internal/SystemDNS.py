"""
System DNS — loaded by MitmTroll itself, not listed in the addons window
========================================================================

Forwards the tunnel's DNS lookups for anything but addresses (HTTPS, SVCB, TXT, ...) to
this Mac's DNS server.

mitmproxy can't read macOS's DNS servers when one of them has a zone index, such as
fe80::1%en0, which macOS lists when the router announces itself over IPv6. It then
resolves A and AAAA lookups through macOS (getaddrinfo), which is fine, and answers all
others with "Cannot resolve, dns_name_servers unknown". This addon sends those to the
first server in /etc/resolv.conf without a zone index instead. macOS rewrites that file
when the network changes, and it's read again then, so a new network applies right away.

A and AAAA lookups stay with mitmproxy, and so does everything if dns_name_servers is set,
e.g. in config.yaml.
"""

from __future__ import annotations

from pathlib import Path

from mitmproxy import ctx, dns
from mitmproxy.net.dns import op_codes, types
from mitmproxy.proxy import mode_specs

RESOLV_CONF = Path("/etc/resolv.conf")


def first_server(text: str) -> str | None:
    """The first name server that mitmproxy can use: one without a zone index."""
    for line in text.splitlines():
        fields = line.split()
        if len(fields) >= 2 and fields[0] == "nameserver" and "%" not in fields[1]:
            return fields[1]
    return None


class SystemDNS:
    # mitmproxy names addons after their class, once each: a user's addon with a class of the
    # same name, loaded first, would take this one's place.
    name = "mitmtroll_systemdns"

    def __init__(self) -> None:
        self.read_at: float | None = None
        self.server: str | None = None

    def dns_request(self, flow: dns.DNSFlow) -> None:
        if flow.response or flow.error or not self._is_tunnel_dns(flow) or ctx.options.dns_name_servers:
            return
        message = flow.request
        question = message.question
        if not message.query or message.op_code != op_codes.QUERY or question is None:
            return
        if question.type in (types.A, types.AAAA):
            return
        if server := self._server():
            # mitmproxy sends the lookup there and passes the answer on, as its own resolver
            # does with the servers it knows.
            flow.server_conn.address = (server, 53)

    def _server(self) -> str | None:
        try:
            modified = RESOLV_CONF.stat().st_mtime
            if modified != self.read_at:
                self.server = first_server(RESOLV_CONF.read_text(errors="replace"))
                self.read_at = modified
        except OSError:
            return None
        return self.server

    @staticmethod
    def _is_tunnel_dns(flow: dns.DNSFlow) -> bool:
        # The same check as mitmproxy's own resolver: lookups sent to the tunnel's DNS server.
        return (
            isinstance(flow.client_conn.proxy_mode, mode_specs.WireGuardMode)
            and flow.server_conn.address == ("10.0.0.53", 53)
        )


addons = [SystemDNS()]
