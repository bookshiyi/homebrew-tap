cask "pixso" do
  version "2.3.5"
  sha256 "8e9d21c7461aaddb4f3434f675ac13610d959eabc8ac2cc116cb4c1d4d007cf5"

  url "https://pixso-pub-prod.obs.cn-east-3.myhuaweicloud.com/cms/download/package/app/bosyun/#{version}/Pixso_mac_v#{version.gsub(".", "_")}.dmg"
  name "Pixso"
  desc "Collaborative UI design tool"
  homepage "https://pixso.cn/"

  livecheck do
    skip "Versioned URL with no public version feed"
  end

  app "Pixso.app"
end
