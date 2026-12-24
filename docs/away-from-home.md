# Use MitmTroll away from home

> Written down from the pitfalls I ran into when I set this up myself, step by step for
> anyone doing it for the first time. If you've set up a server and WireGuard before, the
> code blocks are all you need.

Devices connect to UDP 51820 on the Mac. From outside its network, they need a way in.

## Can the internet reach your Mac?

Two conditions:

1. **A public IPv4 address of your own.** Many connections share one with other customers
   (carrier-grade NAT): nearly all mobile internet at home, and cable or fiber with
   DS-Lite, which gives each customer IPv6 but shares IPv4. Some providers hand one out on
   request, or on mobile networks through another APN.
2. **Incoming connections allowed**: not blocked by the provider, forwardable by the
   router.

Both met: [forward the port](#option-1-forward-the-port). Otherwise:
[relay](#option-2-relay-through-a-small-server).

Check: if the router's WAN IPv4 differs from what <https://ifconfig.co> shows, it isn't
public. IPv6 works too if the provider lets incoming connections through; use the Mac's
address in brackets as endpoint, e.g. `[2001:db8::1]`.

## Option 1: Forward the port

Forward UDP 51820 to the Mac (with a DHCP reservation), use a DynDNS name if the address
changes, and enter it as **Endpoint**. Routers without NAT loopback can't reach the
public address from inside: keep a second tunnel with an empty endpoint for home.

## Option 2: Relay through a small server

The Mac keeps a WireGuard tunnel to a server with a public IPv4 address, which passes UDP
51820 on to it. The server only sees encrypted WireGuard packets.

```
device ──UDP 51820──▶ server ──wg0, UDP 51821──▶ Mac 10.88.0.2 ──▶ MitmTroll
```

Needs: a VPS with Debian or Ubuntu (the smallest plan does), root SSH, and the
[WireGuard app](https://apps.apple.com/app/wireguard/id1451685025) on the Mac.

**Server**, as root:

```sh
apt update && apt install -y wireguard ufw
umask 077
wg genkey | tee /etc/wireguard/server.key | wg pubkey > /etc/wireguard/server.pub
echo 'net.ipv4.ip_forward = 1' > /etc/sysctl.d/99-wireguard.conf && sysctl --system
cat /etc/wireguard/server.pub
```

**Mac**, WireGuard app › **Add Empty Tunnel…**, below the generated `PrivateKey`:

```ini
Address = 10.88.0.2/32
MTU = 1380

[Peer]
PublicKey = <server.pub>
Endpoint = <server IPv4>:51821
AllowedIPs = 10.88.0.1/32
PersistentKeepalive = 25
```

Turn on **On-Demand** for Ethernet and/or Wi-Fi. Note the tunnel's **Public key**.

`MTU = 1380`, here and on the server: WireGuard adds 60 bytes to each packet, and
connections like mobile internet carry fewer than 1500. The default, 1420, silently loses
full-size packets there. Devices need nothing: MitmTroll's configuration sets no MTU, and
the WireGuard app on iOS and iPadOS then uses 1280, the
[IPv6 minimum](https://www.rfc-editor.org/rfc/rfc8200#section-5), which fits inside.

**Server** again, with the Mac tunnel's public key:

```sh
IFACE=$(ip route show default | awk '{print $5; exit}')
MAC_PUBKEY='<Mac tunnel public key>'

cat > /etc/wireguard/wg0.conf <<EOF
[Interface]
Address = 10.88.0.1/24
ListenPort = 51821
MTU = 1380
PostUp = wg set %i private-key /etc/wireguard/server.key
PostUp = iptables -t nat -A PREROUTING -i ${IFACE} -p udp --dport 51820 -j DNAT --to-destination 10.88.0.2:51820
PostUp = iptables -t nat -A POSTROUTING -o %i -p udp -d 10.88.0.2 --dport 51820 -j MASQUERADE
PostDown = iptables -t nat -D PREROUTING -i ${IFACE} -p udp --dport 51820 -j DNAT --to-destination 10.88.0.2:51820
PostDown = iptables -t nat -D POSTROUTING -o %i -p udp -d 10.88.0.2 --dport 51820 -j MASQUERADE

[Peer]
PublicKey = ${MAC_PUBKEY}
AllowedIPs = 10.88.0.2/32
EOF

ufw allow 22/tcp    # before enabling, or you're locked out
ufw allow 51821/udp
ufw route allow in on "$IFACE" out on wg0 to 10.88.0.2 port 51820 proto udp
ufw enable
systemctl enable --now wg-quick@wg0
```

Allow UDP 51820 and 51821 in the provider's own firewall too, if it has one.
`wg show` should then list a `latest handshake`. In MitmTroll, enter the server's public
IPv4 address or name as **Endpoint**, without a port. One tunnel works at home and away.

**Troubleshooting** (`apt install tcpdump`):

- No handshake: `tcpdump -ni any udp port 51821`. No packets means address, port or
  firewall; packets mean swapped keys.
- Handshake, but devices can't connect: `tcpdump -ni any udp port 51820` should show
  packets leaving on `wg0`. If not, check `ip_forward`, the `ufw route` rule and
  `iptables -t nat -L -n -v`; if so, the Mac's firewall has to allow `mitmdump` and
  `mitmweb` (see the [FAQ](faq.md)).
- Small requests work, but large transfers or screen sharing hang: packets are too big for
  the Mac's connection. On the Mac, `ping -D -s 1412 <server IPv4>` sends 1440 bytes
  (`-s` + 28) that may not be split; lower `-s` until replies come back, then set
  `MTU` = that size + 28 − 60 in every relay tunnel.

## Reach the Mac itself

For screen sharing or SSH from another computer, make it a peer of the relay's network of
its own, e.g. `10.88.0.3`. It reaches the Mac at `10.88.0.2` directly, not through
mitmproxy, and doesn't take the tunnel from your devices.

**Other computer**, WireGuard app › **Add Empty Tunnel…**, below the generated `PrivateKey`:

```ini
Address = 10.88.0.3/32
MTU = 1380

[Peer]
PublicKey = <server.pub>
Endpoint = <server IPv4>:51821
AllowedIPs = 10.88.0.2/32
PersistentKeepalive = 25
```

**Server**, with that tunnel's public key:

```sh
cat >> /etc/wireguard/wg0.conf <<'EOF'

[Peer]
PublicKey = <other computer's public key>
AllowedIPs = 10.88.0.3/32
EOF
ufw route allow in on wg0 out on wg0
systemctl restart wg-quick@wg0
```

**Mac**, in its tunnel: `AllowedIPs = 10.88.0.0/24`, so that its replies to the new peer
go back through the tunnel.

Then connect to `vnc://10.88.0.2` or `ssh 10.88.0.2`, with Screen Sharing or Remote Login
on (System Settings › General › Sharing). For restarts while you're away, turn on
automatic login, which needs FileVault off: MitmTroll starts at login, and the tunnel at
the latest then too.

Without the server work, [Tailscale](https://tailscale.com) and similar services do the
same, installed on both computers: connect to the Mac's address in them. They're another
service to run and trust.

## Speed

mitmproxy's WireGuard mode gives each TCP connection a fixed 64 KB buffer (mitmproxy 12),
so a connection gets at most 64 KB per round trip: about 10 Mbit/s at 50 ms, 5 Mbit/s at
100 ms. A relay lengthens round trips, and everything goes through the home connection's
upload. Keep **Decrypted hosts**, the default, so that only DNS and decrypted hosts take
this path ([What goes through the tunnel](../README.md#what-goes-through-the-tunnel)).
