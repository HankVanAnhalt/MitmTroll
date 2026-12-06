#!/bin/sh
# Tests MitmTroll's own addons in Support/Internal and the built-in ones in Support/Addons
# against the pinned mitmproxy release: runs mitmdump with them and checks what it answers.
# Needs dig, curl and internet access.
#
#   scripts/test-addons.sh
#
# There's no WireGuard client here, so mitmproxy's DNS and regular proxy modes stand in for
# the tunnel: a harness makes the addons treat their traffic as if it came through it.
set -eu
cd "$(dirname "$0")/.."

archive=$(scripts/mitmproxy-archive.sh)
runtime=.build/test-mitmproxy/$(basename "$archive" .tar.gz)
mitmdump=$runtime/mitmproxy.app/Contents/MacOS/mitmdump
if [ ! -x "$mitmdump" ]; then
  mkdir -p "$runtime"
  tar -xzf "$archive" -C "$runtime"
fi

dns_port=15353
proxy_port=18080
work=$(mktemp -d)
pid=
web_pid=
counter=
# With set -e, a kill that fails because the process has already ended would end the script
# with an error here, after all tests passed.
cleanup() {
  [ -n "$pid" ] && kill "$pid" 2>/dev/null && wait "$pid" 2>/dev/null
  [ -n "$web_pid" ] && { kill "$web_pid" 2>/dev/null || true; }
  [ -n "$counter" ] && { kill "$counter" 2>/dev/null || true; }
  rm -rf "$work"
}
trap cleanup EXIT

# Loads the addons from Support/Internal. mitmproxy calls a module-level load() as a hook,
# so the helper has another name.
cat > "$work/harness.py" <<EOF
import importlib.util, os, sys, types
from mitmproxy.proxy import mode_specs

# As mitmproxy does while it loads them, so that they find mitmtroll_tunnel next to them.
sys.path.insert(0, "$PWD/Support/Internal")
import mitmtroll_tunnel
mitmtroll_tunnel.is_tunnel_dns = lambda flow: True

def _addon(name):
    spec = importlib.util.spec_from_file_location(name, "$PWD/Support/Internal/" + name + ".py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module

split_tunnel = _addon("SplitTunnel")
if os.environ.get("TEST_SPLIT_TUNNEL_SIZE"):
    split_tunnel.LAST = split_tunnel.FIRST + int(os.environ["TEST_SPLIT_TUNNEL_SIZE"]) - 1
system_dns = _addon("SystemDNS")
if os.environ.get("TEST_RESOLV_CONF"):
    system_dns.RESOLV_CONF = system_dns.Path(os.environ["TEST_RESOLV_CONF"])
# In DNS mode, mitmproxy's resolver takes every lookup. In the tunnel, it leaves those that
# an addon sent elsewhere, which DNS mode marks by giving them a server address at all.
from mitmproxy.addons import dns_resolver
_should_resolve = dns_resolver.DnsResolver._should_resolve
dns_resolver.DnsResolver._should_resolve = staticmethod(lambda flow: _should_resolve(flow) and flow.server_conn.address is None)
activity = _addon("Activity")
block_local = _addon("BlockLocal")
# Regular mode stands in for WireGuard mode.
stand_in = types.SimpleNamespace(WireGuardMode=mode_specs.RegularMode)
activity.mode_specs = stand_in
if os.environ.get("TEST_BLOCK_LOCAL"):
    block_local.mode_specs = stand_in

# A DNS server that changes its answer: rebind.test first points at this Mac's network
# address, where nothing listens on the test port, then at 127.0.0.1. lan.test is on the
# local network. dual.test has an IPv6 address that leads nowhere first, then
# example.com's IPv4 addresses, as on a Mac with an IPv6 address but no working IPv6.
import socket
_getaddrinfo = socket.getaddrinfo
_rebind_lookups = 0
def _rebinding_getaddrinfo(host, *args, **kwargs):
    global _rebind_lookups
    if host == "rebind.test":
        _rebind_lookups += 1
        if _rebind_lookups == 1:
            probe = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            probe.connect(("192.0.2.1", 9))  # sends nothing, only picks the outgoing address
            host = probe.getsockname()[0]
            probe.close()
        else:
            host = "127.0.0.1"
    elif host == "lan.test":
        host = "192.168.0.1"
    elif host == "dual.test":
        port = args[0] if args else kwargs.get("port")
        nowhere = (socket.AF_INET6, socket.SOCK_STREAM, socket.IPPROTO_TCP, "", ("2001:db8::1", port, 0, 0))
        return [nowhere] + _getaddrinfo("example.com", port, socket.AF_INET, socket.SOCK_STREAM)
    return _getaddrinfo(host, *args, **kwargs)
socket.getaddrinfo = _rebinding_getaddrinfo

addons = [activity.addons[0], block_local.addons[0], split_tunnel.addons[0], system_dns.addons[0]]
EOF

failures=0
check() {
  if [ "$2" = "$3" ]; then
    echo "ok    $1"
  else
    echo "FAIL  $1: expected '$3', got '$2'"
    failures=$((failures + 1))
  fi
}

# Every run includes the regular proxy. Its log is only complete once mitmdump has exited:
# Python buffers output to files.
start() {
  "$mitmdump" --set confdir="$work/conf" -s "$work/harness.py" "$@" > "$work/mitmdump.log" 2>&1 &
  pid=$!
  for _ in $(seq 1 60); do
    if nc -z 127.0.0.1 "$proxy_port" 2>/dev/null; then
      sleep 1  # the DNS server starts alongside
      return
    fi
    sleep 0.5
  done
  cat "$work/mitmdump.log"
  echo "mitmdump didn't start" >&2
  exit 1
}

stop() {
  kill "$pid"
  wait "$pid" 2>/dev/null || true
  pid=
}

lookup() { dig +short +time=3 +tries=1 @127.0.0.1 -p "$dns_port" "$@" | head -1; }
# "NOERROR 0" for an empty answer.
answer() {
  out=$(dig +time=3 +tries=1 @127.0.0.1 -p "$dns_port" "$@")
  echo "$(echo "$out" | sed -n 's/.*status: \([A-Z]*\).*/\1/p') $(echo "$out" | sed -n 's/.*ANSWER: \([0-9]*\).*/\1/p')"
}
fetch() {
  curl -s -o /dev/null -m 15 -w '%{http_code}' -x "http://127.0.0.1:$proxy_port" "$@" || true
}

echo "== Split tunnel and activity"
# A service only this Mac may reach.
web_port=18181
python3 -m http.server --bind 127.0.0.1 "$web_port" > /dev/null 2>&1 &
web_pid=$!
start --mode "dns@$dns_port" --mode "regular@$proxy_port" \
  --set 'split_tunnel_hosts=^example\.com$' --set 'split_tunnel_hosts=^[^:]*\.example\.org$' \
  --set 'split_tunnel_hosts=^localhost$' --set 'split_tunnel_hosts=^rebind\.test$'
check "decrypted host gets a stand-in address" "$(lookup example.com A)" 198.18.0.1
check "names are matched regardless of case" "$(lookup EXAMPLE.com A)" 198.18.0.1
check "wildcard matches deeper subdomains" "$(lookup a.b.example.org A)" 198.18.0.2
check "decrypted host has no IPv6 address" "$(answer example.com AAAA)" "NOERROR 0"
check "decrypted host has no HTTPS record" "$(answer example.com TYPE65)" "NOERROR 0"
check "decrypted host has no SVCB record" "$(answer example.com TYPE64)" "NOERROR 0"
other=$(lookup example.net A)
check "other hosts resolve as usual" "$(echo "$other" | grep -c '^198\.18\.')" 0
check "stand-in address leads to the real host" "$(fetch -H 'Host: example.com' http://198.18.0.1/)" 200
# mitmproxy checks the real server's certificate, which only fits if it gets the name as SNI.
check "stand-in address leads to the real host over HTTPS" "$(fetch -k --connect-to example.com:443:198.18.0.1:443 https://example.com/)" 200
check "the real host gets its name as SNI when the device sends none" "$(fetch -k -H 'Host: example.com' https://198.18.0.1/)" 200
check "unknown stand-in address is refused" "$(fetch http://198.18.9.9/)" 502
local_stand_in=$(lookup localhost A)
check "local service answers directly" "$(curl -s -o /dev/null -m 5 -w '%{http_code}' "http://127.0.0.1:$web_port/")" 200
check "stand-in for a name of this Mac is refused" "$(fetch "http://$local_stand_in:$web_port/")" 502
rebind_stand_in=$(lookup rebind.test A)
check "a name that points at this Mac after the check is refused" "$(fetch "http://$rebind_stand_in:$web_port/")" 502
check "tunnel activity is recorded" "$(test -f "$work/conf/activity" && echo yes)" yes
sleep 6
check "stand-in addresses are saved" "$(grep -c '"a.b.example.org", "198.18.0.2"' "$work/conf/split-tunnel.json")" 1
lookup new.example.org A > /dev/null
stop
check "unsaved addresses are saved on exit" "$(grep -c '"new.example.org"' "$work/conf/split-tunnel.json")" 1
check "refusal of a name of this Mac is logged" "$(grep -c 'Refused a connection from the tunnel to localhost' "$work/mitmdump.log")" 1
kill "$web_pid" 2>/dev/null; wait "$web_pid" 2>/dev/null || true; web_pid=

echo "== Stand-in addresses survive a restart"
start --mode "dns@$dns_port" --mode "regular@$proxy_port" --set 'split_tunnel_hosts=^[^:]*\.example\.org$'
check "known host keeps its address" "$(lookup a.b.example.org A)" 198.18.0.2
check "host no longer decrypted resolves as usual" "$(lookup example.com A | grep -c '^198\.18\.')" 0
check "next new host gets the next address" "$(lookup c.example.org A)" 198.18.0.6
stop

echo "== Split tunnel prefers IPv4"
start --mode "dns@$dns_port" --mode "regular@$proxy_port" --set 'split_tunnel_hosts=^dual\.test$'
check "a host whose IPv6 address leads nowhere is reached over IPv4" "$(fetch -H 'Host: example.com' "http://$(lookup dual.test A)/")" 200
stop

echo "== Split tunnel reuses the oldest address"
rm -f "$work/conf/split-tunnel.json"
TEST_SPLIT_TUNNEL_SIZE=3 start --mode "dns@$dns_port" --mode "regular@$proxy_port" \
  --set 'split_tunnel_hosts=^[^:]*\.example\.org$'
lookup a.example.org A > /dev/null
lookup b.example.org A > /dev/null
lookup c.example.org A > /dev/null
check "once all are taken, a new host gets the oldest address" "$(lookup d.example.org A)" 198.18.0.1
check "a host looked up again keeps its address" "$(lookup b.example.org A)" 198.18.0.2
check "the next new host gets the address looked up longest ago" "$(lookup e.example.org A)" 198.18.0.3
stop
unset TEST_SPLIT_TUNNEL_SIZE
check "the move is logged" "$(grep -c 'Split tunnel address 198.18.0.1 moves from a.example.org to d.example.org' "$work/mitmdump.log")" 1

echo "== Damaged split-tunnel.json"
printf 'not json' > "$work/conf/split-tunnel.json"
start --mode "dns@$dns_port" --mode "regular@$proxy_port" --set 'split_tunnel_hosts=^example\.com$'
check "a damaged file is ignored and addresses start over" "$(lookup example.com A)" 198.18.0.1
stop
check "the damaged file is logged" "$(grep -c 'Ignoring .*split-tunnel.json' "$work/mitmdump.log")" 1
check "the next save replaces it" "$(grep -c '"example.com", "198.18.0.1"' "$work/conf/split-tunnel.json")" 1

echo "== System DNS"
# A zone index, as macOS lists for a router that announces itself over IPv6, which mitmproxy can't read.
printf 'nameserver fe80::1%%en0\nnameserver 1.1.1.1\n' > "$work/resolv.conf"
TEST_RESOLV_CONF="$work/resolv.conf" start --mode "dns@$dns_port" --mode "regular@$proxy_port" \
  --set 'split_tunnel_hosts=^example\.com$'
check "other record types reach the first usable server" "$(answer cloudflare.com TYPE65)" "NOERROR 1"
check "decrypted hosts still get no HTTPS record" "$(answer example.com TYPE65)" "NOERROR 0"
printf 'nameserver 192.0.2.1\n' > "$work/resolv.conf"  # reserved for documentation, never answers
check "a new network's server applies right away" "$(answer cloudflare.com TYPE65 | grep -c NOERROR)" 0
stop
unset TEST_RESOLV_CONF

echo "== Local block"
TEST_BLOCK_LOCAL=1 start --mode "regular@$proxy_port"
check "connection to a loopback address is refused" "$(fetch http://example.com/)" 000
stop
# sh keeps an assignment made in front of a function call.
unset TEST_BLOCK_LOCAL
# The readiness check in start() was refused too.
check "refusal is logged" "$(grep -q 'Refused a connection from the tunnel to 127.0.0.1' "$work/mitmdump.log" && echo yes)" yes

# The regular mode only has the proxy's own address, so this calls the hook with mitmproxy's
# own connection objects, inside mitmdump, and prints what it decided.
cat > "$work/local-test.py" <<EOF
import importlib.util, os, sys
from mitmproxy import ctx
from mitmproxy.connection import Client
from mitmproxy.proxy import mode_specs

sys.path.insert(0, "$PWD/Support/Internal")
spec = importlib.util.spec_from_file_location("blocklocal", "$PWD/Support/Internal/BlockLocal.py")
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
block_local = module.BlockLocal()

def decide(host, port=80):
    client = Client(peername=("10.0.0.1", 50000), sockname=(host, port),
                    proxy_mode=mode_specs.ProxyMode.parse("wireguard"))
    block_local.client_connected(client)
    return "refused" if client.error else "passed"

class Test:
    def running(self):
        off = [decide("192.168.1.1"), decide("127.0.0.1"), decide("0.1.2.3")]
        ctx.options.update(block_local_network=True)
        on = [decide(host) for host in ("192.168.1.1", "fe80::1%en0", "::ffff:172.16.0.1", "224.0.0.251",
                                        "100.100.100.100", "8.8.8.8", "198.18.0.1")]
        print("LOCAL-TEST", *off, *on, decide("10.0.0.53", 53), flush=True)
        os._exit(0)

addons = [block_local, Test()]
EOF
local=$("$mitmdump" -q --set server=false --set confdir="$work/conf" -s "$work/local-test.py" 2>&1 | grep '^LOCAL-TEST' || true)
check "the local network is reachable unless block_local_network is set" "$(echo "$local" | cut -d' ' -f2)" passed
check "loopback and 0.0.0.0/8 are always refused" "$(echo "$local" | cut -d' ' -f3-4)" "refused refused"
check "private, link-local and multicast addresses are refused when set" "$(echo "$local" | cut -d' ' -f5-9)" "refused refused refused refused refused"
check "the internet and stand-in addresses stay reachable" "$(echo "$local" | cut -d' ' -f10-11)" "passed passed"
check "the tunnel's DNS server stays reachable" "$(echo "$local" | cut -d' ' -f12)" passed

echo "== Local network block with the split tunnel"
start --mode "dns@$dns_port" --mode "regular@$proxy_port" --set block_local_network=true \
  --set 'split_tunnel_hosts=^example\.com$' --set 'split_tunnel_hosts=^lan\.test$'
check "decrypted host on the internet is reached" "$(fetch -H 'Host: example.com' "http://$(lookup example.com A)/")" 200
check "stand-in for a name on the local network is refused" "$(fetch "http://$(lookup lan.test A)/")" 502
stop
check "refusal of a name on the local network is logged" "$(grep -c 'lan.test, which points at the local network (192.168.0.1)' "$work/mitmdump.log")" 1

echo "== Block QUIC"
# Without a WireGuard client there's no QUIC to send, so this calls the addon's hook with
# mitmproxy's own connection objects, inside mitmdump, and prints what it decided.
cat > "$work/quic-test.py" <<EOF
import importlib.util, os
from mitmproxy import ctx
from mitmproxy.connection import Client, Server
from mitmproxy.proxy import context, layer

spec = importlib.util.spec_from_file_location("blockquic", "$PWD/Support/Addons/BlockQUIC.py")
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)

def decide(protocol, address):
    client = Client(peername=("10.0.0.1", 50000), sockname=address, transport_protocol=protocol)
    ctx_ = context.Context(client, ctx.options)
    ctx_.server = Server(address=address, transport_protocol=protocol)
    nextlayer = layer.NextLayer(ctx_)
    module.BlockQUIC().next_layer(nextlayer)
    return "blocked" if isinstance(nextlayer.layer, module.Refuse) else "passed"

def load(loader):
    print("QUIC-TEST", decide("udp", ("198.18.0.5", 443)), decide("udp", ("198.18.0.5", 53)),
          decide("udp", ("35.186.224.28", 443)), decide("tcp", ("198.18.0.5", 443)), flush=True)
    os._exit(0)
EOF
quic=$("$mitmdump" -q --set server=false --set confdir="$work/conf" -s "$work/quic-test.py" 2>&1 | grep '^QUIC-TEST' || true)
check "UDP 443 to a stand-in address is blocked without a ClientHello" "$(echo "$quic" | cut -d' ' -f2)" blocked
check "other UDP ports to a stand-in address pass" "$(echo "$quic" | cut -d' ' -f3)" passed
check "UDP 443 elsewhere without a ClientHello passes" "$(echo "$quic" | cut -d' ' -f4)" passed
check "TCP to a stand-in address passes" "$(echo "$quic" | cut -d' ' -f5)" passed

# Blocked must mean that nothing gets through. A UDP server counts what reaches it, behind
# mitmdump in reverse mode, with the addon told that this server is a decrypted host.
udp_port=18409
cat > "$work/udp-count.py" <<EOF
import socket
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.bind(("127.0.0.1", $udp_port))
count = 0
while True:
    s.recvfrom(4096)
    count += 1
    open("$work/udp-count", "w").write(str(count))
EOF
cat > "$work/quic-harness.py" <<EOF
import importlib.util, ipaddress
spec = importlib.util.spec_from_file_location("blockquic", "$PWD/Support/Addons/BlockQUIC.py")
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
module.STAND_INS = ipaddress.IPv4Network("127.0.0.0/8")
module.QUIC_PORT = $udp_port
addons = module.addons
EOF
python3 "$work/udp-count.py" &
counter=$!
"$mitmdump" --mode "reverse:udp://127.0.0.1:$udp_port@$proxy_port" --set confdir="$work/conf" \
  -s "$work/quic-harness.py" > "$work/mitmdump.log" 2>&1 &
pid=$!
sleep 3
python3 -c "
import socket, time
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
for _ in range(5):
    s.sendto(b'quic' * 20, ('127.0.0.1', $proxy_port))
    time.sleep(0.2)
"
sleep 1
stop
kill "$counter" 2>/dev/null; wait "$counter" 2>/dev/null || true
check "no datagram of a blocked connection reaches the server" "$(cat "$work/udp-count" 2>/dev/null || echo 0)" 0
check "the block is logged once" "$(grep -c 'Blocked QUIC' "$work/mitmdump.log")" 1

echo "== Addon options"
mkdir -p "$work/options"
cat > "$work/options/Opts.py" <<EOF
from collections.abc import Sequence
from typing import Optional
from mitmproxy import ctx

def load(loader):
    loader.add_option("t_list", Sequence[str], ["a", "b"], "A list.")
    loader.add_option("t_int", int, 24, "A number.")
    loader.add_option("t_choice", str, "x", "A choice.", choices=["x", "y"])
    loader.add_option("t_ostr", Optional[str], None, "Maybe text.")

def configure(updated):
    with open("$work/options/values", "w") as f:
        f.write(f"{ctx.options.t_list} {ctx.options.t_int}")

def running():
    open("$work/options/running", "w").close()
EOF
echo "import missing_module" > "$work/options/Broken.py"
printf 'import sys\nsys.exit(1)\n' > "$work/options/Quits.py"
cat > "$work/options/Chatty.py" <<EOF
from typing import Optional
print("output without a newline", end="")

def load(loader):
    loader.add_option("t_float", Optional[float], None, "A type --set doesn't take.")
EOF

MITMTROLL_LIST_OPTIONS="[\"$work/options/Opts.py\", \"$work/options/Broken.py\", \"$work/options/Quits.py\", \"$work/options/Chatty.py\"]" \
  "$mitmdump" -q --set server=false --set confdir="$work/conf" -s Support/Internal/ListAddonOptions.py \
  > "$work/options/list.txt" 2>&1
listed=$(grep '^MITMTROLL-OPTIONS ' "$work/options/list.txt" || true)
check "lists a list option with its default" \
  "$(echo "$listed" | grep -c '"name": "t_list", "type": "sequence of str", "default": \["a", "b"\]')" 1
check "lists choices" "$(echo "$listed" | grep -c '"name": "t_choice", "type": "str", "default": \["x"\], "help": "A choice.", "choices": \["x", "y"\]')" 1
check "lists None as no value" "$(echo "$listed" | grep -c '"name": "t_ostr", "type": "optional str", "default": \[\]')" 1
check "reports an addon that fails to load" "$(echo "$listed" | grep -c '"error": "ModuleNotFoundError')" 1
check "reports an addon that calls sys.exit()" "$(echo "$listed" | grep -c '"error": "SystemExit')" 1
check "lists the next addon after output without a newline, and any option type" \
  "$(echo "$listed" | grep -c '"name": "t_float"')" 1
check "listing doesn't start the addon" "$(test -f "$work/options/running" && echo yes || echo no)" no

printf 't_list:\n  - from-config\nt_int: 5\n' > "$work/conf/config.yaml"
"$mitmdump" --set server=false --set confdir="$work/conf" -s "$work/options/Opts.py" -s Support/Internal/AddonOptions.py \
  --set 'mitmtroll_addon_options={"t_list": ["c", "d"]}' > "$work/options/apply.txt" 2>&1 &
pid=$!
sleep 4
check "the addons window wins over config.yaml" "$(cat "$work/options/values")" "['c', 'd'] 5"
# A changed help text makes mitmproxy reset the option to its default when the addon reloads.
sed -i '' 's/"A list."/"A changed list."/' "$work/options/Opts.py"
sleep 3
check "options are set again when their definition changes" "$(cut -d' ' -f1-2 "$work/options/values")" "['c', 'd']"
stop
rm "$work/conf/config.yaml"
"$mitmdump" --set server=false --set confdir="$work/conf" -s "$work/options/Opts.py" -s Support/Internal/AddonOptions.py \
  --set 'mitmtroll_addon_options={"t_list": []}' >> "$work/options/apply.txt" 2>&1 &
pid=$!
sleep 4
check "a list can be made empty" "$(cut -d' ' -f1 "$work/options/values")" "[]"
stop
if grep -q "Traceback\|Couldn't set" "$work/options/apply.txt"; then
  echo "FAIL  setting addon options logged an error:"
  cat "$work/options/apply.txt"
  failures=$((failures + 1))
fi

if grep -q "Traceback" "$work/mitmdump.log"; then
  echo "FAIL  mitmdump logged an exception:"
  cat "$work/mitmdump.log"
  failures=$((failures + 1))
fi

[ "$failures" -eq 0 ] && echo "All addon tests passed." || { echo "$failures failed."; exit 1; }
