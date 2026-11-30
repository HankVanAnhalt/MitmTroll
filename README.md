# MitmTroll

A macOS menu bar app that runs [mitmproxy](https://mitmproxy.org) as a WireGuard endpoint
for iPhone and iPad. Your own Python addons can then inspect and change their apps' HTTPS
traffic.

iOS lets you trust mitmproxy's certificate for all apps, except those that pin their
certificates. Other WireGuard clients can connect too, but Android, for example, only
trusts such certificates in apps that opt in.

> MitmTroll is an independent project, not affiliated with, endorsed by or supported by the
> mitmproxy project.

![MitmTroll's addons window and menu](docs/screenshot.png)

## Features

- **Python addons** that hook into mitmproxy to inspect, change, block or answer requests.
  Load them from a local folder or GitHub repositories, and switch each one on and off.
  Edits take effect within seconds. See [Addons](#addons).
- **Selective decryption:** each addon names the hosts it needs, and only those are
  decrypted. Everything else passes through untouched, so unrelated apps keep working.
- **Split tunnel:** optionally, devices send only DNS and the decrypted hosts through the
  tunnel, and everything else goes straight to the internet. See
  [What goes through the tunnel](#what-goes-through-the-tunnel).
- **One-click proxy** in the menu bar. Devices connect by scanning a QR code.
- **mitmweb on demand** to inspect flows, plus a live log.
- **Runs unattended** on a Mac that stays on, such as a Mac mini: mitmproxy is restarted
  after a crash, the Homebrew service starts at login, and the Mac stays awake while the
  proxy is on.
- **Installed from source with Homebrew:** no Xcode, no Apple Developer ID.
- **Complete uninstall** from the menu.

More in the docs: [Use MitmTroll away from home](docs/away-from-home.md), e.g. on mobile
data or behind CGNAT, and the [FAQ](docs/faq.md).

## Install

Needs the Command Line Tools and Homebrew:

```sh
brew tap hankvananhalt/mitmtroll https://github.com/HankVanAnhalt/MitmTroll
brew trust --formula hankvananhalt/mitmtroll/mitmtroll
brew install mitmtroll
brew services start mitmtroll
```

Homebrew only loads formulae from other taps once you trust them. `brew trust --formula`
trusts this one formula, not everything the tap might add later.

To update, click the arrow behind `…` in the menu. Or run
`brew upgrade mitmtroll && brew services restart mitmtroll`. To follow `main` instead of
releases, install with `--HEAD`. The menu then updates to the latest commit, as does
`brew upgrade --fetch-HEAD`. Updates keep the keys, the certificate and your settings, so
devices keep working.

mitmproxy itself is the official notarized release, pinned by version and checksum in
[Formula/mitmtroll.rb](Formula/mitmtroll.rb).

## Connect an iPhone or iPad

1. Allow incoming connections for `mitmdump` in the Mac's firewall (UDP port 51820).
2. Click the MitmTroll menu bar icon, then the QR code button. Choose what goes through
   the tunnel and, if needed, an endpoint (see below), then click **Show QR Code**.
3. In the WireGuard app, add a tunnel from the QR code and turn it on.
4. In Safari, open <http://mitm.it> and install the iOS profile. Enable it under
   Settings › General › VPN & Device Management, then turn on full trust under
   Settings › General › About › Certificate Trust Settings. This is only needed once:
   the certificate stays valid when you change the tunnel's settings.

The device has to be on the same network as the Mac, or reach it some other way: forward
UDP port 51820 to the Mac, or relay that port through a server with a public address.
Then enter that address under **Endpoint**, e.g. `203.0.113.7` or
`vpn.example.com:51820`. Left empty, the QR code uses the Mac's address on the local
network. [Use MitmTroll away from home](docs/away-from-home.md) explains both ways, with
a step-by-step guide for the relay.

All devices share one tunnel configuration, so only one of them can be connected at a
time. Turn the tunnel off on one device before you turn it on on another.

### Keep the QR code private

The QR code holds the tunnel's private key. Anyone who has it can use the tunnel, as long
as they can reach the endpoint, and through it everything the Mac can reach: the internet,
your local network and its devices, such as the router, and the Mac's own services that
listen on the network, such as file or screen sharing. Don't share screenshots of it.
MitmTroll only shows it when you ask, and hides it again when you change a setting or
close the panel.

Connections through the tunnel to the Mac's own loopback addresses (`127.0.0.1`) are
refused, so services that only listen there, such as mitmweb, stay private.

The menu shows when a device last used the tunnel, and the menu bar icon changes to
radio waves while one does. WireGuard has no connected state, so this goes by traffic: a
device with its tunnel on but idle looks like one with its tunnel off. If the tunnel is
used while all your devices have it off, someone else has the key.

If the QR code got out, click **New Keys…** below it, then scan the new QR code on your
devices. The mitmproxy certificate stays valid.

### What goes through the tunnel

Above the QR code, choose what the device sends through the tunnel:

- **All traffic:** everything. Addons see every connection. The tunnel gives the device
  no IPv6 address, so iOS doesn't use IPv6 while it's on.
- **Decrypted hosts:** only DNS lookups and the hosts that enabled addons decrypt.
  Everything else goes straight to the internet, at full speed and without going through
  the Mac, over IPv6 too where the network has it. Useful when the tunnel is slow, e.g.
  through a relay.

Scan the QR code again after switching.

Decrypted hosts reach the tunnel through DNS: for them, MitmTroll answers with a stand-in
address from `198.18.0.0/15` and sends the connection on to the real host. It answers
their IPv6 and HTTPS record lookups with no records, so that the device can't reach them
another way. This happens with both settings. With **Decrypted hosts**:

- Apps that look up addresses themselves, e.g. a browser with its own secure DNS setting,
  reach decrypted hosts directly, past MitmTroll.
- Addons see all DNS lookups, but only the connections to decrypted hosts.

## Addons

Addons are what MitmTroll is for. They're ordinary
[mitmproxy addons](https://docs.mitmproxy.org/stable/addons/overview/): Python files whose
functions mitmproxy calls for every connection, request and response. MitmTroll adds a
header that says which hosts to decrypt, and manages where addons come from and which ones
are on. The puzzle piece button in the menu opens the addons window.

### Write one

Save this as `Example.py` in the addon folder (Addons window › Show):

```python
#!name = Example
#!desc = Marks responses from the example API.
#!hostname = api.example.com

from mitmproxy import ctx, http


def load(loader):
    loader.add_option("example_tag", str, "MitmTroll", "Value of the x-seen-by header.")


def response(flow: http.HTTPFlow) -> None:
    flow.response.headers["x-seen-by"] = ctx.options.example_tag
```

MitmTroll picks it up automatically, decrypts `api.example.com` and calls `response`
for every response from it. When you edit the file, mitmproxy reloads it.

`load` defines an option, so the tag can be changed without editing the code. Options go
in `~/Library/Application Support/MitmTroll/mitmproxy/config.yaml`:

```yaml
example_tag: my-test
```

Then pause and resume the proxy. mitmproxy's own options can be set there too, except
mode, decrypted hosts and addons, which MitmTroll sets.

### The header

The `#!` lines come first, before any code or docstring:

- `#!name` and `#!desc` are shown in the addons window. Without a name, the file name is
  used.
- `#!hostname` lists the hosts to decrypt, separated by commas. `*` matches any part of a
  host name: `*.example.com` matches `api.example.com`, but not `example.com`. Add a port,
  e.g. `example.com:8443`, to decrypt only that port.

Only the hosts of enabled addons are decrypted. An addon without `#!hostname` still sees
connections and DNS lookups, but no decrypted traffic. With the split tunnel, it only sees
connections to hosts that other addons decrypt.

### Hooks

Which function you define decides when mitmproxy calls it. The most useful ones:

| Hook | Called when | Typical use |
| --- | --- | --- |
| `request(flow)` | a request arrives from the device | change it, or set `flow.response` to answer it yourself |
| `response(flow)` | the server's response arrives | change or log it before the app sees it |
| `next_layer(nextlayer)` | a connection starts, before decryption | block or route whole connections |
| `load(loader)`, `running()` | the addon is loaded, the proxy is up | set up state and options |

HTTP hooks only run for decrypted hosts. Hooks can be plain functions, as above, or
methods of a class listed in `addons = [...]`. See mitmproxy's
[event hooks](https://docs.mitmproxy.org/stable/api/events.html) for all of them.

### Where addons come from

MitmTroll loads `.py` files from:

- **Built-in addons** in [Support/Addons](Support/Addons), which double as examples.
- **The addon folder**, by default `~/Library/Application Support/MitmTroll/Addons`, and
  its subfolders, one level deep. You can point it at a clone of your own addon
  repository.
- **GitHub repositories**, e.g. `https://github.com/owner/repo` or
  `…/tree/main/addons` for one folder. Each is synced into a subfolder of the addon
  folder named `owner-repo`, which is overwritten on every sync. They sync at startup and
  when you click sync. Private repositories need a fine-grained token with read-only
  access to "Contents". It's kept in your keychain. After every update macOS asks whether
  MitmTroll may use it: choose "Always Allow".

Addons from a repository are someone else's code. New ones, whether from adding the
repository or from a later sync, start switched off: read them, then switch them on.
Changes to addons that are on take effect with every sync, though. So rather than a
branch, link to a tag, e.g. `…/tree/v1.0`, and switch to a newer tag once you've read it.

Files and subfolders starting with `_` are skipped, so helper modules can sit next to the
addons that import them.

### Built-in: Block QUIC

[Block QUIC](Support/Addons/BlockQUIC.py) makes apps fall back from HTTP/3 to TCP for
decrypted hosts, which mitmproxy handles more reliably. It's on by default. Switch it off
to see an app's HTTP/3 traffic. Its source is a commented example of the connection hooks.

### Good to know

- Addons can only use Python's standard library and mitmproxy.
- Anything they log with `logging` shows up in the live log and in
  `~/Library/Logs/MitmTroll/mitmdump.log`.

## Tools

The `…` button in the menu opens:

- **mitmweb**, mitmproxy's web interface, on `127.0.0.1:8081` with a token. MitmTroll
  switches back to mitmdump once no browser tab has had it open for five minutes.
- **Live Log**, mitmproxy's output as it happens, without the WireGuard private key
  and mitmweb's token.
- **Update**, which checks GitHub for a newer version and, if you want, has Homebrew
  build and install it, then restarts MitmTroll. Homebrew's output is in
  `$TMPDIR/mitmtroll-update.log`. Only for Homebrew installs. MitmTroll also checks by
  itself once a day, and a red dot on `…` and on this button shows when there's an
  update. That check asks GitHub, which sees your IP address, as with any download.
- **Uninstall**, which removes everything MitmTroll created except a custom addon folder.
  Remove the tunnel and the certificate on your iOS device yourself.

## Files

| Path | Contents |
| --- | --- |
| `~/Library/Application Support/MitmTroll/mitmproxy` | mitmproxy's CA and WireGuard keys, the split tunnel's stand-in addresses, and when the tunnel was last used |
| `~/Library/Application Support/MitmTroll/runtime` | the unpacked mitmproxy release |
| `~/Library/Application Support/MitmTroll/Addons` | the default addon folder, including synced repositories |
| `~/Library/Application Support/MitmTroll/addons.json` | addon settings |
| `~/Library/Preferences/io.github.hankvananhalt.mitmtroll.plist` | tunnel and endpoint settings |
| login keychain, item "MitmTroll GitHub token" | the GitHub token |
| `~/Library/Logs/MitmTroll/mitmdump.log` | mitmproxy's output, rotated at 5 MB |
| `$(brew --prefix)/var/log/mitmtroll.log` | MitmTroll's own output as a service |

## Development

```sh
swift run                  # uses MITMTROLL_MITMDUMP, or the mitmproxy a bundled build unpacked
scripts/bundle.sh          # builds build/MitmTroll.app with the pinned mitmproxy release
scripts/brew-local.sh      # installs the working tree through the real formula
scripts/brew-local.sh --remove
scripts/release.sh 0.2.0   # tags main and points the formula at the new version
```

After `brew-local.sh`, start the service with
`brew services start local/mitmtroll/mitmtroll`.

`swift run` has no mitmproxy of its own. It uses the one in `MITMTROLL_MITMDUMP`, or else
the release that a bundled build unpacks into Application Support on its first launch. On
a new Mac, run `scripts/bundle.sh` and open `build/MitmTroll.app` once, then quit it:
both use UDP port 51820, so only one can run at a time.

- **The formula must build with the Command Line Tools alone.** Their SDK lacks SwiftUI's
  macro plugin, so don't use `@State`, `@Entry` or `#Preview`. Use `@Observable` models or
  `@StateObject` instead. Check with
  `DEVELOPER_DIR=/Library/Developer/CommandLineTools swift build`.
- **mitmproxy is unpacked on first launch, not during the install**
  ([MitmproxyRuntime.swift](Sources/MitmTroll/MitmproxyRuntime.swift)), because Homebrew
  re-signs every binary in a keg, which would break mitmproxy's notarization.
- **MitmTroll's own addons** are in [Support/Internal](Support/Internal): the split
  tunnel, the loopback block and the activity record. They always load, after all other
  addons, and aren't listed in the addons window, because switching them off would
  silently break the tunnel.
- **To update mitmproxy**, change the version and checksums in both
  [scripts/mitmproxy-archive.sh](scripts/mitmproxy-archive.sh) and
  [Formula/mitmtroll.rb](Formula/mitmtroll.rb). `check-mitmproxy-pin.sh` compares them,
  and `release.sh` refuses to release while they differ.
- **Releases** are tags like `v0.1.0`. `release.sh` tags `main`, then commits the tag's
  archive and checksum to the formula. Write the release notes on GitHub afterwards.

### Tests

```sh
scripts/unit-tests.sh          # with the Command Line Tools, like Homebrew
scripts/test-addons.sh         # MitmTroll's own addons against the pinned mitmproxy
scripts/check-mitmproxy-pin.sh # the scripts and the formula pin the same mitmproxy
```

The unit tests cover what decides what gets decrypted and loaded: addon headers, host
patterns, repository links and the switches of new addons, plus endpoints and update
checks. `test-addons.sh` runs mitmdump with the split tunnel, the loopback block and the
activity record, and checks its DNS answers and connections. It needs `dig`, `curl` and
internet access.

GitHub Actions runs all three, with the Command Line Tools, on every push to `main`
([.github/workflows/ci.yml](.github/workflows/ci.yml)). Locally, use `unit-tests.sh`
rather than a plain `swift test`, which with the Command Line Tools can fail to find Swift
Testing's macros ("plugin for module 'TestingMacros' not found"). That comes from Swift's
shared module cache, which other builds use too, e.g. an editor's with Xcode's toolchain.
The script uses a cache of its own.

See [CONTRIBUTING.md](CONTRIBUTING.md) for issues and pull requests.

## Ideas

- **Raspberry Pi as host:** a headless Linux service with a small web interface for the QR
  code, addons and log.

## Use responsibly

Use MitmTroll only on devices you own and for traffic you are allowed to intercept, and
keep to the laws that apply to you and the terms of the services involved. Addons
run with your user's rights and see everything MitmTroll decrypts, so only add addons you
trust and have read.

## License

MIT, see [LICENSE](LICENSE). MitmTroll downloads the official, unmodified
[mitmproxy](https://github.com/mitmproxy/mitmproxy) release (also MIT) and runs it as a
separate program. Please report MitmTroll's problems here, not to the mitmproxy project.
