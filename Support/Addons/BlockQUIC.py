#!name = Block QUIC
#!desc = Makes apps use HTTP/2 over TCP instead of HTTP/3 (QUIC) for decrypted hosts, which mitmproxy handles more reliably.

"""
Block QUIC — MitmTroll's built-in example addon
===============================================

What it does
------------
Apps try HTTP/3 first, which runs over QUIC (UDP port 443), and fall back to HTTP/2 over
TCP when QUIC fails. mitmproxy can decrypt both, but its TCP/TLS path is older and better
tested, and some apps behave differently when their QUIC connection is intercepted.

So this addon drops QUIC connections to every host that MitmTroll decrypts, which makes
those apps fall back to TCP. QUIC to all other hosts passes through untouched.

It recognizes them in two ways. By the host name in the connection's first packet (the
ClientHello), and by the address: MitmTroll gives decrypted hosts stand-in addresses from
198.18.0.0/15, so UDP to port 443 of such an address is QUIC to a decrypted host, even
when its first packet has no readable host name, e.g. when packets arrive out of order or
a QUIC connection moves over from another network. mitmproxy would pass those through.

When to switch it off: to look at an app's HTTP/3 traffic itself, or for an app that has
no TCP fallback.

What it shows about writing addons
----------------------------------
* The header (#! lines) at the top, which MitmTroll reads. This addon has no #!hostname
  line: it works on connections before anything is decrypted, so it doesn't need any host
  decrypted for itself. An addon that changes requests or responses lists the hosts it
  needs, e.g. `#!hostname = api.example.com, *.cdn.example.com`.
* Connection-level hooks (next_layer, udp_start) instead of the HTTP hooks (request,
  response) most addons use.
* Reading mitmproxy's options (ctx.options.allow_hosts) and logging.

Event hooks: https://docs.mitmproxy.org/stable/api/events.html
"""

from __future__ import annotations

import ipaddress
import logging
import re

from mitmproxy import ctx, udp
from mitmproxy.proxy import layer, layers
from mitmproxy.proxy.layers.quic import quic_parse_client_hello_from_datagrams

# Log lines end up in ~/Library/Logs/MitmTroll/mitmdump.log.
log = logging.getLogger(__name__)

# The stand-in addresses that MitmTroll's split tunnel gives decrypted hosts. Keep in sync
# with Support/Internal/SplitTunnel.py.
STAND_INS = ipaddress.IPv4Network("198.18.0.0/15")
QUIC_PORT = 443


def is_stand_in(host: str) -> bool:
    try:
        return ipaddress.ip_address(host) in STAND_INS
    except ValueError:
        return False  # a host name, or not an address at all


class BlockQUIC:
    def __init__(self) -> None:
        # Connections chosen in next_layer() and dropped in udp_start(), by client
        # connection ID, with the host name for the log.
        self._blocked: dict[str, str] = {}

    def next_layer(self, nextlayer: layer.NextLayer) -> None:
        """Called whenever mitmproxy has to decide which protocol a connection speaks.

        Every addon gets asked, and the first one to set `nextlayer.layer` decides. Addons
        loaded with -s run before mitmproxy's own decision, so this one can step in first.
        """
        if nextlayer.layer:
            return  # another addon has already decided

        context = nextlayer.context
        if context.client.transport_protocol != "udp" or not context.server.address:
            return  # QUIC always runs over UDP

        # A stand-in address only ever belongs to a decrypted host, so the address alone is
        # enough, without waiting for a ClientHello that may never come.
        host, port, *_ = context.server.address
        if port == QUIC_PORT and is_stand_in(host):
            self._block(nextlayer, f"a decrypted host ({host})")
            return

        # The first bytes of a QUIC connection contain the TLS ClientHello, including the
        # host name the app wants to reach (SNI). mitmproxy can parse it for us.
        try:
            hello = quic_parse_client_hello_from_datagrams([nextlayer.data_client()])
        except ValueError:
            return  # some other UDP protocol
        if hello is None or not hello.sni:
            # The ClientHello isn't complete yet. mitmproxy asks again with more data.
            return

        # MitmTroll builds `allow_hosts` from the #!hostname lines of all enabled addons.
        # mitmproxy matches these patterns against "host:port", and so do we.
        target = f"{hello.sni}:{port}"
        if not any(re.search(pattern, target, re.IGNORECASE) for pattern in ctx.options.allow_hosts):
            return  # not decrypted anyway, so QUIC can stay
        self._block(nextlayer, hello.sni)

    def _block(self, nextlayer: layer.NextLayer, name: str) -> None:
        # There's no "reject" layer. Instead, hand the connection to mitmproxy's raw UDP
        # layer. It creates a UDP flow, which udp_start() below receives and kills.
        self._blocked[nextlayer.context.client.id] = name
        nextlayer.layer = layers.UDPLayer(nextlayer.context)

    def udp_start(self, flow: udp.UDPFlow) -> None:
        """Called when a raw UDP flow starts."""
        sni = self._blocked.pop(flow.client_conn.id, None)
        if sni is not None:
            flow.kill()
            log.info(f"Blocked QUIC to {sni}, the app falls back to TCP")


addons = [BlockQUIC()]
