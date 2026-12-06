"""
Split tunnel — loaded by MitmTroll itself, not listed in the addons window
==========================================================================

Lets devices send only the traffic of decrypted hosts through the tunnel, while everything
else goes straight to the internet. The tunnel then only needs these routes:

    AllowedIPs = 10.0.0.53/32, 198.18.0.0/15

How it works
------------
Devices send all DNS lookups to mitmproxy (10.0.0.53), whatever AllowedIPs says. For a host
that MitmTroll decrypts, this addon answers with a stand-in address from 198.18.0.0/15
instead of the real one, so the device sends that host's traffic through the tunnel. When
such a connection reaches mitmproxy, the addon looks up the host name and replaces the
stand-in address with the real one, and mitmproxy connects to the real server.

So that no traffic to these hosts slips past the tunnel, the addon answers their IPv6 (AAAA)
and HTTPS/SVCB lookups with no records: HTTPS records can carry the server's real addresses.

This runs whichever configuration a device uses. With AllowedIPs = 0.0.0.0/0, the stand-in
addresses go through the tunnel like everything else.

Stand-in addresses are kept in split-tunnel.json in mitmproxy's confdir, so that addresses
devices still have cached keep working after a restart.
"""

from __future__ import annotations

import asyncio
import ipaddress
import json
import logging
import os
import re
import socket
from collections import OrderedDict
from collections.abc import Sequence
from pathlib import Path

from mitmproxy import ctx, dns
from mitmproxy.net.dns import classes, op_codes, types
from mitmproxy.proxy import mode_specs, server_hooks

log = logging.getLogger(__name__)

# 198.18.0.0/15 is reserved for benchmarking (RFC 2544), so no real server uses it.
# Keep in sync with WireGuard.swift.
NETWORK = ipaddress.IPv4Network("198.18.0.0/15")
FIRST = int(NETWORK.network_address) + 1
# Fewer than the network holds: with a wildcard host, every new name gets an address, and
# all of them are saved and read again. Once they're used up, the address handed out
# longest ago is reused, long after devices have forgotten it (see TTL).
MAX_ADDRESSES = 16384
LAST = FIRST + MAX_ADDRESSES - 1

# Short, so that devices pick up changes to the decrypted hosts soon.
TTL = 60

# Record types answered with no records for decrypted hosts.
EMPTY_TYPES = (types.AAAA, types.HTTPS, types.SVCB)

# An app often looks up several new hosts at once. Save them together, this many seconds later.
SAVE_DELAY = 5


class SplitTunnel:
    # mitmproxy names addons after their class, once each: a user's addon with a class of the
    # same name, loaded first, would take this one's place.
    name = "mitmtroll_splittunnel"

    def __init__(self) -> None:
        self.patterns: list[re.Pattern[str]] = []
        # Host name -> stand-in address, least recently handed out first.
        self.addresses: OrderedDict[str, int] = OrderedDict()
        self.hosts: dict[int, str] = {}
        # The lowest address never handed out.
        self.next = FIRST
        self.file: Path | None = None
        self.pending_save: asyncio.TimerHandle | None = None

    def load(self, loader) -> None:
        loader.add_option(
            "split_tunnel_hosts",
            Sequence[str],
            [],
            "Host name patterns that get stand-in addresses, set by MitmTroll.",
        )

    def configure(self, updated: set[str]) -> None:
        if "split_tunnel_hosts" in updated:
            self.patterns = [re.compile(p, re.IGNORECASE) for p in ctx.options.split_tunnel_hosts]
        if "confdir" in updated:
            self.file = Path(os.path.expanduser(ctx.options.confdir)) / "split-tunnel.json"
            self._read()

    def done(self) -> None:
        if self.pending_save is not None:
            self.pending_save.cancel()
            self._write()

    def dns_request(self, flow: dns.DNSFlow) -> None:
        if not self._is_tunnel_dns(flow) or flow.response or flow.error:
            return  # another addon has already answered
        message = flow.request
        question = message.question
        if (
            not message.query
            or message.op_code != op_codes.QUERY
            or question is None
            or question.class_ != classes.IN
        ):
            return
        name = question.name.lower().rstrip(".")
        if not any(p.search(name) for p in self.patterns):
            return  # resolved as usual

        if question.type == types.A:
            address = ipaddress.IPv4Address(self._address(name))
            flow.response = message.succeed([dns.ResourceRecord.A(question.name, address, ttl=TTL)])
        elif question.type in EMPTY_TYPES:
            flow.response = message.succeed([])

    async def server_connect(self, data: server_hooks.ServerConnectionHookData) -> None:
        if not data.server.address:
            return
        host, port, *_ = data.server.address
        try:
            address = ipaddress.IPv4Address(host)
        except ValueError:
            return
        if address not in NETWORK:
            return
        name = self.hosts.get(int(address))
        if name is None:
            # Only happens if split-tunnel.json was lost while a device still had the address.
            data.server.error = f"Unknown split tunnel address {address}"
            return
        try:
            infos = await asyncio.get_running_loop().getaddrinfo(name, port, type=socket.SOCK_STREAM)
        except OSError as e:
            data.server.error = f"Cannot look up {name}: {e}"
            return
        # IPv4 first: devices reach these hosts over IPv4 in the tunnel, which has no IPv6,
        # and a Mac with an IPv6 address but no working IPv6 would fail on an IPv6 one.
        addresses = sorted((sockaddr[0] for *_, sockaddr in infos), key=lambda a: ":" in a)
        # BlockLocal.py only sees the stand-in address. A name that points at this Mac, such
        # as localhost or one an addon's wildcard matches, would reach services meant for
        # this Mac alone; one that points at the local network, a network it may block.
        block_local = ctx.master.addons.get("mitmtroll_blocklocal")
        if block_local is None:
            data.server.error = "BlockLocal.py isn't loaded"
            return
        for refused in addresses:
            if where := block_local.refusal(refused):
                data.server.error = f"{name} points at {where} ({refused})"
                log.warning(f"Refused a connection from the tunnel to {name}, which points at {where} ({refused})")
                return
        # Connect to the address checked here, not to the name: mitmproxy would look it up
        # again, and a DNS server that changes its answer in between could point it at an
        # address refused here. As for connections without stand-in addresses, addons find the name in
        # flow.request.pretty_host. The server still gets it as SNI.
        data.server.address = (addresses[0], port)
        data.server.sni = name

    @staticmethod
    def _is_tunnel_dns(flow: dns.DNSFlow) -> bool:
        # The same check as mitmproxy's own resolver: lookups sent to the tunnel's DNS server.
        return (
            isinstance(flow.client_conn.proxy_mode, mode_specs.WireGuardMode)
            and flow.server_conn.address == ("10.0.0.53", 53)
        )

    def _address(self, name: str) -> int:
        if name in self.addresses:
            self.addresses.move_to_end(name)
            return self.addresses[name]
        if self.next <= LAST:
            address = self.next
            self.next += 1
        else:
            # All addresses are taken: reuse the one handed out longest ago.
            old, address = self.addresses.popitem(last=False)
            log.info(f"Split tunnel address {ipaddress.IPv4Address(address)} moves from {old} to {name}")
        self.addresses[name] = address
        self.hosts[address] = name
        if self.pending_save is None:
            self.pending_save = asyncio.get_running_loop().call_later(SAVE_DELAY, self._write)
        return address

    def _read(self) -> None:
        self.addresses.clear()
        self.hosts.clear()
        self.next = FIRST
        if self.file is None or not self.file.exists():
            return
        try:
            entries = json.loads(self.file.read_text())["addresses"]
            for name, text in entries:
                address = int(ipaddress.IPv4Address(text))
                if FIRST <= address <= LAST and address not in self.hosts:
                    self.addresses[name] = address
                    self.hosts[address] = name
        except (OSError, ValueError, KeyError, TypeError) as e:
            log.warning(f"Ignoring {self.file}: {e}")
            self.addresses.clear()
            self.hosts.clear()
        self.next = max(self.hosts, default=FIRST - 1) + 1

    def _write(self) -> None:
        self.pending_save = None
        if self.file is None:
            return
        entries = [[name, str(ipaddress.IPv4Address(a))] for name, a in self.addresses.items()]
        temporary = self.file.with_suffix(".tmp")
        try:
            temporary.write_text(json.dumps({"addresses": entries}))
            temporary.replace(self.file)
        except OSError as e:
            log.warning(f"Cannot save {self.file}: {e}")


addons = [SplitTunnel()]
