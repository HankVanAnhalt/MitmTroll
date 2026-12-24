# FAQ

**Why macOS, and why iPhone and iPad?**
The host holds the certificate's private key and everything decrypted, so it should be a
machine you control, at home rather than in a data center. On a Mac, they stay in your
user's Library, which other accounts can't open, and MitmTroll keeps the GitHub token in
the keychain. iOS and iPadOS trust mitmproxy's certificate in every app
that doesn't pin its own; Android only in the few apps that opt in. A headless Linux
version, e.g. for a Raspberry Pi, is an [idea](../README.md#ideas). Windows and Android
can't be tested here; to try them, [fork it](../CONTRIBUTING.md#forks).

**When do I need to scan a new QR code?**
After **New Keys…**, after changing **Tunnel** or **Endpoint** (or edit `AllowedIPs` and
`Endpoint` in the WireGuard app), and after uninstalling, which also removes the
certificate.

**How do I start MitmTroll again after quitting it?**
`brew services restart mitmtroll`. `start` fails with "Bootstrap failed: 5", as the
service is still loaded.

**With "Decrypted hosts", test-ipv6.com shows IPv6. A leak?**
No. Only DNS and decrypted hosts go through the tunnel, the rest uses the network as is.
Decrypted hosts get no IPv6 addresses, so they can't be reached that way.

**An app isn't filtered with "Decrypted hosts".**
Close it in the app switcher and open it again: open connections still go to the real
address. Apps with their own DNS (e.g. a browser's secure DNS) bypass the tunnel. Or it
uses a host no `#!hostname` lists; see the Live Log.

**On Wi-Fi, an app is filtered for a while, then not.**
iOS's [Connectivity Assist](https://support.apple.com/127686) (formerly Wi-Fi Assist) lets
apps use mobile data when the Wi-Fi connection is poor. Those connections bypass the tunnel:
they use the mobile network's DNS, often over IPv6, and the Live Log shows nothing of them.
A short Wi-Fi drop can set this off, and so, it seems, can QUIC being blocked for decrypted
hosts. The app then stays on mobile data until it is closed. Turn Connectivity Assist off,
for all networks or just the one at home, then close the app in the app switcher and open
it again.

**How do I see what an app sends past the tunnel?**
Connect the iPhone or iPad to a Mac with a cable. In Terminal, run `xcrun devicectl list
devices` to get its UDID, then `rvictl -s <UDID>` (comes with Xcode) and
`sudo tcpdump -i rvi0 -k -P -w capture.pcapng`. This records all of the device's traffic,
with the name of the app that sent it: `en0` is Wi-Fi, `pdp_ip0` mobile data, `utun…` the
tunnel. Stop with Ctrl-C, read the capture with `tcpdump -r capture.pcapng -k -nn`, and
remove the interface with `rvictl -x <UDID>`.

**Why is it slow through a relay?**
See [Speed](away-from-home.md#speed).

**With "Local network" blocked, AirPlay or the printer stops working at home.**
With **All traffic**, connections to the local network go through the tunnel too, and are
refused; the Live Log names each address once. Use **Decrypted hosts**, or set it to
**Reachable**. Screen sharing or SSH through a relay's own peer
([Reach the Mac itself](away-from-home.md#reach-the-mac-itself)) bypasses the tunnel and
keeps working.

**Can the relay server read my traffic?**
No, it only passes on encrypted WireGuard packets. But it's a peer of the Mac's own
tunnel, so whoever takes it over reaches the Mac's services through it, such as SSH or
screen sharing. Keep those behind keys or strong passwords.

**How should the Mac's firewall be set?**
On, but without "Block all incoming connections": devices connect to `mitmdump` on UDP
51820, and to `mitmweb` instead while it's open. With "Automatically allow downloaded
signed software" on, both stay allowed after mitmproxy updates; otherwise allow
`mitmproxy.app` (or both tools) under System Settings › Network › Firewall › Options.
Stealth mode is fine, but then the Mac doesn't answer ping.

**Why not run mitmproxy on the relay server instead?**
You can, as plain mitmproxy: MitmTroll is a Mac app. It suits you if no Mac runs at home
all the time, and it spares the home connection. In return, the server holds the
certificate's private key, which all your devices trust, and sees everything decrypted.
Your traffic also leaves from a data center address, which many services treat with
suspicion.

**Why not Tailscale instead of the WireGuard tunnel?**
Tailscale gets through NAT without a relay and gives each device its own key. But an
iPhone runs one VPN at a time, so mitmproxy would have to take the traffic from a Tailscale
exit node instead of being the tunnel's end itself: in transparent mode, with packet
filter rules that need root, and with all traffic rather than only the decrypted hosts.
If the internet can't reach the Mac, see
[Use MitmTroll away from home](away-from-home.md#can-the-internet-reach-your-mac).

**Surge, ClashX or Stash runs on the Mac too.**
In fake-IP mode, they hand out addresses from `198.18.0.0/15`, like MitmTroll's stand-ins
for decrypted hosts, and connections to them fail. Give them another range.

**An update failed.**
MitmTroll keeps running. Homebrew's output is in `$TMPDIR/mitmtroll-update.log`. If the
build failed, check the Command Line Tools: `xcode-select --install`.

**Who are you even?**
A computer scientist (M.Sc.) who seeks hands-on experience in networking. I'm building
MitmTroll in my spare time with an AI coding assistant. I review every change and run it
on my own devices daily, but expect rough edges: report them, or
[fork your own version](../CONTRIBUTING.md#forks). Thanks!
