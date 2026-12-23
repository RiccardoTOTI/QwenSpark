cask "qwenspark" do
  arch arm: "arm64"

  version "3.2.0"
  sha256 "646e176081a0b2cb0615cd93912199f6488b48894b749127a177684da188b564"

  url "https://github.com/RiccardoTOTI/QwenSpark/releases/download/v#{version}/QwenSpark-#{version}-#{arch}.zip"
  name "QwenSpark"
  desc "macOS menu bar control center for Qwen4-35B-A3B, NemoChonk-Nano-95B & Muse-Glimmer-1.5-30B via Strata-Metal"
  homepage "https://github.com/RiccardoTOTI/QwenSpark"

  depends_on arch: :arm64
  depends_on macos: :ventura

  app "QwenSpark.app"

  zap trash: [
    "~/Library/Preferences/com.riccardototi.qwenspark.plist",
    "/tmp/qwenspark-strata-server.log",
    "/tmp/qwenspark-nemochonk-server.log",
    "/tmp/qwenspark-muse-server.log",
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
