import Foundation
import Testing
@testable import MitmTroll

struct GitHubRepoTests {
    @Test func shortForm() throws {
        let repo = try #require(GitHubRepo(url: "owner/repo"))
        #expect(repo.owner == "owner")
        #expect(repo.repo == "repo")
        #expect(repo.ref == nil)
        #expect(repo.subdirectory == "")
        #expect(repo.folderName == "owner-repo")
    }

    @Test func linksToTheRepository() throws {
        let repo = try #require(GitHubRepo(url: " https://github.com/owner/repo.git\n"))
        #expect(repo.repo == "repo")
        #expect(GitHubRepo(url: "https://www.github.com/owner/repo") != nil)
    }

    @Test func linkToAFolderOnATag() throws {
        let repo = try #require(GitHubRepo(url: "https://github.com/owner/repo/tree/v1.0/addons/extra"))
        #expect(repo.ref == "v1.0")
        #expect(repo.subdirectory == "addons/extra")
        #expect(repo.tarballURL?.absoluteString == "https://api.github.com/repos/owner/repo/tarball/v1.0")
    }

    @Test(arguments: [
        "owner",
        "https://gitlab.com/owner/repo",
        "https://github.com/owner/repo/blob/main/Addon.py",
        "https://github.com/owner/repo/tree/main/../../elsewhere",
        "https://github.com/owner/repo/tree/main/./addons",
        "owner/..",
        // Decoded, "%2F" becomes a "/" inside a name, which would lead out of the addon folder.
        "https://github.com/O%2FR%2Ftarball%2Fmain%3F/x%2F..%2F..%2F..%2Fvictim",
        "https://github.com/owner/repo%2F..%2F..",
        "https://github.com/owner/repo/tree/main%2F..%2F../addons",
        "https://github.com/owner/repo/tree/main/addons%2F..%2F..",
        "https://github.com/own%20er/repo",
    ])
    func rejects(_ text: String) {
        #expect(GitHubRepo(url: text) == nil)
    }

    @Test func checksReposReadFromSettings() {
        var repo = GitHubRepo(url: "owner/repo")!
        #expect(repo.isValid)
        repo.owner = "../.."
        #expect(!repo.isValid)
    }
}

struct EndpointTests {
    @Test(arguments: [
        ("", nil),
        ("  ", nil),
        ("203.0.113.7", "203.0.113.7:51820"),
        (" vpn.example.com ", "vpn.example.com:51820"),
        ("vpn.example.com:1234", "vpn.example.com:1234"),
        ("2001:db8::1", "[2001:db8::1]:51820"),
        ("[2001:db8::1]", "[2001:db8::1]:51820"),
        ("[2001:db8::1]:1234", "[2001:db8::1]:1234"),
    ] as [(String, String?)])
    func addsThePortWhenMissing(typed: String, expected: String?) {
        #expect(WireGuard.endpoint(typed, defaultPort: 51820) == expected)
    }
}

struct UpdaterTests {
    @Test func readsTheReleaseFromTheFormula() {
        let formula = """
            class Mitmtroll < Formula
              url "https://github.com/HankVanAnhalt/MitmTroll/archive/refs/tags/v0.12.3.tar.gz"
            """
        #expect(Updater.releaseVersion(inFormula: formula) == "0.12.3")
        #expect(Updater.releaseVersion(inFormula: "class Mitmtroll < Formula") == nil)
    }

    @Test func comparesReleasesNumerically() {
        #expect(Updater.isNewer("0.5.0", than: "0.4.0"))
        #expect(Updater.isNewer("0.10.0", than: "0.9.0"))
        #expect(!Updater.isNewer("0.4.0", than: "0.4.0"))
        #expect(!Updater.isNewer("0.4.0", than: "0.10.0"))
    }

    @Test func comparesCommits() {
        let sha = "f266c18c820f0123456789abcdef0123456789ab"
        #expect(!Updater.isNewer(commit: sha, than: "HEAD-f266c18"))
        #expect(!Updater.isNewer(commit: sha, than: "HEAD-F266C18"))
        #expect(Updater.isNewer(commit: sha, than: "HEAD-0bc396a"))
    }
}

struct NewAddonTests {
    @Test func firstScanKeepsExistingSwitches() {
        var settings = AddonLibrary.Settings()
        let changed = settings.switchOffNewAddons(
            among: ["builtin/BlockQUIC.py", "github:o/r/Ads.py", "folder/Mine.py"])
        #expect(changed)
        #expect(settings.disabled.isEmpty)
        #expect(settings.seen == ["github:o/r/Ads.py"])
        #expect(settings.seenInFolder == ["folder/Mine.py"])
    }

    @Test func newAddonsStartSwitchedOff() {
        var settings = AddonLibrary.Settings()
        settings.seen = ["github:o/r/Ads.py"]
        settings.seenInFolder = ["folder/Mine.py"]
        let changed = settings.switchOffNewAddons(among: [
            "builtin/BlockQUIC.py", "github:o/r/Ads.py", "github:o/r/New.py",
            "folder/Mine.py", "folder/Fresh.py", "folder:tools/Helper.py",
        ])
        #expect(changed)
        #expect(settings.disabled == ["github:o/r/New.py", "folder/Fresh.py", "folder:tools/Helper.py"],
                "only new addons, never built-in ones")
        #expect(settings.seen == ["github:o/r/Ads.py", "github:o/r/New.py"])
        #expect(settings.seenInFolder == ["folder/Mine.py", "folder/Fresh.py", "folder:tools/Helper.py"])
    }

    @Test func switchedOnAddonsStayOn() {
        var settings = AddonLibrary.Settings()
        settings.seen = ["github:o/r/Ads.py"]
        settings.seenInFolder = ["folder/Mine.py"]
        let changed = settings.switchOffNewAddons(among: ["github:o/r/Ads.py", "folder/Mine.py"])
        #expect(!changed)
        #expect(settings.disabled.isEmpty)
    }

    /// Settings from before seenInFolder: the folder's addons keep their switches once, while
    /// new repository addons are still switched off.
    @Test func folderAddonsKeepTheirSwitchesAfterAnUpgrade() {
        var settings = AddonLibrary.Settings()
        settings.seen = ["github:o/r/Ads.py"]
        let changed = settings.switchOffNewAddons(among: ["github:o/r/New.py", "folder/Mine.py"])
        #expect(changed)
        #expect(settings.disabled == ["github:o/r/New.py"])
        #expect(settings.seenInFolder == ["folder/Mine.py"])
    }
}

struct RedactionTests {
    @Test func hidesTheWireGuardKeyAndTheMitmwebToken() {
        #expect(MitmproxyOutput.redact("PrivateKey = abc=") == "PrivateKey = (hidden, see the QR code in the menu)")
        #expect(MitmproxyOutput.redact("Web server listening at http://127.0.0.1:8081/?token=secret")
            == "Web server listening at http://127.0.0.1:8081/?token=(hidden)")
    }

    @Test func hidesQueriesAndUserInfoOfDecryptedURLs() {
        #expect(MitmproxyOutput.redact("10.0.0.1:50000: GET https://api.example.com/v1/me?access_token=abc&x=1 HTTP/2.0")
            == "10.0.0.1:50000: GET https://api.example.com/v1/me?(hidden) HTTP/2.0")
        #expect(MitmproxyOutput.redact("GET https://user:pass@example.com/path") == "GET https://(hidden)@example.com/path")
        #expect(MitmproxyOutput.redact("GET https://example.com/path#frag") == "GET https://example.com/path#frag")
        #expect(MitmproxyOutput.redact("<< 200 OK 12b") == "<< 200 OK 12b")
    }

    @Test func hidesWebhookAddresses() {
        #expect(MitmproxyOutput.redact("10.0.0.1:53025: POST http://192.168.8.20/api/webhook/690cabc123")
            == "10.0.0.1:53025: POST http://192.168.8.20/api/webhook/(hidden)")
        #expect(MitmproxyOutput.redact("POST https://discord.com/api/Webhooks/123/tok?wait=1")
            == "POST https://discord.com/api/Webhooks/(hidden)?(hidden)")
        #expect(MitmproxyOutput.redact("10.0.0.1:1 -> 192.168.8.20:80/api/webhook/690c failed")
            == "10.0.0.1:1 -> 192.168.8.20:80/api/webhook/(hidden) failed")
        #expect(MitmproxyOutput.redact("GET https://example.com/webhooks/") == "GET https://example.com/webhooks/")
    }
}
