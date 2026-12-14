class CursorResizeWindow < Formula
  desc "Move and resize macOS windows with Control-drag"
  homepage "https://github.com/zuozh11/cursor-resize-window"
  url "https://github.com/zuozh11/cursor-resize-window/archive/refs/tags/v0.3.0.tar.gz"
  sha256 "1a1d576390c259a440b674e6567bda6e5c0b3e49ac283c4df781deae345173c2"
  license "MIT"

  depends_on xcode: ["16.0", :build]

  def install
    system "swift", "build", "--configuration", "release", "--disable-sandbox"
    bin.install ".build/release/cursor-resize-window"
    libexec.install "scripts/run-service.sh"
    chmod 0755, libexec/"run-service.sh"
  end

  service do
    run [libexec/"run-service.sh"]
    keep_alive true
    log_path var/"log/cursor-resize-window.log"
    error_log_path var/"log/cursor-resize-window.log"
  end

  test do
    assert_predicate bin/"cursor-resize-window", :executable?
    assert_predicate libexec/"run-service.sh", :executable?
  end
end
