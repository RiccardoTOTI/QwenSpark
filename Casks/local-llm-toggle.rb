cask "local-llm-toggle" do
  arch arm: "arm64"

  version "1.1.0"
  sha256 "65acea01258dee4628f662af968d2b0d56235cff5b3fa677796ed6c01d821059"

  url "https://github.com/RiccardoTOTI/local-llm-macos/releases/download/v#{version}/LocalLLMToggle-#{version}-#{arch}.zip"
  name "LocalLLM Toggle"
  desc "macOS menu bar toggle for Qwen4-35B-A3B on Apple Silicon via llama.cpp SSD streaming"
  homepage "https://github.com/RiccardoTOTI/local-llm-macos"

  depends_on arch: :arm64
  depends_on macos: :ventura
  depends_on formula: "llama.cpp"

  app "LocalLLMToggle.app"
  binary "#{appdir}/LocalLLMToggle.app/Contents/Resources/download_qwen4.sh",
         target: "download-qwen4"

  zap trash: [
    "~/Library/Preferences/local.llm.toggle.plist",
    "/tmp/local-llm-llama-server.log",
  ]

  caveats <<~EOS
    LocalLLMToggle.app is ad-hoc signed. If macOS blocks the first launch, run:
      xattr -dr com.apple.quarantine /Applications/LocalLLMToggle.app

    To download Qwen4-35B-A3B weights, click "Download Qwen4 Weights..." in the menu bar app
    or run:
      download-qwen4 --quant iq3_xxs --ngram bf16
  EOS
end
