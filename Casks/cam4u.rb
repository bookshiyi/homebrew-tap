cask "cam4u" do
  version "0.2.7"

  # 上游只发 tar.gz（内含 cam4u.app），macOS 两个架构各一个资产，
  # 故用 on_arm / on_intel 分别取下载地址与校验值。
  on_arm do
    sha256 "b83adb1b16313c40ebd78fc36b3a9c53965771d157243b7525efd8463b9d5d7c"
    url "https://github.com/bookshiyi/cam4u/releases/download/v#{version}/cam4u-aarch64-apple-darwin.tar.gz"
  end

  on_intel do
    sha256 "62c95f435a20c0901c5ea4d5dcfbd38d663337c16b93fdf41c3ab0298841d1de"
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
  # 录像调 ffmpeg 子进程（非 MJPEG 编码路径需要 5.0+）；声明为公式依赖由 brew 自动安装，
  # 不装也能正常预览与截图。
  depends_on formula: "ffmpeg"

  app "cam4u.app"

  # 上游只做 ad-hoc 签名，未做 Developer ID 签名与公证：Homebrew 下载后打上的
  # com.apple.quarantine 会让首次启动被 Gatekeeper 拦下（提示「已损坏」）。
  # 移除该隔离标记即可正常启动；它不影响代码签名校验。
  postflight_steps do
    run "/usr/bin/xattr",
        args: ["-dr", "com.apple.quarantine", "{{appdir}}/cam4u.app"],
        sudo: false
  end

  # 卸载前先让 App 退出：正在录像时直接删 .app 会留下没收尾的 mkv，
  # 且被删进程仍持有相机。quit 走的是 Bundle Identifier（com.bookshiyi.cam4u）。
  uninstall quit: "com.bookshiyi.cam4u"

  # 有意不写 zap：cam4u 不写任何配置/缓存/偏好（日志走 stderr，自更新走临时目录），
  # 唯一的落盘是 ~/Pictures/cam4u 下的截图与录像——那是用户数据，
  # `brew uninstall --zap` 不该把它删掉。
end
