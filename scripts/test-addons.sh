#!/bin/sh
# Tests MitmTroll's own addons in Support/Internal against the pinned mitmproxy release:
# runs mitmdump with them and checks what it answers. Needs dig, curl and internet access.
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
cleanup() {
  [ -n "$pid" ] && kill "$pid" 2>/dev/null && wait "$pid" 2>/dev/null
  rm -rf "$work"
}
trap cleanup EXIT

# Loads the addons from Support/Internal. mitmproxy calls a module-level load() as a hook,
# so the helper has another name.
cat > "$work/harness.py" <<EOF
import importlib.util, os, types
from mitmproxy.proxy import mode_specs

def _addon(name):
    spec = importlib.util.spec_from_file_location(name, "$PWD/Support/Internal/" + name + ".py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module

split_tunnel = _addon("SplitTunnel")
split_tunnel.SplitTunnel._is_tunnel_dns = staticmethod(lambda flow: True)
activity = _addon("Activity")
block_loopback = _addon("BlockLoopback")
# Regular mode stands in for WireGuard mode.
stand_in = types.SimpleNamespace(WireGuardMode=mode_specs.RegularMode)
activity.mode_specs = stand_in
if os.environ.get("TEST_BLOCK_LOOPBACK"):
    block_loopback.mode_specs = stand_in

addons = [activity.addons[0], block_loopback.addons[0], split_tunnel.addons[0]]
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
start --mode "dns@$dns_port" --mode "regular@$proxy_port" \
  --set 'split_tunnel_hosts=^example\.com$' --set 'split_tunnel_hosts=^[^:]*\.example\.org$'
check "decrypted host gets a stand-in address" "$(lookup example.com A)" 198.18.0.1
check "names are matched regardless of case" "$(lookup EXAMPLE.com A)" 198.18.0.1
check "wildcard matches deeper subdomains" "$(lookup a.b.example.org A)" 198.18.0.2
check "decrypted host has no IPv6 address" "$(answer example.com AAAA)" "NOERROR 0"
check "decrypted host has no HTTPS record" "$(answer example.com TYPE65)" "NOERROR 0"
check "decrypted host has no SVCB record" "$(answer example.com TYPE64)" "NOERROR 0"
other=$(lookup example.net A)
check "other hosts resolve as usual" "$(echo "$other" | grep -c '^198\.18\.')" 0
check "stand-in address leads to the real host" "$(fetch -H 'Host: example.com' http://198.18.0.1/)" 200
check "unknown stand-in address is refused" "$(fetch http://198.18.9.9/)" 502
check "tunnel activity is recorded" "$(test -f "$work/conf/activity" && echo yes)" yes
sleep 6
check "stand-in addresses are saved" "$(grep -c '"a.b.example.org", "198.18.0.2"' "$work/conf/split-tunnel.json")" 1
lookup new.example.org A > /dev/null
stop
check "unsaved addresses are saved on exit" "$(grep -c '"new.example.org"' "$work/conf/split-tunnel.json")" 1

echo "== Stand-in addresses survive a restart"
start --mode "dns@$dns_port" --mode "regular@$proxy_port" --set 'split_tunnel_hosts=^[^:]*\.example\.org$'
check "known host keeps its address" "$(lookup a.b.example.org A)" 198.18.0.2
check "host no longer decrypted resolves as usual" "$(lookup example.com A | grep -c '^198\.18\.')" 0
check "next new host gets the next address" "$(lookup c.example.org A)" 198.18.0.4
stop

echo "== Loopback block"
TEST_BLOCK_LOOPBACK=1 start --mode "regular@$proxy_port"
check "connection to a loopback address is refused" "$(fetch http://example.com/)" 000
stop
# The readiness check in start() was refused too.
check "refusal is logged" "$(grep -q 'Refused a connection from the tunnel to 127.0.0.1' "$work/mitmdump.log" && echo yes)" yes

if grep -q "Traceback" "$work/mitmdump.log"; then
  echo "FAIL  mitmdump logged an exception:"
  cat "$work/mitmdump.log"
  failures=$((failures + 1))
fi

[ "$failures" -eq 0 ] && echo "All addon tests passed." || { echo "$failures failed."; exit 1; }
