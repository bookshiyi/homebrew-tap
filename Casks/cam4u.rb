cask "cam4u" do
  version "0.2.5"

  # 上游只发 tar.gz（内含 cam4u.app），macOS 两个架构各一个资产，
  # 故用 on_arm / on_intel 分别取下载地址与校验值。
  on_arm do
    sha256 "531735dde19aadef59dfa390affe34ca105d7236fadc1dc3add3a9695e90a2f0"
    url "https://github.com/bookshiyi/cam4u/releases/download/v#{version}/cam4u-aarch64-apple-darwin.tar.gz"
  end

  on_intel do
    sha256 "abb37c803cb21feb6975952279343fbd8e991d44af99d8dc068eaf1cab6f11de"
    url "https://github.com/bookshiyi/cam4u/releases/download/v#{version}/cam4u-x86_64-apple-darwin.tar.gz"
  end

  name "cam4u"
  desc "Multi-camera viewer with on-device barcode detection"
  homepage "https://github.com/bookshiyi/cam4u"

  # 上游每次发布都会附带 latest.json（结构化清单：version + 每个资产的 sha256），
  # 比抓 releases 页面更可靠。
  livecheck do
    url "https://github.com/bookshiyi/cam4u/releases/latest/download/latest.json"
    strategy :json do |json|
      json.dig("releases", 0, "version")
    end
  end

  # 有意不声明 auto_updates：本 tap 靠定时探测 + PR 管理版本，`brew upgrade --cask`
  # 必须能升级它；声明 auto_updates 后 brew 会（除非 --greedy）跳过这个 cask，
  # README「更新」一节的用法就失效了。
  depends_on macos: :big_sur  # Info.plist LSMinimumSystemVersion 11.0

  app "cam4u.app"

  # 上游只做 ad-hoc 签名，未做 Developer ID 签名与公证：Homebrew 下载后打上的
  # com.apple.quarantine 会让首次启动被 Gatekeeper 拦下（提示「已损坏」）。
  # 移除该隔离标记即可正常启动；它不影响代码签名校验。
  postflight_steps do
    run "/usr/bin/xattr",
        args: ["-dr", "com.apple.quarantine", "{{appdir}}/cam4u.app"],
        sudo: false
  end

  # caveats 按 Homebrew 的 stanza 顺序必须排在最后（postflight_steps 之后）。
  caveats <<~EOS
    录像功能需要系统已安装 ffmpeg（`brew install ffmpeg`，需 5.0+）。
    App 可在应用内自更新：此时 Homebrew 记录的版本会滞后于 App 内显示的版本，
    要等 tap 跟进该版本；之后 `brew upgrade --cask cam4u` 才会用 tap 的版本重装。
  EOS
end
