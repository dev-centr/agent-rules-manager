class AgentRulesManager < Formula
  desc "Headless engine and CLI for layered agent rules, skills, and AgentWorkspace"
  homepage "https://github.com/dev-centr/agent-rules-manager"
  version "0.2.0"
  license "MIT"

  on_macos do
    if Hardware::CPU.arm?
      url "https://github.com/dev-centr/agent-rules-manager/releases/download/v#{version}/agent-rules-#{version}-darwin-arm64.tar.gz"
      sha256 "REPLACE_WITH_DARWIN_ARM64_SHA256"
    else
      url "https://github.com/dev-centr/agent-rules-manager/releases/download/v#{version}/agent-rules-#{version}-darwin-x64.tar.gz"
      sha256 "REPLACE_WITH_DARWIN_X64_SHA256"
    end
  end

  on_linux do
    if Hardware::CPU.arm?
      url "https://github.com/dev-centr/agent-rules-manager/releases/download/v#{version}/agent-rules-#{version}-linux-arm64.tar.gz"
      sha256 "REPLACE_WITH_LINUX_ARM64_SHA256"
    else
      url "https://github.com/dev-centr/agent-rules-manager/releases/download/v#{version}/agent-rules-#{version}-linux-x64.tar.gz"
      sha256 "REPLACE_WITH_LINUX_X64_SHA256"
    end
  end

  def install
    bin.install "agent-rules"
    pkgshare.install "help.kdl" if File.exist?("help.kdl")
    libexec.install "help.kdl" if File.exist?("help.kdl")
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/agent-rules version")
  end
end
