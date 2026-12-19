cask "qwenspark" do
  arch arm: "arm64"

  version "2.5.1"
  sha256 "71232806729938450f24a59b2f9c651af62a6ded3df51e1e544108646e460084"

  url "https://github.com/RiccardoTOTI/QwenSpark/releases/download/v#{version}/QwenSpark-#{version}-#{arch}.zip"
  name "QwenSpark"
  desc "macOS menu bar control center for Qwen4-35B-A3B & NemoChonk-Nano-95B on Apple Silicon via Strata-Metal"
  homepage "https://github.com/RiccardoTOTI/QwenSpark"

  depends_on arch: :arm64
  depends_on macos: :ventura

  app "QwenSpark.app"

  zap trash: [
    "~/Library/Preferences/com.riccardototi.qwenspark.plist",
    "/tmp/qwenspark-strata-server.log",
    "/tmp/qwenspark-nemochonk-server.log",
    "/tmp/qwenspark-strata-config-t1.json",
    "/tmp/qwenspark-strata-config-t3.json",
  ]

  caveats <<~EOS
    QwenSpark.app is ad-hoc signed. If macOS blocks the first launch, run:
      xattr -dr com.apple.quarantine /Applications/QwenSpark.app

    To install Strata-Metal and download Qwen4-35B-A3B weights, open QwenSpark
    and click "Tools & Setup -> Install / Update Strata-Metal...".
  EOS
end
