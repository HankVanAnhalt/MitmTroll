"""
Activity — loaded by MitmTroll itself, not listed in the addons window
======================================================================

Records when a device last used the tunnel, for the light in MitmTroll's menu. Every
connection and DNS lookup from the tunnel counts, even ones that are refused.

WireGuard has no "connected" state, only traffic: a device whose tunnel is on but idle
looks the same as one whose tunnel is off. Phones in use look up names every few seconds,
though, so in practice the light shows whether a device is using the tunnel.

The time is the modification time of the file "activity" in mitmproxy's confdir.
"""

from __future__ import annotations

import logging
import os
import time
from pathlib import Path

from mitmproxy import connection, ctx
from mitmproxy.proxy import mode_specs

log = logging.getLogger(__name__)

# MitmTroll checks the file every five seconds, so touching it more often gains nothing.
INTERVAL = 5


class Activity:
    # mitmproxy names addons after their class, once each: a user's addon with a class of the
    # same name, loaded first, would take this one's place.
    name = "mitmtroll_activity"

    def __init__(self) -> None:
        self.file: Path | None = None
        self.last_touch = 0.0

    def configure(self, updated: set[str]) -> None:
        if "confdir" in updated:
            self.file = Path(os.path.expanduser(ctx.options.confdir)) / "activity"

    def client_connected(self, client: connection.Client) -> None:
        if self.file is None or not isinstance(client.proxy_mode, mode_specs.WireGuardMode):
            return
        now = time.monotonic()
        if now - self.last_touch < INTERVAL:
            return
        self.last_touch = now
        try:
            self.file.touch()
        except OSError as e:
            log.warning(f"Cannot record tunnel activity in {self.file}: {e}")


addons = [Activity()]
