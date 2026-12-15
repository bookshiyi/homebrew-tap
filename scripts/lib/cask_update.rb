# frozen_string_literal: true

# 本 tap 自动更新脚本的共享工具。
#
# 设计目标：让同一份探测逻辑既能在 macOS 上跑（开发者本机），也能在 Linux 上跑
# （GitHub Actions 的 ubuntu runner，成本更低且足够），因此不依赖 macOS 专有命令。
#
# 关于 dmg 解析：
#   macOS 有 hdiutil，Linux 没有。7-Zip 可跨平台读取 dmg 并直接抽取内部文件，
#   故统一用 7-Zip，避免两套实现。
#   读 dmg 对 7-Zip 版本有要求：读 APFS 自 22.00 起，读 XZ(ULMO) 压缩的 dmg 自 24.01 起。
#   本仓库不再安装/校验 7-Zip，改由 runner 镜像保证 —— ubuntu-26.04 自带 7zip 26.00；
#   macOS 上 `brew install sevenzip` 提供 `7zz`。
#
# 关于 plist 解析：
#   不依赖 macOS 的 plutil，改用 Ruby 标准库（REXML）直接解析 XML plist。

require "open-uri"
require "digest"
require "fileutils"
require "json"
require "tmpdir"
require "open3"
require "net/http"
require "uri"
require "rexml/document"

module CaskUpdate
  module_function

  # ---- 7-Zip 定位 --------------------------------------------------------

  # 找到可用的 7-Zip 可执行文件。
  # 优先 7zz（官方静态包），其次 7z（apt 的 `7zip` / p7zip），最后 7za。
  # 版本由 runner 镜像保证（见文件头），这里只定位、只记录，不做硬性校验。
  def seven_zip_bin
    @seven_zip_bin ||= begin
      bin = %w[7zz 7z 7za].find { |c| system("command -v #{c} >/dev/null 2>&1") }
      raise "未找到 7-Zip（7zz/7z）。ubuntu runner 自带；macOS 请 `brew install sevenzip`" if bin.nil?

      # 只记录不校验：万一 dmg 读不出来，这行日志（如 "使用 7-Zip: 7z 23.01"）就是第一手线索
      banner = `#{bin} 2>&1`
      log "使用 7-Zip: #{bin} #{banner[/[0-9]+\.[0-9]+/] || 'unknown'}"
      bin
    end
  end

  # ---- plist 解析 --------------------------------------------------------

  # 解析 XML plist 文本，返回 { key => value }（仅取字符串值，够用且避免依赖 plist gem）
  def parse_plist(xml)
    # 7z 以 -so 抽取 dmg 内文件时，APFS 资源分支的字节会紧跟在 </plist> 之后，
    # 导致整体不是合法 UTF-8。截取到 </plist> 为止即可，同时按 UTF-8 宽松处理。
    xml = xml.to_s.dup.force_encoding("UTF-8")
    xml = xml[0, xml.index("</plist>").to_i + "</plist>".length] if xml.include?("</plist>")
    xml = xml.scrub("")

    doc = REXML::Document.new(xml)
    root = doc.elements["plist/dict"]
    raise "plist 结构异常（无 plist/dict 根）" if root.nil?

    result = {}
    key = nil
    root.each_element do |el|
      case el.name
      when "key" then key = el.text.to_s
      when "string" then result[key] = el.text.to_s if key
      end
    end
    result
  end

  # ---- dmg 解析 ----------------------------------------------------------

  # 从 dmg 中读出顶层 .app 的 Info.plist，返回 { key => value }。
  # 用 `7z e -so` 流式抽取，避免为了一个 plist 解出整个几百 MB 的镜像。
  def app_info_from_dmg(dmg_path)
    bin = seven_zip_bin

    # 先列出条目，定位顶层 app 的 Info.plist（排除 Helper.app / Frameworks 里的）
    list, status = Open3.capture2e(bin, "l", "-slt", dmg_path)
    raise "7z 列出 #{File.basename(dmg_path)} 失败: #{list[0, 300]}" unless status.success?

    # app 可能在根目录（闲鱼），也可能位于一个顶层子目录内（mimo 为
    # "<App> <version>-<arch>/<App>.app/..."）。因此允许最多一层目录前缀。
    # 用 [^/]+ 限定每段不含斜杠，可自然排除 Frameworks 里嵌套的 Helper.app。
    candidates = list.scan(/^Path = (.+)$/).flatten
    top_app = candidates.find { |p| p.match?(%r{\A(?:[^/]+/)?[^/]+\.app/Contents/Info\.plist\z}) }
    raise "dmg 内未找到顶层 .app/Contents/Info.plist（包结构可能已变）" if top_app.nil?

    xml, ex_status = Open3.capture2e(bin, "e", "-so", dmg_path, top_app)
    raise "7z 抽取 #{top_app} 失败" unless ex_status.success?

    parse_plist(xml)
  end

  # 从 dmg 中读出顶层 .app 的版本号
  def app_version_from_dmg(dmg_path)
    info = app_info_from_dmg(dmg_path)
    version = info["CFBundleShortVersionString"]
    raise "未能从 Info.plist 解析 CFBundleShortVersionString" if version.nil? || version.empty?

    version
  end

  # ---- tar.gz 解析 -------------------------------------------------------

  # 从 tar.gz 中读出顶层 .app 的 Info.plist，返回 { key => value }。
  # 用 `tar -xzOf` 流式抽取（macOS 的 bsdtar 与 Linux 的 GNU tar 均支持），
  # 用于上游直接分发 .app 归档（无 dmg）的场景，如 cam4u。
  def app_info_from_tarball(tarball_path)
    # 必须分开收 stdout / stderr：macOS bsdtar 打包的归档带 pax 扩展头时，
    # GNU tar（CI 的 ubuntu runner）会对每个成员打 `忽略未知的扩展头关键字` 警告，
    # 合并进 stdout 会拼到 `<?xml` 前面，让 plist 解析报 Malformed XML 这种误导性错误。
    list, err, status = Open3.capture3("tar", "-tzf", tarball_path)
    unless status.success?
      raise "tar 列出 #{File.basename(tarball_path)} 失败: #{[err, list].reject(&:empty?).join(' ')[0, 300]}"
    end

    # 归档由 `tar -czf ... -C <tmp> .` 产生，成员前缀可能是 "./"；
    # 与 dmg 同理，允许一层目录前缀，但不得更深（排除 Frameworks 内的 Helper.app）。
    top_app = list.split("\n").find { |p| p.match?(%r{\A(?:\./)?(?:[^/]+/)?[^/]+\.app/Contents/Info\.plist\z}) }
    raise "tar.gz 内未找到顶层 .app/Contents/Info.plist（包结构可能已变）" if top_app.nil?

    xml, ex_err, ex_status = Open3.capture3("tar", "-xzOf", tarball_path, top_app)
    raise "tar 抽取 #{top_app} 失败: #{ex_err[0, 300]}" unless ex_status.success?

    parse_plist(xml)
  end

  # 从 tar.gz 中读出顶层 .app 的版本号
  def app_version_from_tarball(tarball_path)
    info = app_info_from_tarball(tarball_path)
    version = info["CFBundleShortVersionString"]
    raise "未能从 Info.plist 解析 CFBundleShortVersionString" if version.nil? || version.empty?

    version
  end

  # ---- cask 读写 ---------------------------------------------------------

  # 读 cask 的 version / sha256 / url 及原始文本。
  # 分架构 cask（sha256 写在 on_arm / on_intel 块内）没有顶层 sha256，故它可为 nil。
  def read_cask(path)
    raise "cask 文件不存在: #{path}" unless File.exist?(path)

    text = File.read(path)
    version = text[/^  version\s+"([^"]+)"/, 1]
    sha256 = text[/^  sha256\s+"([^"]+)"/, 1]
    url = text[/^  url\s+"([^"]+)"/, 1]
    raise "#{path} 解析失败（version 缺失）" if version.nil?

    { version: version, sha256: sha256, url: url, text: text }
  end

  # 精准替换 cask 的 version / sha256 / url（可选），不动其它内容。
  # sha256_by_arch 用于分架构 cask：按 { "arm" => sha, "intel" => sha } 写各自块内的 sha256。
  #
  # 护栏：只给 version 而不给任何校验值时必须报错。否则 cask 的 sha256 行被删掉/改成
  # 别的形态时，脚本会「安静地只升版本」，workflow 仍能 diff 出改动并开出
  # version 与下载包不匹配的 PR（CI 里没有 brew audit 兜底）。
  def rewrite_cask(path, text, version:, sha256: nil, url: nil, sha256_by_arch: nil)
    raise "#{path}: 既未给 sha256 也未给 sha256_by_arch，拒绝只改 version" if sha256.nil? && sha256_by_arch.nil?

    text = text.sub(/^  version\s+"[^"]+"/) { %(  version "#{version}") }
    if sha256
      unless text.match?(/^  sha256\s+"[^"]+"/)
        raise "#{path}: 无顶层 sha256 行，拒绝只改 version（分架构 cask 请用 sha256_by_arch）"
      end

      text = text.sub(/^  sha256\s+"[^"]+"/) { %(  sha256 "#{sha256}") }
    end
    text = text.sub(/^  url\s+"[^"]+"/) { %(  url "#{url}") } if url
    (sha256_by_arch || {}).each do |arch, sum|
      text = apply_arch_sha(text, arch: arch, sha256: sum)
    end
    File.write(path, text)
  end

  # 替换 on_arm / on_intel 块内的 sha256 行。
  # 块的起止按缩进配对（不硬编码 2 空格），并容忍行尾注释；找不到对应块或
  # sha256 行时显式报错：cask 结构变了，静默跳过会写出错误的校验值。
  def apply_arch_sha(text, arch:, sha256:)
    replaced = 0
    current = nil
    indent = nil
    out = text.lines.map do |line|
      if (m = line.match(/\A(\s*)on_(arm|intel) do\b/))
        current = m[2]
        indent = m[1]
        line
      elsif indent && line.match?(/\A#{Regexp.escape(indent)}end\b/)
        current = nil
        indent = nil
        line
      elsif current == arch.to_s && (m = line.match(/\A(\s*sha256 )"[0-9a-f]{64}"(.*)\z/m))
        replaced += 1
        %(#{m[1]}"#{sha256}"#{m[2]})
      else
        line
      end
    end
    raise "on_#{arch} 块内未找到 sha256 行（cask 结构可能已变）" if replaced.zero?

    out.join
  end

  # ---- 杂项 --------------------------------------------------------------

  def log(msg)
    warn "[update-cask] #{msg}"
  end

  def download(url, dest)
    log "下载 #{url}"
    URI.open(url, read_timeout: 1800) do |io|
      File.open(dest, "wb") { |f| IO.copy_stream(io, f) }
    end
    File.size(dest)
  end

  def sha256_file(path)
    Digest::SHA256.file(path).hexdigest
  end

  # 建临时目录；keep_env 为对应环境变量名，置 1 时保留并打印路径
  def make_workdir(prefix, keep_env:)
    dir = Dir.mktmpdir(prefix)
    log "#{keep_env}=1，保留临时目录 #{dir}" if ENV[keep_env] == "1"
    dir
  end

  # 清理临时目录；对已消失的路径静默处理，避免清理本身把成功的运行变成失败
  def cleanup(dir, keep_env:)
    return if dir.nil? || ENV[keep_env] == "1"
    return unless Dir.exist?(dir)

    FileUtils.remove_entry(dir)
  rescue Errno::ENOENT
    nil
  end
end
