import AppKit
import CoreImage.CIFilterBuiltins
import CryptoKit

/// Builds the client config for mitmproxy's WireGuard mode, matching what mitmdump prints on startup.
enum WireGuard {
    private struct Keys: Decodable {
        let serverKey: String
        let clientKey: String

        enum CodingKeys: String, CodingKey {
            case serverKey = "server_key"
            case clientKey = "client_key"
        }
    }

    /// Routes for the split tunnel: the DNS server and the stand-in addresses that
    /// SplitTunnel.py hands out for decrypted hosts. Keep in sync with Support/Internal/mitmtroll_tunnel.py.
    static let splitTunnelAllowedIPs = "10.0.0.53/32, 198.18.0.0/15"

    /// nil until mitmdump has created `wireguard.conf` in its confdir.
    ///
    /// `endpoint` is "host:port", e.g. a relay's public address; nil means this Mac's LAN address.
    static func clientConfig(port: Int, splitTunnel: Bool, endpoint: String?) -> String? {
        guard let data = try? Data(contentsOf: Paths.wireGuardKeys),
              let keys = try? JSONDecoder().decode(Keys.self, from: data),
              let raw = Data(base64Encoded: keys.serverKey),
              let serverKey = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: raw)
        else { return nil }
        // Freshly written by mitmdump, which doesn't protect it. Paths.createDirectories does
        // on every start; this covers the time until then.
        Paths.protectWireGuardKeys()
        let serverPublicKey = serverKey.publicKey.rawRepresentation.base64EncodedString()
        return """
            [Interface]
            PrivateKey = \(keys.clientKey)
            Address = 10.0.0.1/32
            DNS = 10.0.0.53

            [Peer]
            PublicKey = \(serverPublicKey)
            AllowedIPs = \(splitTunnel ? splitTunnelAllowedIPs : "0.0.0.0/0")
            Endpoint = \(endpoint ?? "\(lanAddress() ?? "127.0.0.1"):\(port)")
            """
    }

    /// An endpoint as typed: "host" or "host:port", with `port` added when none is given.
    /// nil for an empty field.
    static func endpoint(_ text: String, defaultPort port: Int) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.hasPrefix("[") { return text.contains("]:") ? text : "\(text):\(port)" }
        switch text.count(where: { $0 == ":" }) {
        case 0: return "\(text):\(port)"
        case 1: return text
        default: return "[\(text)]:\(port)"  // a bare IPv6 address
        }
    }

    static func qrCode(for text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage,
              let image = CIContext().createCGImage(output, from: output.extent)
        else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    /// IPv4 address of the first active Ethernet/Wi-Fi interface (en0 before en1).
    static func lanAddress() -> String? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }

        var addresses: [(interface: String, address: String)] = []
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = entry.pointee
            let flags = Int32(ifa.ifa_flags)
            guard let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  flags & (IFF_UP | IFF_RUNNING | IFF_LOOPBACK) == IFF_UP | IFF_RUNNING
            else { continue }
            let interface = String(cString: ifa.ifa_name)
            guard interface.hasPrefix("en") else { continue }

            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0
            else { continue }
            let address = host.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
            guard !address.hasPrefix("169.254.") else { continue }
            addresses.append((interface, address))
        }
        return addresses
            .sorted { $0.interface.localizedStandardCompare($1.interface) == .orderedAscending }
            .first?.address
    }
}
