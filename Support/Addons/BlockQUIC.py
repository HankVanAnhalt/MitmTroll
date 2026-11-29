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

import logging
import re

from mitmproxy import ctx, udp
from mitmproxy.proxy import layer, layers
from mitmproxy.proxy.layers.quic import quic_parse_client_hello_from_datagrams

# Log lines end up in ~/Library/Logs/MitmTroll/mitmdump.log.
log = logging.getLogger(__name__)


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
        host = f"{hello.sni}:{context.server.address[1]}"
        if not any(re.search(pattern, host, re.IGNORECASE) for pattern in ctx.options.allow_hosts):
            return  # not decrypted anyway, so QUIC can stay

        # There's no "reject" layer. Instead, hand the connection to mitmproxy's raw UDP
        # layer. It creates a UDP flow, which udp_start() below receives and kills.
        self._blocked[context.client.id] = hello.sni
        nextlayer.layer = layers.UDPLayer(context)

    def udp_start(self, flow: udp.UDPFlow) -> None:
        """Called when a raw UDP flow starts."""
        sni = self._blocked.pop(flow.client_conn.id, None)
        if sni is not None:
            flow.kill()
            log.info(f"Blocked QUIC to {sni}, the app falls back to TCP")


addons = [BlockQUIC()]
