# Use MitmTroll away from home

Devices connect to MitmTroll's WireGuard port, UDP 51820 on the Mac. On the Mac's own
network, that just works. From anywhere else, e.g. on mobile data, the device has to
reach that port over the internet. How depends on your internet connection at home.

## Can the internet reach your Mac?

- **Your router has a public IPv4 address of its own:** forward the port
  ([option 1](#option-1-forward-the-port)).
- **Your connection shares its IPv4 address with other customers (CGNAT):** nothing from
  outside gets in, so you need a relay ([option 2](#option-2-relay-through-a-small-server)).
  CGNAT is the rule with mobile internet at home (LTE or 5G routers) and with DS-Lite
  connections, and some cable and fiber providers use it too.

To tell, compare the IPv4 address your router shows for its internet connection with the
one <https://ifconfig.co> shows on the Mac. If they differ, nothing from outside reaches
your router. That's the case too if the router's address is in `100.64.0.0` to
`100.127.255.255`, the range for CGNAT, or a private one such as `10.…` or `192.168.…`,
which means there's another router in front of yours.

IPv6 can work instead, as MitmTroll listens on IPv6 too. If the Mac has a public IPv6
address and your router lets incoming connections through to it, enter that address as the
endpoint, in brackets, e.g. `[2001:db8::1]`. But many providers, mobile ones in
particular, block incoming IPv6 connections, and the device needs IPv6 wherever it is.

## Option 1: Forward the port

1. Give the Mac a fixed address on your network. Most routers call this a DHCP
   reservation.
2. Forward UDP port 51820 to that address.
3. Your public address may change. Set up a DynDNS name for it, which many routers
   offer themselves.
4. In MitmTroll, enter that name under **Endpoint**, then show the QR code and scan it.

Some routers can't reach their own public address from inside your network (no "NAT
loopback"). Then the tunnel with the public endpoint only works away from home. Add a
second tunnel from a QR code with an empty endpoint for when you're at home.

## Option 2: Relay through a small server

A relay works behind any CGNAT. The Mac keeps a WireGuard tunnel of its own open to a
server with a public address. Outgoing connections get through CGNAT. The server passes
UDP port 51820 on to the Mac through that tunnel:

```
iPhone ──UDP 51820──▶ server ──tunnel, UDP 51821──▶ Mac (10.88.0.2) ──▶ MitmTroll
```

The server only ever sees WireGuard packets that are encrypted between the device and
mitmproxy. It can't read or change your traffic, only see when and how much the device
sends, and from which address.

You need:

- A virtual server (VPS) with a public IPv4 address and Debian or Ubuntu. The smallest
  plan of most providers is plenty: the relay needs next to no memory or CPU.
- SSH access to it as root, ideally with a key and with password login turned off.
- The official [WireGuard app](https://apps.apple.com/app/wireguard/id1451685025) on the
  Mac, for the tunnel to the server.

The addresses `10.88.0.1` (server) and `10.88.0.2` (Mac) are only used inside this tunnel.
Any private range that your networks don't use works too.

### 1. Prepare the server

On the server, as root:

```sh
apt update && apt install -y wireguard ufw
umask 077
wg genkey | tee /etc/wireguard/server.key | wg pubkey > /etc/wireguard/server.pub
cat /etc/wireguard/server.pub    # the server's public key, for step 2

# Let the kernel pass packets from one interface to another.
echo 'net.ipv4.ip_forward = 1' > /etc/sysctl.d/99-wireguard.conf
sysctl --system
```

### 2. Add the tunnel on the Mac

In the WireGuard app, click **+** › **Add Empty Tunnel…**, name it e.g. "Relay", and note
the **Public key** it shows. Below the generated `PrivateKey` line, add:

```ini
Address = 10.88.0.2/32

[Peer]
PublicKey = <the server's public key from step 1>
Endpoint = <the server's IPv4 address>:51821
AllowedIPs = 10.88.0.1/32
PersistentKeepalive = 25
```

`PersistentKeepalive` keeps the way through CGNAT open. Under **On-Demand**, turn on
**Ethernet** and **Wi-Fi**, so that the tunnel comes back by itself after a restart.

### 3. Configure the relay on the server

Put the Mac's public key from step 2 in `MAC_PUBKEY`. The Mac's public key, not its private
key, and not the server's.

```sh
IFACE=$(ip route show default | awk '{print $5; exit}')   # the server's internet interface
MAC_PUBKEY='<the Mac public key from step 2>'

cat > /etc/wireguard/wg0.conf <<EOF
[Interface]
Address = 10.88.0.1/24
ListenPort = 51821
PostUp = wg set %i private-key /etc/wireguard/server.key
# Hand UDP 51820 from the internet to MitmTroll on the Mac,
PostUp = iptables -t nat -A PREROUTING -i ${IFACE} -p udp --dport 51820 -j DNAT --to-destination 10.88.0.2:51820
# with the server as sender, so that the Mac answers through the tunnel.
PostUp = iptables -t nat -A POSTROUTING -o %i -p udp -d 10.88.0.2 --dport 51820 -j MASQUERADE
PostDown = iptables -t nat -D PREROUTING -i ${IFACE} -p udp --dport 51820 -j DNAT --to-destination 10.88.0.2:51820
PostDown = iptables -t nat -D POSTROUTING -o %i -p udp -d 10.88.0.2 --dport 51820 -j MASQUERADE

[Peer]
# The Mac. No endpoint: it connects from a changing address, which the server learns.
PublicKey = ${MAC_PUBKEY}
AllowedIPs = 10.88.0.2/32
EOF

# Firewall: SSH, the Mac's tunnel, and passing 51820 on to the Mac. Allow SSH before
# turning the firewall on, or it locks you out.
ufw allow 22/tcp
ufw allow 51821/udp
ufw route allow in on "$IFACE" out on wg0 to 10.88.0.2 port 51820 proto udp
ufw enable

systemctl enable --now wg-quick@wg0
```

If your provider has a firewall of its own in its control panel, allow UDP 51820 and 51821
there too.

### 4. Check the tunnel

Turn the "Relay" tunnel on on the Mac, then run `wg show` on the server. Under `peer:`,
`latest handshake` should show a few seconds ago.

### 5. Connect your devices

In MitmTroll, enter the server's IPv4 address under **Endpoint**, choose **Decrypted
hosts** (see below), click **Show QR Code** and scan it. Turn Wi-Fi off on the phone to
test it on mobile data. The relay works at home too, so one tunnel is enough.

Keep the server up to date. On Debian, `apt install unattended-upgrades` installs
security updates by itself.

### If it doesn't work

The checks below use `tcpdump`, which minimal installs lack: `apt install -y tcpdump`.

| Symptom | Check |
| --- | --- |
| `wg show` shows no handshake | Run `tcpdump -ni any udp port 51821` on the server while you turn the Mac's tunnel off and on. No packets: the server's address or port, or a firewall. Packets but no handshake: the keys. `public key` under `interface` in `wg show` must be the `PublicKey` under `[Peer]` on the Mac, and `peer:` must be the Mac tunnel's public key. After fixing `wg0.conf`, run `systemctl restart wg-quick@wg0`. |
| Handshake, but the phone doesn't connect | `tcpdump -ni any udp port 51820` on the server should show the phone's packets arrive on the internet interface and leave on `wg0`. If they don't leave, check `sysctl net.ipv4.ip_forward`, the `ufw route` rule, and `iptables -t nat -L -n -v`. If they do, check the Mac's firewall: it has to allow incoming connections for `mitmdump`. |
| Everything works, but slowly | Use the split tunnel, see below. |

## Speed: use the split tunnel

Through a relay, every packet goes from the device to the server, from there to your home
connection, and back the same way. Each round trip takes longer, the more so when the
device is on mobile data, and longer still when your home connection is mobile internet
too.

That also limits how fast a single connection can be. mitmproxy's WireGuard mode handles
each TCP connection with a fixed 64 KB buffer (as of mitmproxy 12), so a connection gets
at most 64 KB per round trip:

| Round trip | At most, per connection |
| --- | --- |
| 10 ms, e.g. on the Mac's own network | about 50 Mbit/s |
| 50 ms | about 10 Mbit/s |
| 100 ms, e.g. mobile data at both ends | about 5 Mbit/s |

On top of that, all connections together are limited by your home connection's upload
speed, since everything leaves home again towards the server.

With **Decrypted hosts** above the QR code, only DNS lookups and the hosts your addons
decrypt take this path. Everything else goes straight to the internet at full speed. The
decrypted hosts are usually APIs and ads, which transfer little. See
[What goes through the tunnel](../README.md#what-goes-through-the-tunnel).
