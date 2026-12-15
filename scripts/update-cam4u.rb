#!/usr/bin/env ruby
# frozen_string_literal: true

# 自动检测 cam4u 是否发布新版并更新本 tap 的 Casks/cam4u.rb。
#
# 版本来源：上游每次发布都附带的 latest.json 清单（结构化 JSON）
#   https://github.com/bookshiyi/cam4u/releases/latest/download/latest.json
#   releases[0] 给出 version，以及每个资产的 url 与 sha256 digest。
#   这比抓 releases 页面可靠，且自带官方校验值（无需自行推算）。
#
# 上游 macOS 产物形态：tar.gz（内含 cam4u.app），arm64 / x86_64 各一个资产，
# 因此 cask 用 on_arm / on_intel 分架构写 url + sha256。
#
# 流程：
#   1. 抓 latest.json → 取 releases[0].version，与当前 cask version 对比
#   2. 无新版 → 退出（new_version 为空，workflow 不动作）
#   3. 有新版 → 校验清单的 url 是版本化直链（非 latest 固定链接）
#              → 下载两个架构的 tar.gz
#              → 用清单自带的官方 sha256 校验完整性
#              → 再读出包内 App 版本，确认与清单声明的版本一致
#   4. 精准替换 cask 的 version 与两个 on_ 块内的 sha256
#   5. 输出 new_version=… 供 workflow 开 PR
#
# 依赖：仅 Ruby 标准库 + tar（macOS/Linux 自带），无需 7-Zip，故 CI 用 ubuntu-latest。
#
# 环境变量（本地调试用）：
#   CAM4U_VERIFY=1    即使版本相同也强制下载并校验（不修改文件）
#   CAM4U_KEEP_TMP=1  保留临时目录，便于排查

require_relative "lib/cask_update"
require "json"

MANIFEST_URL = "https://github.com/bookshiyi/cam4u/releases/latest/download/latest.json"
CASK = File.expand_path("../Casks/cam4u.rb", __dir__)

# cask 里的 on_ 块 → 上游资产名
ASSETS = {
  "arm" => "cam4u-aarch64-apple-darwin.tar.gz",
  "intel" => "cam4u-x86_64-apple-darwin.tar.gz",
}.freeze

def log(msg)
  CaskUpdate.log(msg)
end

# 抓 latest.json 并取出最新一条发布（version + 两个 macOS 资产的 url/sha256）
def fetch_release
  raw = URI.open(MANIFEST_URL, read_timeout: 120).read
  data = JSON.parse(raw)
  rel = data["releases"]&.first
  raise "latest.json 中缺少 releases[0]" if rel.nil?

  version = rel["version"].to_s
  raise "latest.json 的 version 为空" if version.empty?

  list = rel["assets"] || []
  assets = ASSETS.to_h do |arch, name|
    entry = list.find { |a| a["name"] == name }
    raise "latest.json 缺少资产 #{name}" if entry.nil?

    url = entry["url"].to_s
    sha256 = entry["digest"].to_s.sub(/\Asha256:/, "")
    raise "#{name} 的 url 为空" if url.empty?
    raise "#{name} 的 digest 不是 sha256（#{entry['digest'].inspect}）" unless sha256.match?(/\A[0-9a-f]{64}\z/)

    # 必须是「版本化」直链。若上游改成 latest 固定链接，说明无法用 sha256 固定校验，
    # 此时明确报错而非静默写入不可复现的 URL。
    unless url.include?("/v#{version}/")
      raise "#{name} 的 url 不含版本号（#{url}），无法作为固定校验源，需人工确认"
    end

    [arch, { name: name, url: url, sha256: sha256 }]
  end

  { version: version, assets: assets }
rescue JSON::ParserError => e
  raise "latest.json 不是合法 JSON: #{e.message}"
rescue StandardError => e
  raise "获取/解析 latest.json 失败: #{e.message}"
end

cur = CaskUpdate.read_cask(CASK)
rel = fetch_release
log "当前 cask #{cur[:version]} → 上游 #{rel[:version]}"

# 上游清单取自 releases/latest（最近一次发布），不是「最高版本」：为旧分支打 hotfix 时
# 会给出更低的版本号。这里拒绝降级，避免开出把 cask 回滚的 PR。
if Gem::Version.new(rel[:version]) < Gem::Version.new(cur[:version])
  raise "上游 #{rel[:version]} 低于 cask 现有的 #{cur[:version]}（latest 可能指向 hotfix），拒绝降级，请人工确认"
end

verify_only = ENV["CAM4U_VERIFY"] == "1"
if cur[:version] == rel[:version] && !verify_only
  puts "new_version="
  exit 0
end

workdir = CaskUpdate.make_workdir("update-cam4u", keep_env: "CAM4U_KEEP_TMP")
begin
  checked = {}
  rel[:assets].each do |arch, asset|
    path = File.join(workdir, asset[:name])
    size = CaskUpdate.download(asset[:url], path)
    log "#{arch}: 下载完成 #{size} 字节"

    # 先用官方 sha256 校验（这是权威校验值）
    actual = CaskUpdate.sha256_file(path)
    unless actual == asset[:sha256]
      raise "#{arch}: sha256 校验失败：清单声明 #{asset[:sha256]}，实际 #{actual}"
    end
    log "#{arch}: 官方 sha256 校验通过"

    # 再读包内版本，确认与清单声明一致（防上游发错包）
    inner = CaskUpdate.app_version_from_tarball(path)
    unless inner == rel[:version]
      raise "#{arch}: 版本不一致，清单声明 #{rel[:version]}，包内 App 为 #{inner}（疑似错发包）"
    end
    log "#{arch}: 包内 App 版本 #{inner} 与清单声明一致"

    checked[arch] = actual
  end

  if verify_only
    puts "new_version=#{rel[:version]} (verify)"
    checked.each { |arch, sum| puts "sha256_#{arch}=#{sum}" }
  else
    CaskUpdate.rewrite_cask(CASK, cur[:text], version: rel[:version], sha256_by_arch: checked)
    log "已更新 Casks/cam4u.rb → #{rel[:version]}"
    puts "new_version=#{rel[:version]}"
  end
ensure
  CaskUpdate.cleanup(workdir, keep_env: "CAM4U_KEEP_TMP")
end

exit 0
