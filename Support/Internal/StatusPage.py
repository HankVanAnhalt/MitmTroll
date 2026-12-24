"""
Status page — loaded by MitmTroll itself, not listed in the addons window
=========================================================================

Serves a page about MitmTroll at http://mitmtroll.internal to devices in the tunnel, so
that a Mac without a screen, e.g. a Mac mini, can be checked from the phone. Anyone with
the tunnel's key can open it, so MitmTroll's settings choose how much it shows, with
status_page:

* off (the default): no page; this addon does nothing.
* figures: how long the proxy has been running, the round trip, how fast DNS answers, and
  counts. They tell nothing about what the devices do.
* details: also the enabled addons, decrypted hosts, the addons' sections and the end of
  the log, with the names that all devices looked up.

It only reads, and shows no keys, no QR code and no mitmweb token. The log it shows is the
one MitmTroll writes, with secrets already hidden.

How it's reached
----------------
The name resolves to STATUS_ADDRESS, a stand-in address that only the tunnel's DNS hands
out. In the tunnel, mitmproxy connects to a connection's server before it reads anything,
and there's no server at that address: this addon points such connections at a listener on
this Mac, then answers the requests itself. The listener closes a connection once anything
arrives, such as a TLS handshake: the page is plain HTTP, and a browser that tries HTTPS
first falls back right away.

Only requests with STATUS_HOST as their Host get the page, so that a website can't read it
by pointing a name of its own at the address (DNS rebinding).

Sections from other addons
--------------------------
An addon adds a section with a method that returns its lines:

    class MyAddon:
        def mitmtroll_status(self) -> list[str]:
            return ["Last ad blocked 3 minutes ago"]

The section is named after the addon's class. Keep it short and free of secrets.
"""

from __future__ import annotations

import asyncio
import ipaddress
import json
import logging
import plistlib
import re
import shutil
import statistics
import time
from collections import deque
from pathlib import Path

from mitmproxy import addonmanager, ctx, dns, http, version
from mitmproxy.net.dns import classes, op_codes, types
from mitmproxy.proxy import mode_specs, server_hooks

import mitmtroll_tunnel

log = logging.getLogger(__name__)

HOST = mitmtroll_tunnel.STATUS_HOST
ADDRESS = mitmtroll_tunnel.STATUS_ADDRESS
LOG_FILE = Path.home() / "Library/Logs/MitmTroll/mitmdump.log"
LOG_LINES = 40
PROBLEM = re.compile(r"(?i)\b(error|warn(ing)?|refused|traceback|exception)\b")
SECTION_LINES = 50

# DNS figures cover this many seconds.
WINDOW = 600
SLOW = 1.0
NO_ANSWER = 10.0
# While mitmproxy resolves a lookup, it holds back what the device sends meanwhile, and
# hands a repeat to addons only after the answer. Such a repeat comes right after it.
HELD_BACK = 0.1
ASKED = "mitmtroll_status_asked"
ANSWERED = "mitmtroll_status_answered"


class DNSStats:
    """How the tunnel's lookups went in the last WINDOW seconds.

    Devices repeat a lookup with the same ID from the same port, which mitmproxy hands to
    the same flow. A repeat after the answer means that the answer was lost on the way
    back, or arrived after the device had given up on it."""

    def __init__(self) -> None:
        self.answers: deque[tuple[float, float]] = deque()  # (when, seconds it took)
        self.asked_again: deque[float] = deque()
        self.unanswered: deque[float] = deque()
        self.pending: dict[str, dns.DNSFlow] = {}  # by flow ID

    def request(self, flow: dns.DNSFlow, now: float) -> None:
        self._sweep(now)
        if ASKED not in flow.metadata:
            flow.metadata[ASKED] = flow.request.timestamp or now
            self.pending[flow.id] = flow
            return
        answered = flow.metadata.get(ANSWERED)
        if answered is not None and (flow.request.timestamp or now) - answered >= HELD_BACK:
            self.asked_again.append(now)

    def response(self, flow: dns.DNSFlow, now: float) -> None:
        asked = flow.metadata.get(ASKED)
        if asked is None:
            return
        if ANSWERED not in flow.metadata and self.pending.pop(flow.id, None) is not None:
            self.answers.append((now, now - asked))
        flow.metadata[ANSWERED] = now

    def error(self, flow: dns.DNSFlow) -> None:
        self.pending.pop(flow.id, None)

    def summary(self, now: float) -> dict:
        self._sweep(now)
        for events in (self.asked_again, self.unanswered):
            while events and now - events[0] > WINDOW:
                events.popleft()
        while self.answers and now - self.answers[0][0] > WINDOW:
            self.answers.popleft()
        times = [seconds for _, seconds in self.answers]
        return {
            "minutes": WINDOW // 60,
            "lookups": len(times),
            "median_ms": round(statistics.median(times) * 1000) if times else None,
            "slowest_ms": round(max(times) * 1000) if times else None,
            "slow": sum(seconds >= SLOW for seconds in times),
            "slow_after_s": SLOW,
            "asked_again": len(self.asked_again),
            "unanswered": len(self.unanswered),
            "unanswered_after_s": NO_ANSWER,
        }

    def _sweep(self, now: float) -> None:
        for key, flow in list(self.pending.items()):
            if now - flow.metadata[ASKED] >= NO_ANSWER:
                del self.pending[key]
                self.unanswered.append(now)


def mitmtroll_version() -> str | None:
    """From the app's Info.plist, which isn't filled in when running from the sources."""
    here = Path(__file__).resolve().parent  # Contents/Resources/Internal in the app
    for plist in (here.parent.parent / "Info.plist", here.parent / "Info.plist"):
        try:
            value = plistlib.loads(plist.read_bytes()).get("CFBundleShortVersionString")
        except (OSError, plistlib.InvalidFileException):
            continue
        return None if value == "__VERSION__" else value
    return None


def pretty_host(pattern: str) -> str:
    """A pattern from MitmTroll's allow_hosts as a host name, e.g. *.example.com."""
    host = pattern.removeprefix("^").removesuffix("$").removesuffix(r":\d+")
    return host.replace("[^:]*", "*").replace(r"\.", ".")


def log_tail(size: int = 256 * 1024) -> list[str]:
    try:
        with LOG_FILE.open("rb") as file:
            start = max(0, LOG_FILE.stat().st_size - size)
            file.seek(start)
            text = file.read().decode(errors="replace")
    except OSError:
        return []
    lines = text.splitlines()[1 if start else 0:]  # the first is cut off
    # The page's own requests would fill it.
    return [line for line in lines if HOST not in line]


class StatusPage:
    # mitmproxy names addons after their class, once each: a user's addon with a class of the
    # same name, loaded first, would take this one's place.
    name = "mitmtroll_statuspage"

    def __init__(self) -> None:
        self.started = time.time()
        self.dns = DNSStats()
        self.listener: asyncio.Server | None = None
        self.listener_lock = asyncio.Lock()

    def load(self, loader) -> None:
        loader.add_option(
            "status_page", str, "off",
            "How much the status page shows, set by MitmTroll.",
            choices=["off", "figures", "details"],
        )

    def done(self) -> None:
        if self.listener is not None:
            self.listener.close()

    @staticmethod
    def _on() -> bool:
        return ctx.options.status_page != "off"

    # --- DNS ------------------------------------------------------------------------

    def dns_request(self, flow: dns.DNSFlow) -> None:
        # Runs before SystemDNS.py, which sends some lookups to another server.
        if not self._on() or not mitmtroll_tunnel.is_tunnel_dns(flow):
            return
        if flow.request.question is None:
            return
        self.dns.request(flow, time.time())
        message = flow.request
        question = message.question
        if (
            flow.response
            or flow.error
            or not message.query
            or message.op_code != op_codes.QUERY
            or question.class_ != classes.IN
            or question.name.lower().rstrip(".") != HOST
        ):
            return
        if question.type == types.A:
            address = ipaddress.IPv4Address(ADDRESS)
            flow.response = message.succeed([dns.ResourceRecord.A(question.name, address, ttl=60)])
        else:
            flow.response = message.succeed([])

    def dns_response(self, flow: dns.DNSFlow) -> None:
        self.dns.response(flow, time.time())  # only lookups the request hook saw

    def dns_error(self, flow: dns.DNSFlow) -> None:
        self.dns.error(flow)

    # --- The page -------------------------------------------------------------------

    async def server_connect(self, data: server_hooks.ServerConnectionHookData) -> None:
        if not self._on() or not data.server.address or data.server.address[0] != ADDRESS:
            return
        if data.server.transport_protocol != "tcp":
            # The listener only takes TCP: UDP would go to whatever listens on its port number
            # on this Mac, past BlockLocal.py, which only saw the status address.
            data.server.error = f"Only TCP reaches {ADDRESS}"
            return
        async with self.listener_lock:
            if self.listener is None:
                self.listener = await asyncio.start_server(self._hold, "127.0.0.1", 0)
        data.server.address = self.listener.sockets[0].getsockname()[:2]

    @staticmethod
    async def _hold(reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        """Keeps the connection open until anything arrives: for the page, nothing does."""
        try:
            await reader.read(1)
        finally:
            writer.close()

    def request(self, flow: http.HTTPFlow) -> None:
        if (
            not self._on()
            or flow.response
            or not isinstance(flow.client_conn.proxy_mode, mode_specs.WireGuardMode)
        ):
            return
        host = (flow.request.host_header or "").rsplit(":", 1)[0].lower().rstrip(".")
        if host != HOST:
            sockname = flow.client_conn.sockname
            if sockname and sockname[0] == ADDRESS:
                # Nothing else is at this address, and nothing would answer.
                flow.response = self._make(404, f"Open http://{HOST}\n", "text/plain")
            return
        if flow.request.method not in ("GET", "HEAD"):
            flow.response = self._make(405, "", "text/plain")
            return
        path = flow.request.path.split("?")[0]
        if path == "/":
            flow.response = self._make(200, PAGE, "text/html")
        elif path == "/app.js":
            flow.response = self._make(200, SCRIPT, "text/javascript")
        elif path == "/status.json":
            flow.response = self._make(200, json.dumps(self.status()), "application/json")
        elif path == "/ping":
            flow.response = self._make(204, "", "text/plain")
        else:
            flow.response = self._make(404, "Not found\n", "text/plain")

    @staticmethod
    def _make(status: int, body: str, kind: str) -> http.Response:
        return http.Response.make(status, body, {
            "Content-Type": f"{kind}; charset=utf-8",
            "Cache-Control": "no-store",
            "X-Content-Type-Options": "nosniff",
            "Content-Security-Policy":
                "default-src 'self'; style-src 'self' 'unsafe-inline'; frame-ancestors 'none'",
        })

    def status(self) -> dict:
        now = time.time()
        internal = Path(__file__).resolve().parent
        addons = [Path(script).stem for script in ctx.options.scripts
                  if Path(script).resolve().parent != internal]
        hosts = [pretty_host(p) for p in ctx.options.allow_hosts
                 if pretty_host(p) not in ("mitm.it", HOST)]
        lines = log_tail()
        problems = [line for line in lines if PROBLEM.search(line)][-10:]
        try:
            disk_free = shutil.disk_usage(LOG_FILE.parent).free
        except OSError:
            disk_free = None
        status = {
            "read_at": now,
            "proxy": {
                "mitmtroll": mitmtroll_version(),
                "mitmproxy": version.VERSION,
                "tool": "mitmweb" if type(ctx.master).__name__ == "WebMaster" else "mitmdump",
                "running_since": self.started,
                "local_network": "refused" if ctx.options.block_local_network else "reachable",
                "disk_free": disk_free,
            },
            "dns": self.dns.summary(now),
            "counts": {"addons": len(addons), "hosts": len(hosts), "problems": len(problems)},
            "details": ctx.options.status_page == "details",
        }
        if status["details"]:
            status.update(addons=addons, hosts=hosts, sections=self.sections(), problems=problems,
                          log=lines[-LOG_LINES:])
        return status

    def sections(self) -> list[dict]:
        sections = []
        for addon in addonmanager.traverse(ctx.master.addons.chain):
            method = getattr(addon, "mitmtroll_status", None)
            if addon is self or not callable(method):
                continue
            title = type(addon).__name__
            try:
                lines = [str(line) for line in method()][:SECTION_LINES]
                sections.append({"title": title, "lines": lines})
            except Exception as e:  # an addon's mistake mustn't break the page
                sections.append({"title": title, "error": f"{type(e).__name__}: {e}"})
        return sections


PAGE = """<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>MitmTroll</title>
<style>
  :root { color-scheme: light dark; --dim: #8a8a8e; --card: #f2f2f7; --bad: #d70015; --ok: #248a3d; }
  @media (prefers-color-scheme: dark) { :root { --card: #1c1c1e; --bad: #ff6961; --ok: #30d158; } }
  body { font: 16px -apple-system, system-ui, sans-serif; margin: 0 auto; max-width: 44rem; padding: 1rem; }
  h1 { font-size: 1.5rem; margin: .2rem 0 1rem; }
  h2 { font-size: 1rem; margin: 0 0 .5rem; }
  section { background: var(--card); border-radius: 12px; padding: .8rem 1rem; margin-bottom: .8rem; }
  dl { display: grid; grid-template-columns: max-content 1fr; gap: .25rem 1rem; margin: 0; }
  dt { color: var(--dim); }
  dd { margin: 0; overflow-wrap: anywhere; }
  pre { font: 12px ui-monospace, Menlo, monospace; white-space: pre-wrap; overflow-wrap: anywhere; margin: 0; }
  .bad { color: var(--bad); } .ok { color: var(--ok); } .dim { color: var(--dim); }
</style>
</head>
<body>
<h1>MitmTroll</h1>
<p id="state" class="dim">Loading…</p>
<div id="content"></div>
<script src="/app.js"></script>
</body>
</html>
"""

SCRIPT = r"""
"use strict";

function el(tag, text, cls) {
  const e = document.createElement(tag);
  if (text !== undefined) e.textContent = text;
  if (cls) e.className = cls;
  return e;
}

function section(title, ...children) {
  const s = el("section");
  s.append(el("h2", title), ...children);
  return s;
}

function list(pairs) {
  const dl = el("dl");
  for (const [term, value, cls] of pairs) dl.append(el("dt", term), el("dd", value, cls));
  return dl;
}

function ago(seconds) {
  if (seconds < 90) return Math.round(seconds) + " s";
  if (seconds < 5400) return Math.round(seconds / 60) + " min";
  if (seconds < 172800) return Math.round(seconds / 3600) + " h";
  return Math.round(seconds / 86400) + " days";
}

async function ping() {
  const times = [];
  for (let i = 0; i < 3; i++) {
    const start = performance.now();
    await fetch("/ping", { cache: "no-store" });
    times.push(performance.now() - start);
  }
  times.sort((a, b) => a - b);
  return times[1];
}

function render(s, rtt) {
  const p = s.proxy, d = s.dns, now = s.read_at;
  const content = document.getElementById("content");
  content.replaceChildren();

  content.append(section("Tunnel", list([
    ["Round trip", Math.round(rtt) + " ms from this device", rtt > 500 ? "bad" : ""],
    // The page only loads while the proxy runs: how long it has been is what tells.
    ["Running for", ago(now - p.running_since) + " (" + p.tool + ")"],
    ["Local network", p.local_network],
    ["MitmTroll", p.mitmtroll || "from the sources"],
    ["mitmproxy", p.mitmproxy],
    ["Free disk", p.disk_free === null ? "unknown" : (p.disk_free / 1e9).toFixed(1) + " GB",
     p.disk_free !== null && p.disk_free < 1e9 ? "bad" : ""],
  ])));

  const pct = n => d.lookups ? " (" + Math.round(100 * n / d.lookups) + " %)" : "";
  content.append(section("DNS, last " + d.minutes + " min", list([
    ["Lookups", String(d.lookups)],
    ["Answer time", d.lookups ? d.median_ms + " ms median, slowest " + d.slowest_ms + " ms" : "–"],
    ["Slower than " + d.slow_after_s + " s", d.slow + pct(d.slow), d.slow ? "bad" : ""],
    ["Asked again after the answer", d.asked_again + pct(d.asked_again), d.asked_again ? "bad" : ""],
    ["No answer within " + d.unanswered_after_s + " s", String(d.unanswered), d.unanswered ? "bad" : ""],
  ])));

  if (!s.details) {
    const c = s.counts;
    content.append(section("Addons and log", list([
      ["Enabled addons", String(c.addons)],
      ["Decrypted hosts", String(c.hosts)],
      ["Warnings near the end of the log", String(c.problems), c.problems ? "bad" : ""],
    ]), el("p", "Names and the log show with Details in MitmTroll's settings.", "dim")));
    return;
  }

  content.append(section("Addons", list([
    ["Enabled", s.addons.length ? s.addons.join(", ") : "none"],
    ["Decrypted hosts", s.hosts.length ? s.hosts.join(", ") : "none"],
  ])));

  for (const sec of s.sections) {
    content.append(sec.error
      ? section(sec.title, el("p", sec.error, "bad"))
      : section(sec.title, el("pre", sec.lines.join("\n") || "–")));
  }

  content.append(section("Warnings and errors in the log",
    el("pre", s.problems.length ? s.problems.join("\n") : "None near the end of the log.",
       s.problems.length ? "" : "dim")));
  content.append(section("End of the log", el("pre", s.log.join("\n"))));
}

async function update() {
  const state = document.getElementById("state");
  try {
    const rtt = await ping();
    const response = await fetch("/status.json", { cache: "no-store" });
    render(await response.json(), rtt);
    state.textContent = "Updated " + new Date().toLocaleTimeString();
    state.className = "dim";
  } catch (e) {
    state.textContent = "No answer from the Mac: " + e.message;
    state.className = "bad";
  }
}

update();
setInterval(update, 10000);
"""

addons = [StatusPage()]
