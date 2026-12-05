class Lmonitor < Formula
  desc "Native macOS menu bar monitor for AI limits (Claude, Codex, Antigravity, DeepSeek) and VPN egress"
  homepage "https://github.com/mrxzotic/lmonitor"
  url "https://github.com/mrxzotic/lmonitor/archive/refs/tags/v0.2.0.tar.gz"
  sha256 "9b9ce0f24e4419a34e444e0f67330c20426a2b51f3be02afbb58b4419c51ac36"
  head "https://github.com/mrxzotic/lmonitor.git", branch: "main"
  license "MIT"

  depends_on :macos
  depends_on macos: :sonoma

  def install
    system "swift", "build", "-c", "release", "--disable-sandbox", "--product", "lmonitor"
    bin.install ".build/release/lmonitor"
    pkgshare.install "scripts/claude-statusline.sh"
  end

  service do
    run [opt_bin/"lmonitor"]
    keep_alive crashed: true
    process_type :interactive
  end

  def caveats
    <<~EOS
      Start lmonitor in your menu bar now and on login:
        brew services start lmonitor

      Optional Claude Code statusLine helper (zero Keychain, zero token spend):
        mkdir -p ~/.config/lmonitor
        cp #{opt_pkgshare}/claude-statusline.sh ~/.config/lmonitor/claude-statusline.sh
        chmod 755 ~/.config/lmonitor/claude-statusline.sh

      Optional DeepSeek balance monitoring (keeps key out of shell history):
        (umask 077 && mkdir -p ~/.config/lmonitor && open -e ~/.config/lmonitor/tokens.env)
        # Add: DEEPSEEK_API_KEY=sk-...
    EOS
  end

  test do
    assert_match "lmonitor", shell_output("#{bin}/lmonitor --version")
  end
end
