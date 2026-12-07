# MitmTroll

[![CI](https://img.shields.io/github/actions/workflow/status/HankVanAnhalt/MitmTroll/ci.yml?branch=main&label=CI&style=flat-square)](https://github.com/HankVanAnhalt/MitmTroll/actions/workflows/ci.yml)
[![CodeQL](https://img.shields.io/github/actions/workflow/status/HankVanAnhalt/MitmTroll/github-code-scanning%2Fcodeql?branch=main&label=CodeQL&style=flat-square)](https://github.com/HankVanAnhalt/MitmTroll/actions/workflows/github-code-scanning/codeql)
[![Release](https://img.shields.io/github/v/release/HankVanAnhalt/MitmTroll?style=flat-square)](https://github.com/HankVanAnhalt/MitmTroll/releases/latest)
[![License](https://img.shields.io/github/license/HankVanAnhalt/MitmTroll?style=flat-square)](LICENSE)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-blue?style=flat-square)
![Client: iOS and iPadOS](https://img.shields.io/badge/client-iOS%20%7C%20iPadOS-blue?style=flat-square)

**Troll your iPhone's traffic!**
A macOS menu bar app that runs [mitmproxy](https://mitmproxy.org) as a WireGuard endpoint
for iPhone and iPad, so that your own Python addons can inspect and change their apps'
HTTPS traffic. iOS trusts mitmproxy's certificate in all apps that don't pin theirs.
Other WireGuard clients work too, but Android, for example, only trusts it in apps that
opt in.

![MitmTroll's addons window and menu](docs/screenshot.png)

> [!CAUTION]
> MitmTroll is early and changes a lot. Always use the latest release: fixes, including
> security fixes, only go into new releases. Update from the gear in the menu.

> [!NOTE]
> MitmTroll is an independent project, not affiliated with, endorsed by or supported by the
> mitmproxy project.

## Features

- **Python addons**, from a local folder or GitHub repositories, each switched on and off
  separately and reloaded on every edit. See [Addons](#addons).
- **Selective decryption:** only the hosts that addons name are decrypted.
- **Split tunnel:** optionally, only DNS and decrypted hosts go through the tunnel. See
  [What goes through the tunnel](#what-goes-through-the-tunnel).
- **QR code** for connecting, **mitmweb** on demand, a searchable **live log**, the
  tunnel's **traffic** in the menu.
- **Runs unattended**, e.g. on a Mac mini: restarts mitmproxy after crashes, starts at
  login, keeps the Mac awake.
- **No root, no account:** mitmproxy's WireGuard mode runs as your user, without
  system extensions, packet filter rules or a third-party service.
- **Homebrew install from source**, no Xcode or Developer ID. Updates and a complete
  uninstall from the settings.

Docs: [Use MitmTroll away from home](docs/away-from-home.md), [FAQ](docs/faq.md).

## Install

Needs macOS 14 or later on Apple silicon or Intel, the Command Line Tools and Homebrew.
Tested on a Mac mini M1 and a MacBook Air M4 with macOS 27, and an iPhone 17 with iOS 27.

```sh
brew tap hankvananhalt/mitmtroll https://github.com/HankVanAnhalt/MitmTroll
brew trust --formula hankvananhalt/mitmtroll/mitmtroll   # Homebrew requires trusting other taps
brew install mitmtroll
brew services start mitmtroll
```

Update in the settings (the gear in the menu), or
`brew upgrade mitmtroll && brew services restart mitmtroll`. Install with `--HEAD` to
follow `main`. Updates keep keys, certificate and settings.

mitmproxy is the official notarized release, pinned by version and checksum in
[Formula/mitmtroll.rb](Formula/mitmtroll.rb).

## Connect an iPhone or iPad

1. Allow incoming connections for `mitmdump` in the Mac's firewall (UDP 51820).
2. In the menu, click the QR code button, choose the tunnel and endpoint, then
   **Show QR Code**.
3. Add a tunnel from it in the WireGuard app.
4. Open <http://mitm.it> in Safari, install the profile, enable it under Settings ›
   General › VPN & Device Management, and turn on full trust under Settings › General ›
   About › Certificate Trust Settings. Only needed once.

Leave **Endpoint** empty for the Mac's local address. From outside its network, enter a
forwarded or relayed public address instead, see
[Use MitmTroll away from home](docs/away-from-home.md).

All devices share one tunnel configuration, so only one can be connected at a time.

### Recommended settings

The defaults suit most people:

- **Tunnel: Decrypted hosts.** Only what your addons need goes through the Mac; everything
  else stays as fast as without MitmTroll.
- **Local network: Blocked**, in the settings. Devices in the tunnel reach the internet
  only. With Decrypted hosts, your printer, TV and NAS keep working anyway.
- **Endpoint: empty** at home. For use on the go, see
  [Use MitmTroll away from home](docs/away-from-home.md).
- **Block QUIC: on.**
- **Update** when the gear in the menu shows a red dot.
- Lost a device, or shown the QR code to someone? **New Keys…** below the QR code.

### Keep the QR code private

It holds the tunnel's private key. Whoever has it can use the tunnel and reach what the
Mac reaches: the internet, the local network, and the Mac's services that listen on it, but
not read your own devices' traffic. Connections to the Mac's loopback addresses
(`127.0.0.1`) are refused. Unless **Local network** is set to **Reachable** in the
settings, so are private, link-local and multicast addresses: devices reach the internet
only, as in a guest network. MitmTroll only shows the QR code on request.

The status line in the menu shows when a device last used the tunnel, and the menu bar
icon changes while one does. If that happens while all your devices have the tunnel off,
and none is forgotten or uses On-Demand, someone else has the key: click **New Keys…**
below the QR code.

### What goes through the tunnel

- **Decrypted hosts** (the default): only DNS and the hosts that enabled addons decrypt.
  The rest goes straight to the internet.
- **All traffic:** everything over IPv4, e.g. so that addons see every connection. The
  tunnel gives the device no IPv6 address, so iOS normally doesn't use IPv6; an app that
  connects to an IPv6 address directly may go around the tunnel on a network with IPv6.

For decrypted hosts, MitmTroll answers DNS with stand-in addresses from `198.18.0.0/15`,
connects them to the real host, and answers their AAAA and HTTPS records with nothing.
With **Decrypted hosts**, apps with their own DNS (e.g. a browser's secure DNS) bypass
this, and addons only see connections to decrypted hosts. Scan the QR code again after
switching.

## Addons

Addons are ordinary [mitmproxy addons](https://docs.mitmproxy.org/stable/addons/overview/)
with a header that says which hosts to decrypt. The puzzle piece in the menu opens the
addons window.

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

Saved in the addon folder (Addons window › Show) and switched on there, it decrypts
`api.example.com` and marks its responses. mitmproxy reloads it on every edit. Options like `example_tag` are
set with the slider button next to the addon while it's switched on; applying restarts
mitmproxy. mitmproxy's own options, except mode, decrypted hosts and addons, go in
`~/Library/Application Support/MitmTroll/mitmproxy/config.yaml` and apply after pausing
and resuming.

### The header

The `#!` lines come first, before any code or docstring:

- `#!name`, `#!desc`: shown in the addons window. The file name if there's no name.
- `#!hostname`: hosts to decrypt, separated by commas. `*.example.com` matches
  `api.example.com` but not `example.com`. `example.com:8443` decrypts only that port.
  Several `#!hostname` lines add up.
- `#!files`: the folder in `mitmproxy/` where the addon saves files, as a plain name like
  `watch`. The slider button next to the addon shows and deletes them, also while it's off.

Only enabled addons' hosts are decrypted. An addon without `#!hostname` sees connections
and DNS lookups but decrypts nothing itself.

### Hooks

| Hook | Called when | Typical use |
| --- | --- | --- |
| `request(flow)` | a request arrives from the device | change it, or set `flow.response` to answer it |
| `response(flow)` | the server's response arrives | change or log it |
| `next_layer(nextlayer)` | a connection starts, before decryption | block or route whole connections |
| `load(loader)`, `running()` | the addon is loaded, the proxy is up | set up state and options |

HTTP hooks only run for decrypted hosts. Match hosts with `flow.request.pretty_host`: in
the tunnel, `flow.request.host` and `flow.server_conn.address` hold the server's IP
address. Hooks can be functions or methods of a class in `addons = [...]`. See mitmproxy's
[event hooks](https://docs.mitmproxy.org/stable/api/events.html).

### Where addons come from

- **Built-in**, in [Support/Addons](Support/Addons), e.g.
  [Block QUIC](Support/Addons/BlockQUIC.py), which makes apps fall back from HTTP/3 to
  TCP for decrypted hosts.
- **The addon folder**, `~/Library/Application Support/MitmTroll/Addons` by default, and
  its subfolders, one level deep.
- **GitHub repositories**, e.g. `https://github.com/owner/repo` or `…/tree/v1.0/addons`,
  synced at startup into `owner-repo` in the addon folder, which each sync overwrites.
  Private ones need a fine-grained token with read-only "Contents", kept in the keychain.

New addons start switched off, so that nothing runs before you've switched it on; the
built-in ones start switched on. From repositories, link to a tag rather than a branch, so
that changes only arrive when you move to a newer tag.
Files and folders starting with `_` are skipped, e.g. for helper modules. Addons can only
use the standard library and mitmproxy, and what they log shows up in the live log.

## Tools

Next to the addons, the menu opens:

- **Live Log**, without the WireGuard private key and mitmweb's token.
- **Settings** (the gear), for what the proxy allows, e.g. whether devices reach the local
  network. Unlike the settings next to the QR code, they need no new scan. Also:
  - **mitmweb** on `127.0.0.1:8081` with a token. Switches back to mitmdump once no tab
    has had it open for five minutes.
  - **Update**, for Homebrew installs: checks GitHub, has Homebrew build the new version
    and restarts MitmTroll. A red dot on the gear shows an update from the daily check,
    which tells GitHub your IP address. Output in `$TMPDIR/mitmtroll-update.log`.
  - **Quit**, and **Uninstall**, which removes everything except a custom addon folder.
    Remove the tunnel and certificate on your devices yourself.

## Files

| Path | Contents |
| --- | --- |
| `~/Library/Application Support/MitmTroll/mitmproxy` | mitmproxy's CA and WireGuard keys, the split tunnel's stand-in addresses, last tunnel use |
| `~/Library/Application Support/MitmTroll/runtime` | the unpacked mitmproxy release |
| `~/Library/Application Support/MitmTroll/Addons` | the default addon folder, with synced repositories |
| `~/Library/Application Support/MitmTroll/addons.json` | addon settings |
| `~/Library/Preferences/io.github.hankvananhalt.mitmtroll.plist` | tunnel and endpoint settings |
| login keychain, "MitmTroll GitHub token" | the GitHub token |
| `~/Library/Logs/MitmTroll/mitmdump.log` | mitmproxy's output, rotated at 5 MB |
| `$(brew --prefix)/var/log/mitmtroll.log` | MitmTroll's own output as a service |

## Development

```sh
swift run                  # with MITMTROLL_MITMDUMP, or the mitmproxy a bundled build unpacked
scripts/bundle.sh          # builds build/MitmTroll.app with the pinned mitmproxy release
scripts/brew-local.sh      # installs the working tree through the real formula
scripts/brew-local.sh --remove
scripts/release.sh 0.2.0   # tags main and points the formula at the new version
```

- **The formula builds with the Command Line Tools alone**, whose SDK lacks SwiftUI's
  macro plugin: no `@State`, `@Entry` or `#Preview`; use `@Observable` or `@StateObject`.
- **`swift run` brings no mitmproxy.** On a new Mac, open a bundled build once, then quit
  it: both use UDP 51820.
- **mitmproxy is unpacked on first launch**
  ([MitmproxyRuntime.swift](Sources/MitmTroll/MitmproxyRuntime.swift)), as Homebrew would
  re-sign it during the install and break its notarization.
- **MitmTroll's own addons** in [Support/Internal](Support/Internal) (split tunnel,
  local block, activity, system DNS, addon options) always load, last, and aren't
  listed in the addons window. `ListAddonOptions.py` there never loads into the proxy:
  MitmTroll runs it on its own to read the enabled addons' options.
- **To update mitmproxy**, change its URLs and checksums in the formula.
- **Releases**: `scripts/release.sh 0.1.0` tags `v0.1.0`, points the formula at the tag and
  pushes both. The next `brew upgrade` installs it, so the script refuses commits that
  haven't passed CI. Write the release notes on GitHub afterwards.

### Tests

```sh
scripts/unit-tests.sh   # with the Command Line Tools, like Homebrew
scripts/test-addons.sh  # MitmTroll's own and built-in addons against mitmdump; needs dig, curl, internet
```

CI runs the same checks on every push to `main`, with plain `swift test` on its fresh
runner. Locally, use `unit-tests.sh` rather than `swift test`: with Swift's shared module
cache, the Command Line Tools can miss Swift Testing's macros.

See [CONTRIBUTING.md](CONTRIBUTING.md) for issues and pull requests.

## Ideas

- **Raspberry Pi as host:** a headless Linux service with a small web interface for the QR
  code, addons and log.
- **Several devices at once:** one WireGuard mode per device, each on its own port with its
  own keys, so each device gets its own QR code and **New Keys…**. Needs a port forward or
  relay rule per device.

## Use responsibly

Use MitmTroll only on devices you own and for traffic you're allowed to intercept, and
keep to the laws and terms that apply. Addons run with your user's rights and see
everything MitmTroll decrypts, so only add addons you trust and have read.

## License

MIT, see [LICENSE](LICENSE). MitmTroll downloads the official, unmodified
[mitmproxy](https://github.com/mitmproxy/mitmproxy) release (also MIT) and runs it as a
separate program. Please report MitmTroll's problems here, not to the mitmproxy project.
