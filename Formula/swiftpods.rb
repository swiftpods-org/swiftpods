class Swiftpods < Formula
  desc "Dependency manager for Apple platform projects"
  homepage "https://swiftpods.org"
  if Hardware::CPU.arm?
    url "https://github.com/swiftpods-org/swiftpods/releases/download/v0.3.19/swiftpods-0.3.19-macos-13.0-arm64.zip"
    sha256 "4655a0b75fb119c5b5698d8f7099085de057d653d4f01ed02668f87d7be3377c"
  else
    url "https://github.com/swiftpods-org/swiftpods/releases/download/v0.3.19/swiftpods-0.3.19-macos-13.0-x86_64.zip"
    sha256 "e5fee7e0799e7d9cb1a48fa876febc36de58e2dbd666c5a7cd796b08688f802d"
  end
  version "0.3.19"
  license "MIT"

  depends_on :macos

  def install
    minimum = { "arm64" => "13.0", "x86_64" => "13.0" }
    architecture = Hardware::CPU.arm? ? "arm64" : "x86_64"
    odie "No release for this architecture" unless minimum.key?(architecture)
    odie "Requires macOS #{minimum.fetch(architecture)} or newer" if MacOS.version < minimum.fetch(architecture)
    bin.install "bin/swiftpods"
    prefix.install "LICENSE", "README.md"
  end

  test do
    assert_equal version.to_s, shell_output("#{bin}/swiftpods version").strip
  end
end
