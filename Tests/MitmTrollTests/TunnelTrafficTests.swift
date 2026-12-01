import Foundation
import Testing
@testable import MitmTroll

struct TunnelTrafficTests {
    /// nettop's output for mitmdump, recorded on macOS 27.
    static let output = """
        ,bytes_in,bytes_out,
        mitmdump.42279,1444,2100,
        udp6 *.51820<->*.*,300,100,
        udp4 *:51820<->*:*,444,1000,
        tcp4 192.168.8.9:50123<->1.2.3.4:443,700,1000,

        """

    @Test func addsUpTheWireGuardSockets() {
        #expect(TunnelTraffic.parse(Self.output, port: 51820) == .init(bytesIn: 744, bytesOut: 1100))
    }

    @Test func ignoresOtherPortsAndTheProcessLine() {
        #expect(TunnelTraffic.parse(Self.output, port: 51821) == nil)
        #expect(TunnelTraffic.parse("udp4 *:518200<->*:*,5,5,", port: 51820) == nil)
        #expect(TunnelTraffic.parse("", port: 51820) == nil)
    }

    @Test func formatsRatesInEnglish() {
        #expect(TunnelTraffic.format(0) == "0 B/s")
        #expect(TunnelTraffic.format(1) == "1 B/s")
        #expect(TunnelTraffic.format(512) == "512 B/s")
        #expect(TunnelTraffic.format(80_000) == "80 kB/s")
        #expect(TunnelTraffic.format(1_234_567) == "1.2 MB/s")
        #expect(TunnelTraffic.parts(1_234_567) == ("1.2", "MB/s"))
        #expect(TunnelTraffic.parts(512) == ("512", "B/s"))
    }
}
