# FAQ

**Why macOS, and why iPhone and iPad?**
The host holds the certificate's private key and everything decrypted, so it should be a
machine you control, at home rather than in a data center. On a Mac, they stay in your
user's Library, which other accounts can't open, and MitmTroll keeps the GitHub token in
the keychain. iOS and iPadOS trust mitmproxy's certificate in every app
that doesn't pin its own; Android only in the few apps that opt in. A headless Linux
version, e.g. for a Raspberry Pi, is an [idea](../README.md#ideas). Windows and Android
can't be tested here; to try them, [fork it](../CONTRIBUTING.md#forks).

**Do updates need the tunnel set up again?**
No. Keys, certificate and settings live in `~/Library/Application Support/MitmTroll`,
which updates don't touch.

**When do I need to scan a new QR code?**
After **New Keys…**, after changing **Tunnel** or **Endpoint** (or edit `AllowedIPs` and
`Endpoint` in the WireGuard app), and after uninstalling, which also removes the
certificate.

**Can several devices connect at once?**
No. They share one key and tunnel address, so they take the tunnel from each other.

**How do I start MitmTroll again after quitting it?**
`brew services restart mitmtroll`. `start` fails with "Bootstrap failed: 5", as the
service is still loaded.

**With "Decrypted hosts", test-ipv6.com shows IPv6. A leak?**
No. Only DNS and decrypted hosts go through the tunnel, the rest uses the network as is.
Decrypted hosts get no IPv6 addresses, so they can't be reached that way.

**An app isn't filtered with "Decrypted hosts".**
Restart it: open connections still go to the real address. Apps with their own DNS (e.g.
a browser's secure DNS) bypass the tunnel. Or it uses a host no `#!hostname` lists; see
the Live Log.

**Why is it slow through a relay?**
mitmproxy allows 64 KB in flight per TCP connection, and a relay lengthens round trips.
Use **Decrypted hosts**, see [Speed](away-from-home.md#speed).

**The menu shows tunnel use, but my devices have it off.**
Check for forgotten devices and On-Demand. Otherwise someone else has the key: **New
Keys…** below the QR code.

**What can someone with my QR code do?**
Use the tunnel: the internet, your local network, and the Mac's services that listen on
it (file or screen sharing), but not those on `127.0.0.1`. **Local network** › **Blocked**
in the settings leaves them the internet only. They can't read your own devices' traffic.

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
