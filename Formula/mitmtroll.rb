class Mitmtroll < Formula
  desc "Menu bar app that runs mitmproxy as a WireGuard endpoint"
  homepage "https://github.com/HankVanAnhalt/MitmTroll"
  url "https://github.com/HankVanAnhalt/MitmTroll/archive/refs/tags/v0.7.2.tar.gz"
  sha256 "76f37c27f88556b21960985ae084fbd00d0b4cfc57796efd2f52dd4213b41a4f"
  license "MIT"
  head "https://github.com/HankVanAnhalt/MitmTroll.git", branch: "main"

  depends_on macos: :sonoma

  # Official, notarized mitmproxy build, also used by scripts/mitmproxy-archive.sh.
  on_arm do
    resource "mitmproxy" do
      url "https://downloads.mitmproxy.org/12.3.1/mitmproxy-12.3.1-macos-arm64.tar.gz"
      sha256 "9b7f7a8e3fd1b1544089c937c579ef1f0f503f0ea598c25bda9eab077c735b93"
    end
  end
  on_intel do
    resource "mitmproxy" do
      url "https://downloads.mitmproxy.org/12.3.1/mitmproxy-12.3.1-macos-x86_64.tar.gz"
      sha256 "f4cf5e563e7068af297a27be97686f58917760d3c0dcc6a997ca83f6f5ffb3db"
    end
  end

  def install
    # mitmproxy goes into the app as a packed archive that the app unpacks on first launch.
    # Unpacked here, Homebrew would rewrite and re-sign its binaries after install
    # (fix_dynamic_linkage) and break its notarized signature.
    system "scripts/bundle.sh", "--output", prefix, "--version", version.to_s,
           "--mitmproxy-archive", resource("mitmproxy").cached_download
  end

  service do
    run opt_prefix/"MitmTroll.app/Contents/MacOS/MitmTroll"
    # Restart whenever it ends abnormally (crash, kill), but not when quit from the menu.
    keep_alive successful_exit: false
    process_type :interactive
    log_path var/"log/mitmtroll.log"
    error_log_path var/"log/mitmtroll.log"
  end

  def caveats
    <<~EOS
      Start MitmTroll now and at every login:
        brew services start mitmtroll

      mitmproxy's logs are in ~/Library/Logs/MitmTroll.
    EOS
  end

  test do
    archive = Dir[prefix/"MitmTroll.app/Contents/Resources/mitmproxy-*.tar.gz"].first
    assert_match "mitmproxy.app/Contents/MacOS/mitmdump", shell_output("tar -tzf #{archive}")
  end
end
