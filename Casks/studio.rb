cask "studio" do
  version :latest
  sha256 :no_check

  url "https://vault.insightop.com/studio/darwin/?latest"
  name "Studio"
  desc "Studio 桌面端（Electron 薄壳：多标签加载远程实例）"
  # App 的代码仓库是私有的：公开 tap 里不能把 homepage 指过去（匿名访问 404，
  # `brew audit --online` 会直接报错）。暂指向厂商站点，有公开产品页后再替换。
  homepage "https://insightop.com/"

  # 发布产物只有 arm64 dmg（vault 的 ?latest 固定指向最新 arm64 包）
  depends_on arch: :arm64

  app "Studio.app"

  # 未公证 App：安装后移除 quarantine 属性，避免 Gatekeeper 弹"无法验证"警告。
  # {{appdir}} 会自动适配每台电脑不同的安装目录（默认 /Applications，
  # 可用 HOMEBREW_CASK_OPTS="--appdir=..." 覆盖）。
  postflight_steps do
    run "/usr/bin/xattr",
        args: ["-dr", "com.apple.quarantine", "{{appdir}}/Studio.app"],
        sudo: false
  end
end
