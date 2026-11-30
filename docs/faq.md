# FAQ

## Connecting

### Do I have to set up the tunnel again after updating MitmTroll?

No. Updates keep the WireGuard keys, the mitmproxy certificate and your settings, so your
devices keep working. They're in `~/Library/Application Support/MitmTroll`, which
Homebrew leaves alone.

### When do I need to scan a new QR code?

- After **New Keys…**: the old keys no longer work.
- After changing **Tunnel** or **Endpoint** above the QR code. Instead, you can also
  change `AllowedIPs` or the endpoint in the WireGuard app by hand.
- After uninstalling MitmTroll. Then install the certificate again too.

### Do I need to install the certificate again?

Only after uninstalling MitmTroll, which removes it from the Mac. New keys, updates and
changing the tunnel's settings keep it.

### Can several devices be connected at the same time?

No. mitmproxy gives all devices the same key and tunnel address, so it can't tell them
apart: it answers wherever the last packet came from, and the devices take the tunnel
from each other. Turn the tunnel off on one device before you turn it on on another.

### Can I use MitmTroll on mobile data?

Yes, if your devices can reach the Mac over the internet. See
[Use MitmTroll away from home](away-from-home.md).

### The QR code shows my Mac's local address. Is that a secret?

No. Addresses like `192.168.1.20` only mean something inside your own network. What
matters is the private key in the QR code, see
[Keep the QR code private](../README.md#keep-the-qr-code-private).

## Split tunnel

### With "Decrypted hosts", test-ipv6.com says I have IPv6. Is something leaking?

No. With **Decrypted hosts**, only DNS and the decrypted hosts go through the tunnel.
Everything else, including test-ipv6.com, goes straight to the internet, over IPv6 where
your network has it. The decrypted hosts can't be reached over IPv6: MitmTroll answers
their IPv6 lookups with no address.

With **All traffic**, everything goes through the tunnel. It gives the device no IPv6
address, so iOS doesn't use IPv6 while it's on.

### I switched to "Decrypted hosts", and an app still isn't filtered.

- **Restart the app.** Apps keep connections open for minutes and remember addresses
  themselves. Connections from before the switch still go to the real address.
- **Its own DNS.** Apps and browsers that look up addresses themselves, e.g. with a
  "secure DNS" setting, get real addresses and bypass the tunnel. Turn that setting off,
  or use **All traffic**.
- **Another host.** The app may use a host that no addon's `#!hostname` lists. Look for
  it in the Live Log, or in mitmweb with **All traffic**.

### An addon doesn't see some connections with "Decrypted hosts".

With the split tunnel, only connections to decrypted hosts reach mitmproxy. An addon that
acts on whole connections, without decrypting them, only sees those of hosts that some
addon decrypts. DNS lookups still all go through the tunnel.

## Speed

### Why is it slow through a relay?

Every packet takes a detour, and mitmproxy's WireGuard mode allows each TCP connection
only 64 KB in flight. So a connection gets at most 64 KB per round trip, and the detour
makes round trips longer: at 50 ms that's about 10 Mbit/s, at 100 ms about 5 Mbit/s.
Use **Decrypted hosts**: then everything that isn't decrypted goes at full speed. See
[Speed: use the split tunnel](away-from-home.md#speed-use-the-split-tunnel).

## Security

### The menu says a device is using the tunnel, but all of mine have it off.

First check for a device you forgot, e.g. an iPad with the same tunnel, or one with
**On-Demand** turned on, which turns the tunnel on by itself. If there's none, someone
else has the key: click **New Keys…** below the QR code, then scan the new one on your
devices.

### What can someone with my QR code do?

Use the tunnel, if they can reach its endpoint: browse the internet through your Mac, and
reach devices on your network, such as the router, as well as the Mac's own services that
listen on the network, such as file or screen sharing. They can't reach services that only
listen on the Mac itself (`127.0.0.1`). They also can't read what your own devices send:
WireGuard gives every connection keys of its own. Make new keys if the QR code got out.

### Can the relay server read my traffic?

No. It passes on WireGuard packets that are encrypted between your device and mitmproxy
on the Mac. It only sees when and how much your device sends, and from which address.

## Updates

### How do I update?

Click the arrow behind `…` in the menu. Or run
`brew upgrade mitmtroll && brew services restart mitmtroll`, or for an install from
`main`, `brew upgrade --fetch-HEAD mitmtroll && brew services restart mitmtroll`.

### The update failed.

MitmTroll keeps running in its old version. Homebrew's output is in
`$TMPDIR/mitmtroll-update.log`, which the error message can open. If the build failed,
the Command Line Tools may be missing or outdated: `xcode-select --install`, or
Software Update.

## Addons

### A new addon from my repository is switched off.

That's on purpose. Addons from repositories are someone else's code, so new ones wait
until you've read them. Switch them on in the addons window.

### Do changes to an addon take effect right away?

Yes. mitmproxy reloads a changed file within seconds. New or removed files, and changes to
`#!hostname`, restart mitmproxy, which takes a moment.
