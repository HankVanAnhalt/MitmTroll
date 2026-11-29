# MitmTroll

A menu bar app for macOS that runs [mitmproxy](https://mitmproxy.org) as a WireGuard
endpoint for iPhone and iPad. iOS lets you trust mitmproxy's certificate for all apps, so
their HTTPS traffic can be decrypted (apps that pin their certificates still refuse it).
Other WireGuard clients can connect too, but Android, for example, only trusts such
certificates in apps that opt in, so most app traffic stays encrypted there.

> MitmTroll is an independent project. It is not affiliated with, endorsed by or
> supported by the mitmproxy project or its developers.

## Features

- **WireGuard endpoint in the menu bar.** Start and pause the proxy with one click, and
  connect an iPhone or iPad by scanning a QR code or copying the tunnel config.
- **Selective decryption.** Only the hosts your enabled addons ask for are decrypted.
  Everything else passes through untouched, so apps that pin their certificates keep
  working.
- **Addons from three sources:** built-in ones, a local folder that is watched for
  changes, and GitHub repositories, including private ones with a token in the keychain.
  Each addon has its own switch. See [Addons](#addons).
- **Block QUIC**, a built-in addon that makes apps fall back from HTTP/3 to TCP for
  decrypted hosts, which mitmproxy handles more reliably.
- **mitmweb on demand.** Switch to mitmproxy's web interface to inspect flows. MitmTroll
  switches back to mitmdump by itself once mitmweb has been closed for five minutes.
- **Live log** of mitmproxy's and the addons' output, also written to a rotating log file.
- **Built for a Mac that stays on**, such as a Mac mini:
  - mitmdump is restarted when it exits unexpectedly.
  - When installed as a Homebrew service, MitmTroll starts at login and launchd restarts
    it after a crash.
  - The Mac is kept from sleeping while the proxy is enabled. The display can still
    sleep, and the screen can be locked.
- **Installed from source with Homebrew.** No Apple Developer ID and no Xcode needed, and
  mitmproxy is the official notarized release, pinned by version and checksum.
- **Complete uninstall** from the menu, which removes everything MitmTroll created.

## Install

MitmTroll is installed from source through its own Homebrew tap. This needs only the
Command Line Tools, not Xcode:

```sh
brew tap hankvananhalt/mitmtroll https://github.com/HankVanAnhalt/MitmTroll
brew install --HEAD mitmtroll
brew services start mitmtroll
```

Update with `brew upgrade --fetch-HEAD mitmtroll`, then `brew services restart mitmtroll`.

Building locally avoids Gatekeeper's quarantine, so no Apple Developer ID is needed.
mitmproxy itself is the official notarized release, pinned by version and checksum in
[Formula/mitmtroll.rb](Formula/mitmtroll.rb).

## Connect an iPhone

1. Make sure the Mac's firewall allows incoming connections for `mitmdump` (UDP port 51820).
2. Click the MitmTroll menu bar icon, then the QR code button.
3. In the WireGuard app, add a tunnel from the QR code and turn it on.
4. In Safari, open <http://mitm.it> and install the profile for iOS. Then enable it under
   Settings › General › VPN & Device Management, and turn on full trust under
   Settings › General › About › Certificate Trust Settings.

The tunnel's endpoint is the Mac's LAN address, so the iPhone has to be on the same network
(or you forward UDP port 51820 to the Mac).

## Addons

[mitmproxy addons](https://docs.mitmproxy.org/stable/addons/overview/) are Python files
that inspect and change traffic. MitmTroll loads every `.py` file from its sources. The
puzzle piece button in the menu opens the addons window, which lists them with a switch each.

Sources:

- **Built-in addons** that ship with the app, from [Support/Addons](Support/Addons). They
  double as examples for writing your own.
- **The addon folder**, by default `~/Library/Application Support/MitmTroll/Addons`. You can
  point it at another folder, e.g. a clone of your addon repository. MitmTroll notices new,
  removed and changed files within two seconds, and mitmproxy reloads a changed addon by
  itself. When you switch folders, MitmTroll offers to move everything along. If you don't,
  it stops using the old folder but deletes nothing: everything stays there, and synced
  repositories are no longer updated until you add them again.
- **GitHub repositories**, e.g. `https://github.com/owner/repo`, or
  `https://github.com/owner/repo/tree/main/addons` for one folder. They are synced into
  Application Support when MitmTroll starts and when you click sync. For private
  repositories, save a fine-grained token with read-only access to "Contents". It's kept
  in your login keychain. Because MitmTroll is built locally and signed ad hoc, macOS asks
  once after every update whether MitmTroll may use it; choose "Always Allow".

Only top-level files count. Files whose name starts with `_` are skipped, so helper modules
can sit next to the addons that import them.

### The header

Each addon declares which hosts it needs to see decrypted:

```python
#!name = Example
#!desc = Rewrites the example API.
#!hostname = api.example.com, *.cdn.example.com
```

The `#!` lines have to come first in the file. MitmTroll passes the hosts of all enabled
addons to mitmproxy as `allow_hosts`, so only those hosts are decrypted. Everything else
passes through untouched, and apps that refuse foreign certificates keep working. An addon
without `#!hostname` sees connections and DNS lookups, but no decrypted traffic of its own.

### Built-in: Block QUIC

Apps try HTTP/3 over QUIC first and fall back to HTTP/2 over TCP.
[Block QUIC](Support/Addons/BlockQUIC.py) drops QUIC to every decrypted host, so these
apps use TCP, which mitmproxy handles more reliably. QUIC to all other hosts passes
through. It's on by default. Switch it off to look at an app's HTTP/3 traffic itself.

It's also a commented example of an addon that works on connections (`next_layer`,
`udp_start`) rather than on HTTP requests.

### Notes

- What addons log goes to `~/Library/Logs/MitmTroll/mitmdump.log`.
- Addon options can be set in `~/Library/Application Support/MitmTroll/mitmproxy/config.yaml`.
  They take effect when the proxy restarts.
- The bundled mitmproxy is a self-contained build, so addons can only use Python's standard
  library and mitmproxy itself.

## More tools

The `…` button in the menu opens a row of tools:

- **mitmweb** switches the proxy from mitmdump to
  [mitmweb](https://docs.mitmproxy.org/stable/tools-mitmweb/) and opens it in the browser.
  Addons, decrypted hosts and keys stay the same, and the WireGuard tunnel reconnects by
  itself. mitmweb keeps every flow in memory, so MitmTroll switches back to mitmdump once
  no browser tab has had mitmweb open for five minutes, and whenever MitmTroll restarts.
  mitmweb only listens on the Mac itself (127.0.0.1:8081) and asks for a token, which
  MitmTroll passes along.
- **Live Log** shows mitmproxy's output as it happens, including what addons log. The same
  output goes to `~/Library/Logs/MitmTroll/mitmdump.log`, with the WireGuard private key
  left out.
- **GitHub** opens this repository.
- **Uninstall** removes MitmTroll and everything it created, after asking: the Homebrew
  service, formula, tap and cached downloads, the keys and certificate, the bundled
  mitmproxy, settings, synced repositories, logs and the GitHub token. A custom addon folder
  is kept. Remove the WireGuard tunnel and the certificate on your devices yourself.

## Files

| Path | Contents |
| --- | --- |
| `~/Library/Application Support/MitmTroll/mitmproxy` | mitmproxy's CA and WireGuard keys |
| `~/Library/Application Support/MitmTroll/runtime` | the unpacked mitmproxy release |
| `~/Library/Application Support/MitmTroll/Addons` | the default addon folder |
| `~/Library/Application Support/MitmTroll/addons.json` | addon settings: folder, repositories, switches |
| `~/Library/Application Support/MitmTroll/github` | repositories synced from GitHub |
| login keychain, item "MitmTroll GitHub token" | the GitHub token |
| `~/Library/Logs/MitmTroll/mitmdump.log` | mitmproxy's output, rotated at 5 MB into `mitmdump.log.1` |
| `$(brew --prefix)/var/log/mitmtroll.log` | MitmTroll's own output when run as a service |

## Development

```sh
swift run                  # uses MITMTROLL_MITMDUMP, or the mitmproxy a bundled build unpacked
scripts/bundle.sh          # builds build/MitmTroll.app with the pinned mitmproxy release
scripts/brew-local.sh      # installs this working tree through the Homebrew formula
scripts/brew-local.sh --remove
```

`brew-local.sh` runs the real formula from a local tap, with the source taken from the
working tree instead of GitHub. Use it to test packaging changes, or to install on a Mac
without access to the repository. Start the service with
`brew services start local/mitmtroll/mitmtroll`. Running the script again reinstalls and
restarts the service if it's running.

How mitmproxy is shipped: [scripts/bundle.sh](scripts/bundle.sh) puts the official release
archive into the app unchanged, and the app unpacks it on first launch
([MitmproxyRuntime.swift](Sources/MitmTroll/MitmproxyRuntime.swift)). Homebrew rewrites and
re-signs every Mach-O file in a keg after installing it. If mitmproxy were unpacked during the
install, that would break its notarized signature.

The formula has to build with the Command Line Tools alone, and their SDK lacks the plugin for
SwiftUI's macros. So don't use `@State`, `@Entry` or `#Preview`. Use `@Observable` models or
`@StateObject` instead. To check that a change still builds there, run:

```sh
DEVELOPER_DIR=/Library/Developer/CommandLineTools swift build
```

When updating mitmproxy, change the version and checksums in both
[scripts/bundle.sh](scripts/bundle.sh) and [Formula/mitmtroll.rb](Formula/mitmtroll.rb).

## To be planned

- **Raspberry Pi as host.** A small, always-on Linux box would make a good tunnel endpoint.
  mitmproxy runs there, but MitmTroll as it is doesn't: it would need a headless service
  (systemd) with a small web interface for the QR code, addons and log, built on the same
  ideas (addon folder, `#!hostname`, Block QUIC, inspector).

## Use responsibly

MitmTroll decrypts and changes network traffic. Use it only on devices you own and for
traffic you are allowed to intercept, and keep to the laws that apply to you and the terms
of the services involved.

Addons are Python code that runs with your user's rights and sees everything MitmTroll
decrypts. Only add addons from sources you trust, and read them before you do.

## License

MIT, see [LICENSE](LICENSE).

MitmTroll is an independent project and is not affiliated with, endorsed by or supported
by the mitmproxy project or its developers. It downloads the official, unmodified
[mitmproxy](https://github.com/mitmproxy/mitmproxy) release, which is MIT-licensed as well,
and runs it as a separate program. Please report problems with MitmTroll here, not to the
mitmproxy project. "mitmproxy" is used only to name the software MitmTroll runs.
