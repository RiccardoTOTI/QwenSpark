cask "qwenspark" do
  arch arm: "arm64"

  version "2.4.0"
  sha256 "d7e99e9ea625e6f3f01f163be6289404c9c4f8042a59171cef69ded9638c0372"

  url "https://github.com/RiccardoTOTI/QwenSpark/releases/download/v#{version}/QwenSpark-#{version}-#{arch}.zip"
  name "QwenSpark"
  desc "macOS menu bar control center for Qwen4-35B-A3B on Apple Silicon via llama.cpp SSD streaming"
  homepage "https://github.com/RiccardoTOTI/QwenSpark"

  depends_on arch: :arm64
  depends_on macos: :ventura
  depends_on formula: "llama.cpp"

  app "QwenSpark.app"
  binary "#{appdir}/QwenSpark.app/Contents/Resources/download_qwen4.sh",
         target: "download-qwen4"

  zap trash: [
    "~/Library/Preferences/com.riccardototi.qwenspark.plist",
    "/tmp/qwenspark-llama-server.log",
  ]

  caveats <<~EOS
    QwenSpark.app is ad-hoc signed. If macOS blocks the first launch, run:
      xattr -dr com.apple.quarantine /Applications/QwenSpark.app

    To download Qwen4-35B-A3B weights, click "Download Qwen4 Weights..." in the menu bar app
    or run:
      download-qwen4 --quant iq3_xxs --ngram bf16
  EOS
end
