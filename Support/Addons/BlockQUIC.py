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

It recognizes them in two ways. By the address: MitmTroll gives decrypted hosts stand-in
addresses from 198.18.0.0/15, so UDP to port 443 of such an address is QUIC to a decrypted
host, even when its first packet has no readable host name, e.g. when packets arrive out
of order or a QUIC connection moves over from another network. And by the host name in
the connection's first packet (the ClientHello), for apps that reach a decrypted host by
its real address.

When to switch it off: to look at an app's HTTP/3 traffic itself, or for an app that has
no TCP fallback.

What it shows about writing addons
----------------------------------
* The header (#! lines) at the top, which MitmTroll reads. This addon has no #!hostname
  line: it works on connections before anything is decrypted, so it doesn't need any host
  decrypted for itself. An addon that changes requests or responses lists the hosts it
  needs, e.g. `#!hostname = api.example.com, *.cdn.example.com`.
* A connection-level hook (next_layer) instead of the HTTP hooks (request, response) most
  addons use, and a layer of its own: mitmproxy runs every connection through a stack of
  layers, one per protocol, and next_layer decides which comes next.
* Reading mitmproxy's options (ctx.options.allow_hosts) and logging.

Event hooks: https://docs.mitmproxy.org/stable/api/events.html
"""

from __future__ import annotations

import ipaddress
import logging
import re
import time

from mitmproxy import ctx
from mitmproxy.proxy import commands, events, layer
from mitmproxy.proxy.layers.quic import quic_parse_client_hello_from_datagrams

# Log lines end up in ~/Library/Logs/MitmTroll/mitmdump.log.
log = logging.getLogger(__name__)

# The stand-in addresses that MitmTroll's split tunnel gives decrypted hosts. Keep in sync
# with Support/Internal/mitmtroll_tunnel.py.
STAND_INS = ipaddress.IPv4Network("198.18.0.0/15")
QUIC_PORT = 443
# An app retries, and every datagram that comes after a refusal is a new connection to
# mitmproxy. One log line per host and this many seconds is enough.
LOG_EVERY = 60


def is_stand_in(host: str) -> bool:
    try:
        return ipaddress.ip_address(host) in STAND_INS
    except ValueError:
        return False  # a host name, or not an address at all


class Refuse(layer.Layer):
    """A layer that closes the connection as soon as it starts.

    There's no ready-made "reject" layer. Handing the connection to mitmproxy's raw UDP
    layer and killing its flow doesn't do it either: in mitmproxy 12, the UDP layer goes on
    relaying a killed flow, so the app's QUIC would get through after all.
    """

    def _handle_event(self, event: events.Event) -> layer.CommandGenerator[None]:
        if isinstance(event, events.Start):
            yield commands.CloseConnection(self.context.client)
        else:
            yield from ()  # nothing more to do; the connection is gone


class BlockQUIC:
    def __init__(self) -> None:
        self._logged: dict[str, float] = {}  # host -> when it was last logged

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
            self._refuse(nextlayer, f"a decrypted host ({host})")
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
        self._refuse(nextlayer, hello.sni)

    def _refuse(self, nextlayer: layer.NextLayer, name: str) -> None:
        nextlayer.layer = Refuse(nextlayer.context)
        now = time.monotonic()
        if now - self._logged.get(name, -LOG_EVERY) >= LOG_EVERY:
            self._logged[name] = now
            log.info(f"Blocked QUIC to {name}, the app falls back to TCP")


addons = [BlockQUIC()]
