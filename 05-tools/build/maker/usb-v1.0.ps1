# usb-v1.0.ps1 版本: 1.9.0  (AI 电脑维修 U盘 一键制作器 · Windows 端)
# =====================================================================
# 创建日期: 2026-09-12
# 版本: 1.9.0（固件库投放：Deploy-FirmwarePack 读 manifest.firmwarePack——ask 默认勾选
#       下载 ~300MB 离线固件库，增量 sha 比对拷入数据分区 firmware\，失败告警不阻断）
# 1.7.5（code-review 修复——①防误清守卫文案：改过卷标的成品盘引导改回卷标，
#       不再推向清盘的「重新制作」；②入口投放同盘 .ai-part 暂存+原子改名（下载中断
#       不再留半截入口文件））
# 1.7.4（便携运行时跳拷补漏：Node/OpenClaw/Pi 纳入 bin\*.ver 同版本跳过——
#       1.7.1 只做了 claude-win/portablegit/codex，P-B 三件升级时每次白解压+重拷
#       （Node ~110MB、OpenClaw ~380MB、Pi ~90MB 盘写入）；标记与 sh 侧同名互认）
# 1.7.3（code-review 审计修复——①ventoy.json 改无 BOM 写入（Set-Content UTF8
#       在 PS5.1 必带 BOM，Ventoy 解析异常）；②Ventoy zip 解压移到跳刷判定后，跳过刷写
#       不再白解压 30~60 秒；③stale-cache 续传混合自愈（校验失败删坏文件后干净重下一次）；
#       ④升级模式目标盘无 Ventoy 卷即中止（防手拷入口脚本的普通U盘被 /I 误清））
# 1.7.2（补齐双侧投放对称缺口——Windows 制盘此前不写 maker_version、不投放
#       repair-on-linux.sh（仅 sh 侧有），Windows 做的盘在 Linux 机上缺在线维修入口、
#       启动器激活上报缺 maker_version 归因；本版两处补齐 + 结尾提示补 Linux 分支）
# 1.7.1（与 sh 同版：升级提速补全——便携运行时同版本跳拷——盘上 bin\*.ver 标记
#       （claude-win/portablegit/codex）与当前版本一致时跳过解压+重拷，省约 390MB 盘写入；
#       标记与 sh 侧同名互认，规则同 ventoy_version）
# 1.7.0（升级提速——升级模式两项跳过——①盘上 ventoy_version 标记与
#       本版一致时跳过 Ventoy2Disk 刷引导（第 9 步挂载后写标记，双侧同名互认）；
#       ②盘中同名镜像 sha256 与发布侧钉值一致时跳过整文件重写（Live ISO 1.5GB 大头））
# 1.6.0（与 sh 同版：升级直达——检测到成品U盘时三选一菜单默认「无损升级」，升级模式
#       跳过选盘/清盘确认/Win镜像/组件勾选问答，按盘上现状增量更新；settings.conf 存在即保留不覆盖）
# 1.3.7（1.3.7：掉盘鲁棒性——两段式落盘（本机暂存→对账拷贝）、下载缓存保留（换盘重跑免重下）、
#       掉盘检测+nonce 重定位恢复+三振退出、组件落盘三对账、agents.json 原子写、断盘哨兵改走恢复路径）
# 状态: 草稿（Ventoy CLI 参数待 K0 实测后定稿，见下方 TODO(K0)）
# 兼容: PowerShell 5.1+（Win10/Win11 自带，不依赖第三方工具）
# 设计依据: 技术方案_AI电脑维修U盘_总体设计_20260912.md §2.5
# 用法（官网一键命令）:
#   irm https://usb.tokeneff.com/maker/usb-v1.0.ps1 | iex
# 审阅后再执行（推荐给维修人员）:
#   irm https://usb.tokeneff.com/maker/usb-v1.0.ps1 -OutFile usb.ps1
#   notepad usb.ps1            # 审阅
#   powershell -ExecutionPolicy Bypass -File .\usb.ps1
# =====================================================================

#requires -Version 5.1

# ---------------- 全局常量（集中定义，改这里即可） ----------------
$Script:ScriptVersion   = '1.9.0'
$Script:ScriptUrl       = 'https://usb.tokeneff.com/maker/usb-v1.0.ps1'      # 自提权时按版本化 URL 重新下载自身（见下）
$Script:ManifestUrl     = 'https://usb.tokeneff.com/maker/manifest.json'   # TODO(发布): 迁移到独立 CDN 域名（§2.5.4 故障隔离）
$Script:MinBaseGB       = 5     # 选盘前基础门槛（P-A A4 两段预检之一）：Ventoy + 1.5GB 维修 ISO + /R:2048 保留 + 余量 ≈ 5GB；
                                # 勾选项（Win ISO / codex / Debian）在勾选后按所选动态复查（下方「容量动态复查」段），不再抬高选盘门槛
$Script:HttpTimeoutSec  = 30        # manifest / 小请求超时
$Script:PortalApiBase   = 'https://tokeneff.com/api/usb'   # 制作时签发 USB token 的 portal 接口前缀（换域名改这里）
$Script:BitsMaxRetry    = 3         # 所有网络操作统一重试次数
$Script:WorkDir         = Join-Path $env:TEMP 'ai-repair-usb-maker'
# 1.3.7 掉盘鲁棒性：缓存跨次运行保留（换盘重跑免重新下载）；解压暂存一次性；nonce 用于掉盘后找回同一只盘
$Script:CacheDir        = Join-Path $Script:WorkDir 'cache'
$Script:ExtractDir      = Join-Path $Script:WorkDir 'extract'
$Script:NonceFile       = '.ai-repair-maker-session'
$Script:SessionNonce    = $null
$Script:UsbRoot         = $null    # 当前U盘数据分区根（掉盘重挂后由恢复逻辑更新）

# ---- 场景③便携运行时（v0.2 决策：U盘 bin\ 内置，任意 Windows 免安装直跑）----
# Claude Code 官方 GCS 分发桶：/stable → 最新版本号；/<ver>/manifest.json → win32-x64 sha256
$Script:ClaudeGcsBase   = 'https://storage.googleapis.com/claude-code-dist-86c565f3-f756-42ad-8dfa-d59b1c096819/claude-code-releases'
# 便携 Git（Claude Code Bash 工具依赖，含 bin\bash.exe）：自托管重打包
# （官方 PortableGit SFX 解出后重打为 zip，跨平台可解），固定 sha256；升级 = 换 URL+哈希
$Script:PortableGitUrl    = 'https://usb.tokeneff.com/downloads/PortableGit-2.56.0.2-64-bit.zip'
$Script:PortableGitSha256 = '8e4cb757edb480c6e94ff3858352c2ea1e431cf5bc15d5df3fd56e2904c18dab'
$Script:PortableGitVersion = '2.56.0.2'   # 1.7.1：bin\portablegit.ver 跳拷标记比对值

# ---- Ventoy 官方直链动态解析（manifest url 为空时的兜底，§2.5.3-4）----
# 固定版本号 + 多源候选（GitHub 官方 → 国内加速镜像），发布升级改这里即可。
$Script:VentoyVersion = '1.1.18'
$Script:VentoyAsset  = "ventoy-$($Script:VentoyVersion)-windows.zip"
$Script:VentoyUrlBase = "https://github.com/ventoy/Ventoy/releases/download/v$($Script:VentoyVersion)/$($Script:VentoyAsset)"
$Script:VentoyUrlCandidates = @(
    $Script:VentoyUrlBase,
    "https://gh-proxy.com/$Script:VentoyUrlBase",
    "https://ghfast.top/$Script:VentoyUrlBase"
)

# ---- Ventoy CLI 官方语法（https://www.ventoy.net/en/doc_windows_cli.html，v1.0.86+）----
# Ventoy2Disk.exe VTOYCLI /I /PhyDrive:<盘号> [/GPT] [/R:<保留MB>]  安装（重建分区，清盘）
# Ventoy2Disk.exe VTOYCLI /U /PhyDrive:<盘号>                      升级（已有 Ventoy 时，保留数据分区文件）
# 进度/结果回报：运行目录下 cli_percent.txt（0-100）与 cli_done.txt（0=成功 1=失败），无控制台输出。
# 2026-10-14 K0 实测教训：错误的参数组合会静默退回 GUI 模式，关窗退出码非 0 → 误报失败。必须用 VTOYCLI 前缀。
$Script:VentoyReserveMB = 2048   # 盘尾保留空间（供 Live 持久化/日志扩展）

$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'   # BITS 不需要 PS 进度条，避免 5.1 下明显卡顿

# ---------------- 工具函数 ----------------

# >>> UI-BLOCK-PS1 v1 >>>
# 宿主端 UI 适配层（跨脚本逐字节一致，smoke 断言；改块必同步所有宿主 ps1）
try { $OutputEncoding = [Console]::OutputEncoding = [Text.Encoding]::UTF8; chcp 65001 > $null } catch {}
$Script:UILang = if ($env:AI_REPAIR_LANG) { $env:AI_REPAIR_LANG } else { 'zh' }
function Msg([string]$Id) { $t=$Script:Msg[$Script:UILang]; if ($t -and $t.Contains($Id)) { $t[$Id] } else { $Script:Msg['zh'][$Id] } }
function Write-Step([string]$m) { Write-Host ""; Write-Host "==> $m" -ForegroundColor Cyan }
function Write-Ok([string]$m)   { Write-Host "    [OK] $m" -ForegroundColor Green }
function Write-Warn([string]$m) { Write-Host "    [$(Msg 'lbl_warn')] $m" -ForegroundColor Yellow }
function Write-Fail([string]$m) { Write-Host ""; Write-Host "[$(Msg 'lbl_fail')] $m" -ForegroundColor Red }
function Get-DisplayWidth([string]$s) { if ([string]::IsNullOrEmpty($s)) { return 0 }; ($s.ToCharArray() | ForEach-Object { $c=[int]$_; if (($c -ge 0x2E80 -and $c -le 0x9FFF) -or ($c -ge 0x3000 -and $c -le 0x303F) -or ($c -ge 0xFF00 -and $c -le 0xFFEF)) {2} else {1} } | Measure-Object -Sum).Sum }
function Pad-Display([string]$s, [int]$w) { $d=$w-(Get-DisplayWidth $s); if ($d -gt 0) { $s + (' ' * $d) } else { $s } }
# <<< UI-BLOCK-PS1 <<<

# 表格式契约（同 repair-on-windows.ps1）：每行一键；值内不含游离花括号（{0} 占位符除外）；en 避撇号
$Script:Msg = @{
    zh = @{
        'lbl_warn' = '警告'
        'lbl_fail' = '失败'
        'tip_advice' = '建议'
        'tip_pause_exit' = '按回车键退出'
        'ask_replug' = '插好 U盘 后按回车继续'
        'ask_token_cfg' = '是否现在配置 AI 服务（免费，只需邮箱验证）？（y/N）'
        'ask_email2' = '请输入邮箱'
        'ask_code2' = '请输入邮箱收到的 6 位验证码'
        'ask_pwd1' = '设置登录密码（至少 8 位，登录官网查余额用；直接回车跳过）'
        'ask_pwd2' = '请再次输入密码'
        'ask_retry' = '是否重试？（Y/n）'
        'up_warn' = '检测到已制作的本项目U盘：'
        'up_next' = '  接下来想做什么？'
        'up_1' = '    [1] 无损升级（推荐）—— 更新脚本/引擎/系统/引导；文件凭证全保留'
        'up_2' = '    [2] 重新制作 —— 清空重做（走完整流程，含 Windows 镜像与各组件重新勾选）'
        'up_3' = '    [3] 退出 —— 我其实是想修电脑（双击U盘里的 repair-on-windows.bat）'
        'ask_upgrade_choice' = '请选择（直接回车 = 1 无损升级）'
        'ask_which_disk' = '要升级哪一只？（输入编号 1-{0}）'
        'err_bad_num' = '输入的编号无效。'
        'adv_bad_num' = '请重新运行并输入列表中的数字编号。'
        'tip_multi_disk' = '检测到多只合格 U盘，请输入要制作的那只的编号：'
        'ask_disk_num' = '请输入要制作的 U盘 编号（1-{0}）'
        'box_up1' = '  无损升级: 磁盘 {0}  |  {1}  |  {2} GB'
        'box_up2' = '  盘中文件、凭证、配置全部保留；仅更新脚本/引擎/镜像版本。'
        'ask_upgrade_go' = '回车开始升级（Ctrl+C 取消）'
        'warn_wipe1' = '  严重警告：制作过程将清空该 U盘 上的全部数据！'
        'warn_wipe2' = '  目标: 磁盘 {0}  |  {1}  |  {2} GB'
        'warn_wipe3' = '  该操作不可恢复，请先备份 U盘 中的重要文件。'
        'ask_yes' = '确认继续请输入大写 YES'
        'tip_canceled' = '已取消，未对 U盘 做任何修改。'
        'mkr_title' = '  AI 电脑维修 U盘 一键制作器'
        'mkr_ver' = '  脚本版本: '
        'mkr_site' = '  官方发布页: https://tokeneff.com/usb'
        'mkr_tip1' = '提示: 首行注释含版本号，可与官网 SHA256 / 变更日志核对。'
        'fw_ask' = '下载离线固件库（下载约116MB，占盘约300MB，新网卡脱困用）？[Y/n]'
        'fw_skip_old' = 'manifest 未含固件库条目，跳过（旧清单优雅降级）'
        'fw_label' = '离线固件库'
        'fw_fail_dl' = '离线固件库下载/校验失败——只用 ISO 内置固件（不影响制作）'
        'fw_fail_copy' = '离线固件库拷入U盘失败（盘满/接触不良），已中止拷入（不影响制作）'
        'fw_done' = '离线固件库已放入 firmware\（更新 {0} 个文件）'
    }
    en = @{
        'lbl_warn' = 'WARN'
        'lbl_fail' = 'FAIL'
        'tip_advice' = 'Advice'
        'tip_pause_exit' = 'Press Enter to exit'
        'ask_replug' = 'Press Enter after re-plugging the USB'
        'ask_token_cfg' = 'Configure AI service now (free, email verification only)? (y/N)'
        'ask_email2' = 'Enter email'
        'ask_code2' = 'Enter the 6-digit code from the email'
        'ask_pwd1' = 'Set a login password (>=8 chars, for tokeneff.com; Enter to skip)'
        'ask_pwd2' = 'Enter the password again'
        'ask_retry' = 'Retry? (Y/n)'
        'up_warn' = 'Detected an already-made AI-repair USB:'
        'up_next' = '  What next?'
        'up_1' = '    [1] Lossless upgrade (recommended): scripts/engine/loader; files kept'
        'up_2' = '    [2] Remake - wipe and rebuild (full flow, re-pick image and components)'
        'up_3' = '    [3] Exit - I want to repair instead (run repair-on-windows.bat on USB)'
        'ask_upgrade_choice' = 'Choose (Enter = 1 lossless upgrade)'
        'ask_which_disk' = 'Upgrade which one? (number 1-{0})'
        'err_bad_num' = 'Invalid number.'
        'adv_bad_num' = 'Rerun and enter a number from the list.'
        'tip_multi_disk' = 'Multiple eligible USB drives detected; pick one to write:'
        'ask_disk_num' = 'Enter the USB number to write (1-{0})'
        'box_up1' = '  Lossless upgrade: disk {0}  |  {1}  |  {2} GB'
        'box_up2' = '  Files, credentials and config stay; only scripts/engine/image update.'
        'ask_upgrade_go' = 'Press Enter to start upgrading (Ctrl+C to cancel)'
        'warn_wipe1' = '  WARNING: this will ERASE ALL DATA on that USB drive!'
        'warn_wipe2' = '  Target: disk {0}  |  {1}  |  {2} GB'
        'warn_wipe3' = '  Irreversible - back up important files first.'
        'ask_yes' = 'Type uppercase YES to confirm'
        'tip_canceled' = 'Canceled; the USB was not modified.'
        'mkr_title' = '  AI Repair USB One-Click Maker'
        'mkr_ver' = '  Script version: '
        'mkr_site' = '  Official site: https://tokeneff.com/usb'
        'mkr_tip1' = 'Tip: first comment line holds the version; check site SHA256 / changelog.'
        'fw_ask' = 'Download firmware pack (116MB dl, 300MB on USB, for new Wi-Fi)? [Y/n]'
        'fw_skip_old' = 'No firmwarePack entry in manifest, skipped (graceful downgrade)'
        'fw_label' = 'Offline firmware pack'
        'fw_fail_dl' = 'Firmware pack failed - Live uses ISO firmware only (USB OK)'
        'fw_fail_copy' = 'Firmware copy to USB failed (full/unplugged), aborted (USB still OK)'
        'fw_done' = 'Firmware pack installed to firmware\ ({0} files updated)'
    }
}

# 1.3.9 分步计时：Write-Step 是所有阶段的统一入口，在此记录各阶段耗时，
# 结束时打印汇总表（诊断「首次制盘 20+ 分钟花在哪」；重跑时跳过的阶段自然计 0）
$Script:StepTimings = [System.Collections.Generic.List[object]]::new()
$Script:StepWatch   = [System.Diagnostics.Stopwatch]::StartNew()

function Write-Step([string]$msg) {
    if ($Script:StepTimings.Count -gt 0) {
        $prev = $Script:StepTimings[$Script:StepTimings.Count - 1]
        $prev.elapsed = $Script:StepWatch.Elapsed.ToString('mm\:ss')
    }
    $Script:StepTimings.Add([pscustomobject]@{ label = $msg; elapsed = '' })
    $Script:StepWatch.Restart()
    Write-Host ""
    Write-Host "==> $msg" -ForegroundColor Cyan
}

function Show-StepTimingSummary {
    if ($Script:StepTimings.Count -gt 0) {
        $Script:StepTimings[$Script:StepTimings.Count - 1].elapsed = $Script:StepWatch.Elapsed.ToString('mm\:ss')
    }
    Write-Host ''
    Write-Host '=== 各阶段耗时 ===' -ForegroundColor Cyan
    foreach ($t in $Script:StepTimings) {
        if ($t.elapsed) { Write-Host ("  {0,-6}  {1}" -f $t.elapsed, $t.label) }
    }
}

function Die([string]$msg, [string]$advice) {
    Write-Fail $msg
    if ($advice) { Write-Host ("$(Msg 'tip_advice'): $advice") -ForegroundColor Yellow }
    Show-StepTimingSummary   # 1.3.9：失败退出也给出耗时表，便于定位卡在哪个阶段
    Write-Host ""
    Read-Host (Msg 'tip_pause_exit')
    exit 1
}

# 带重试的 HTTPS 文本下载（用于 manifest 与小接口请求）
function Get-WebTextWithRetry([string]$Url, [int]$TimeoutSec = 30) {
    $lastErr = $null
    for ($i = 1; $i -le $Script:BitsMaxRetry; $i++) {
        try {
            $req = [System.Net.HttpWebRequest]::Create($Url)
            $req.Timeout = $TimeoutSec * 1000
            $req.UserAgent = "ai-repair-usb-maker/$Script:ScriptVersion"
            $resp = $req.GetResponse()
            $sr = New-Object System.IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
            $text = $sr.ReadToEnd()
            $sr.Close(); $resp.Close()
            return $text
        } catch {
            $lastErr = $_
            Write-Warn "请求失败（第 $i/$Script:BitsMaxRetry 次）: $Url"
            if ($i -lt $Script:BitsMaxRetry) { Start-Sleep -Seconds (2 * $i) }
        }
    }
    throw "网络请求多次重试仍失败: $Url （$($lastErr.Exception.Message)）"
}

# 就地刷新的单行文本进度条（百分比 / 已传 / 总量 / 速度 / 剩余时间）
function Show-ProgressBar([double]$Fraction, [string]$DoneText, [string]$TotalText, [string]$SpeedText, [string]$EtaText) {
    if ($Fraction -lt 0) { $Fraction = 0 }; if ($Fraction -gt 1) { $Fraction = 1 }
    $width = 30; $filled = [int][math]::Floor($Fraction * $width)
    $bar = ('#' * $filled) + ('.' * ($width - $filled))
    $line = ("    [{0}] {1,3:0}%  {2} / {3}  {4}  剩余 {5} " -f $bar, ($Fraction * 100), $DoneText, $TotalText, $SpeedText, $EtaText)
    Write-Host "`r$line" -NoNewline
}

# BITS 下载大文件 + 重试 + 实时进度（§2.5.3 指定 BITS，不自研分块并行）
function Get-FileViaBits([string]$Url, [string]$Dest, [string]$DisplayName) {
    # 实现说明：原设计用 BITS，但实测部分 Windows 的 BitsTransfer 模块无 -AsJob 参数（2026-10-14 K0），
    # 改用 HttpWebRequest 流式下载（全版本通用）+ Range 断点续传（服务端 nginx 已验证支持）。
    $lastErr = $null
    for ($i = 1; $i -le $Script:BitsMaxRetry; $i++) {
        try {
            Write-Host "    下载 $DisplayName（第 $i/$Script:BitsMaxRetry 次尝试）..."
            $req = [System.Net.HttpWebRequest]::Create($Url)
            $req.UserAgent = "ai-repair-usb-maker/$Script:ScriptVersion"
            $req.Timeout = 30000; $req.ReadWriteTimeout = 60000
            # 断点续传：已有部分文件则从断点继续
            $existing = 0L
            if (Test-Path $Dest) { $existing = (Get-Item $Dest).Length }
            if ($existing -gt 0) {
                $req.AddRange($existing)
                Write-Host ("    检测到未完成文件，从 {0:N1}MB 处续传..." -f ($existing / 1MB)) -ForegroundColor DarkGray
            }
            $resp = $req.GetResponse()
            $httpCode = [int]$resp.StatusCode
            # 206=续传成功；200=服务端不支持 Range（从头下载）
            if ($existing -gt 0 -and $httpCode -eq 200) { $existing = 0 }   # 服务端忽略了 Range，重头下
            $total = $resp.ContentLength
            if ($existing -gt 0 -and $httpCode -eq 206) { $total += $existing }
            $in = $resp.GetResponseStream()
            $mode = if ($existing -gt 0 -and $httpCode -eq 206) { 'Append' } else { 'Create' }
            $out = New-Object System.IO.FileStream($Dest, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::Write)
            if ($mode -eq 'Append') { $out.Seek(0, 'End') | Out-Null } else { $out.SetLength(0) }
            $buf = New-Object byte[] 262144
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            $lastTick = $sw.Elapsed.TotalSeconds; $lastBytes = $existing; $done = $existing
            while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) {
                $out.Write($buf, 0, $n)
                $done += $n
                $now = $sw.Elapsed.TotalSeconds
                if ($total -gt 0 -and ($now - $lastTick) -ge 0.5) {
                    $speed = ($done - $lastBytes) / ($now - $lastTick)
                    if (($now - $lastTick) -ge 2) { $lastBytes = $done; $lastTick = $now }
                    $remainMB = ($total - $done) / 1MB
                    $eta = if ($speed -gt 1) { [int][math]::Ceiling($remainMB * 1MB / $speed) } else { -1 }
                    $etaText = if ($eta -ge 0) { "{0:mm\分ss\秒}" -f [TimeSpan]::FromSeconds($eta) } else { '--' }
                    Show-ProgressBar ($done / $total) ("{0:N1}MB" -f ($done / 1MB)) ("{0:N1}MB" -f ($total / 1MB)) ("{0:N1}MB/s" -f ($speed / 1MB)) $etaText
                }
            }
            $out.Flush(); $out.Close(); $in.Close(); $resp.Close()
            if ($total -gt 0 -and $done -lt $total) { throw "连接中断（$done / $total 字节），下次运行将自动续传" }
            Write-Host "`r" -NoNewline
            Write-Host ("    {0} 下载完成（{1:N1}MB）" -f $DisplayName, ($done / 1MB))
            return
        } catch {
            # PS 5.1 会把 .NET 方法异常包成 MethodInvocationException，真异常在 InnerException
            $ex = $_.Exception
            if ($ex -is [System.Management.Automation.MethodInvocationException] -and $ex.InnerException) { $ex = $ex.InnerException }
            # 416 Range Not Satisfiable：断点已到文件尾 = 之前已下载完成，直接成功返回（随后有 SHA256 兜底校验）
            if ($ex -is [System.Net.WebException] -and $ex.Response -and
                [int]$ex.Response.StatusCode -eq 416) { return }
            $lastErr = $_
            Write-Warn "$DisplayName 下载失败: $($_.Exception.Message)"
            if ($i -lt $Script:BitsMaxRetry) { Start-Sleep -Seconds (2 * $i) }
        }
    }
    throw "下载多次失败: $DisplayName （$($lastErr.Exception.Message)）"
}

# robocopy 拷贝：robocopy 自带按字节百分比进度（大文件拷入U盘用；退出码 0-7 均为成功）
# 1.3.7：去掉多线程旗标（多线程在 flaky USB 上放大失败面）；掉盘恢复由调用处 Invoke-UsbCopy 承担
function Copy-FileWithProgress([string]$Path, [string]$DestDir, [string]$DestName) {
    $name = Split-Path $Path -Leaf
    if (-not $DestName) { $DestName = $name }
    Write-Host "    拷入 $name ..."
    robocopy (Split-Path $Path -Parent) $DestDir $name /NJH /NJS /NDL
    if ($LASTEXITCODE -ge 8) { throw "robocopy 拷贝失败（退出码 $LASTEXITCODE）: $name" }
    # robocopy 保留源文件名；需要改名时（如 codex-x86_64-pc-windows-msvc.exe → codex.exe）拷后重命名
    if ($DestName -ne $name) {
        $src = Join-Path $DestDir $name; $dst = Join-Path $DestDir $DestName
        Move-Item -LiteralPath $src -Destination $dst -Force
        if (-not (Test-Path -LiteralPath $dst)) { throw "拷贝后改名失败: $name → $DestName" }
    }
}

# ---------------- 1.3.7 掉盘鲁棒性：树拷贝 / 对账 / 恢复 / 三振 ----------------

# 整树拷贝（暂存树 → U盘）：robocopy /NJH /NJS /NDL 零输出 → 后台跑 + 轮询目标树文件数驱动 Write-Progress
# 进度只作展示：目标树有残留时计数可超暂存总量 → clamp 0-100；完成只认 robocopy 退出码，绝不以轮询值判完成
function Copy-TreeWithRecovery([string]$Source, [string]$Dest, [string]$Label) {
    if (Test-Path -LiteralPath $Dest) { Remove-Item -LiteralPath $Dest -Recurse -Force -ErrorAction SilentlyContinue }
    New-Item -ItemType Directory -Force -Path $Dest | Out-Null
    $totalFiles = @(Get-ChildItem -LiteralPath $Source -Recurse -File -ErrorAction SilentlyContinue).Count
    if ($totalFiles -eq 0) { throw "暂存树为空（$Source），$Label 无法拷贝" }
    # 进度条受脚本头部全局 SilentlyContinue 压制 → 本函数内临时恢复（同 Expand-WithProgress 模式）
    $prevProgress = $ProgressPreference
    $ProgressPreference = 'Continue'
    $sw = [Diagnostics.Stopwatch]::StartNew()
    # 禁 /MT（掉盘方案 v1.2 负载整形定稿）：K1b 实测闪存在并发写负载下报 disk 51 掉线，
    # 对账/三振只能兜恢复不能降低触发概率；提速走「下载/解压与单线程写盘流水线化」路线
    $p = Start-Process -FilePath robocopy.exe -ArgumentList @("`"$Source`"", "`"$Dest`"", '/E', '/NJH', '/NJS', '/NDL', '/R:1', '/W:1') -PassThru -WindowStyle Hidden
    try {
        while (-not $p.HasExited) {
            $done = @(Get-ChildItem -LiteralPath $Dest -Recurse -File -ErrorAction SilentlyContinue).Count
            $pct = [math]::Min(100, [int](100 * $done / $totalFiles))
            Write-Progress -Activity "写入U盘 $Label" -Status ("{0} / {1} 个文件（耗时 {2}）" -f $done, $totalFiles, $sw.Elapsed.ToString('mm\:ss')) -PercentComplete $pct
            Start-Sleep -Seconds 2
        }
    } finally { Write-Progress -Activity "写入U盘 $Label" -Completed; $ProgressPreference = $prevProgress }
    if ($p.ExitCode -ge 8) { throw "robocopy 写入U盘失败（退出码 $($p.ExitCode)）: $Label" }
}

# 三对账：文件数 + 总字节 + 关键入口非 0 字节（对账不过 → 调用方补拷一次 → 再败走掉盘/三振路径）
function Assert-TreeSynced([string]$Source, [string]$Dest, [string]$Label, [string[]]$EntryFiles) {
    $sf = @(Get-ChildItem -LiteralPath $Source -Recurse -File -ErrorAction Stop)
    $df = @(Get-ChildItem -LiteralPath $Dest -Recurse -File -ErrorAction SilentlyContinue)
    if ($sf.Count -ne $df.Count) { throw "$Label 对账失败：U盘侧 $($df.Count) 个文件 / 暂存侧 $($sf.Count) 个" }
    $sb = ($sf | Measure-Object Length -Sum).Sum; $db = ($df | Measure-Object Length -Sum).Sum
    if ($sb -ne $db) { throw "$Label 对账失败：总字节数不匹配（暂存 $sb / U盘 $db）" }
    foreach ($e in $EntryFiles) {
        $f = Join-Path $Dest $e
        if (-not (Test-Path -LiteralPath $f)) { throw "$Label 对账失败：入口文件缺失 $e" }
        if ((Get-Item -LiteralPath $f).Length -eq 0) { throw "$Label 对账失败：入口文件为 0 字节 $e" }
    }
}

# 掉盘恢复：人话提示 → 等用户插回 → 按 nonce 找回同一只盘（盘符可能变化）→ 更新 $Script:UsbRoot
function Wait-UsbReturn {
    Write-Host ''
    Write-Warn 'U盘 在写入过程中断开了。请不要关闭本窗口、也不要重新运行制作器：'
    Write-Host '  请把同一只 U盘 重新插好（可以换一个 USB 口），然后回到本窗口按回车。' -ForegroundColor Yellow
    Write-Host '  已下载的组件与已写入的部分都会自动保留，从断点继续，无需从头再来。' -ForegroundColor Yellow
    $nonceLocal = Join-Path $Script:CacheDir 'session-nonce'
    $nonce = $Script:SessionNonce
    if (-not $nonce -and (Test-Path $nonceLocal)) { $nonce = (Get-Content $nonceLocal -Raw).Trim() }
    while ($true) {
        Read-Host (Msg 'ask_replug')
        foreach ($d in (Get-Disk | Where-Object { $_.BusType -eq 'USB' } -ErrorAction SilentlyContinue)) {
            foreach ($p in (Get-Partition -DiskNumber $d.Number -ErrorAction SilentlyContinue)) {
                if (-not $p.DriveLetter) { continue }
                $probe = "$($p.DriveLetter):\"
                $probeNonce = Join-Path $probe $Script:NonceFile
                if ((Test-Path -LiteralPath $probeNonce) -and ((Get-Content $probeNonce -Raw -ErrorAction SilentlyContinue).Trim() -eq $nonce)) {
                    $Script:UsbRoot = $probe
                    Write-Ok "已找回U盘（数据分区: $probe），继续写入 ..."
                    return $probe
                }
            }
        }
        Write-Warn '未找到制作中的那只 U盘（标识不匹配）。请确认插回的是刚才那只盘，或换一个 USB 口重插。'
    }
}

# 三振包装器（分类表见计划步骤 4）：
#   ①盘不在（Test-Path 根目录失败）→ Wait-UsbReturn 恢复后重试，计 1 振
#   ②盘在但拷贝/对账失败 → 直接重试，计 1 振；累计 3 振 → Die（文案：缓存保留，换盘重跑免重新下载）
#   ③非 I/O 确定性错误（sha 不过/入口缺失等）不走本函数——保留调用方原有 installed=false 降级
function Invoke-UsbCopy([string]$Label, [scriptblock]$Action) {
    $fail = 0
    while ($true) {
        try {
            & $Action
            return
        } catch {
            $fail++
            if ($Script:UsbRoot -and -not (Test-Path -LiteralPath $Script:UsbRoot)) {
                Wait-UsbReturn | Out-Null          # ① 掉盘 → 恢复后重试
            }
            if ($fail -ge 3) {                       # ② 三振
                Die "$Label 连续失败 ${fail} 次（U盘 可能不稳定）。" "下载缓存已保留在本机（$Script:CacheDir），换一只U盘重新运行制作器即可，无需重新下载。"
            }
            Write-Warn "$Label 第 ${fail} 次失败: $($_.Exception.Message)　重试 ..."
        }
    }
}

# 解压 + 可见进度心跳（1.3.1）：目标多为 exFAT U盘，几万小文件解压动辄十几分钟，
# 无进度会被当成假死。优先 tar.exe（原生 bsdtar，比 Expand-Archive 快数倍）；
# tar.gz 必须 tar.exe（-TarOnly，Expand-Archive 不认 tar.gz）；zip 无 tar.exe 时回退后台作业。
# 进度：zip 从中央目录预读解压总量 → 真百分比；tar.gz 只报「已解压 MB + 耗时」心跳。
function Expand-WithProgress {
    param([string]$Archive, [string]$DestDir, [string]$Label, [switch]$TarOnly, [switch]$Lenient)
    # 解压进度条需要 Write-Progress；脚本头部为 BITS 提速全局关了它 → 本函数内临时恢复
    $prevProgress = $ProgressPreference
    $ProgressPreference = 'Continue'
    $tar = Get-Command tar.exe -ErrorAction SilentlyContinue
    $expected = 0L
    if ($Archive -like '*.zip') {
        try {
            Add-Type -AssemblyName System.IO.Compression.FileSystem | Out-Null
            $z = [System.IO.Compression.ZipFile]::OpenRead($Archive)
            foreach ($e in $z.Entries) { $expected += $e.Length }
            $z.Dispose()
        } catch { $expected = 0L }
    }
    New-Item -ItemType Directory -Force -Path $DestDir | Out-Null
    $sw = [Diagnostics.Stopwatch]::StartNew()
    if ($tar) {
        # 参数手工加引号：PS 5.1 Start-Process 不自动引用含空格路径
        $p = Start-Process -FilePath $tar.Source -ArgumentList @('-xf', "`"$Archive`"", '-C', "`"$DestDir`"") -PassThru -WindowStyle Hidden
        try {
            while (-not $p.HasExited) {
                # 不用 -File 动态参数：盘断开时 FileSystem 提供程序解析失败 → 动态参数消失 → 误导性的参数绑定错误
                $bytes = (Get-ChildItem $DestDir -Recurse -ErrorAction SilentlyContinue | Where-Object { -not $_.PSIsContainer } | Measure-Object Length -Sum).Sum
                if (-not $bytes) { $bytes = 0L }
                if ($expected -gt 0 -and $bytes -ge $expected) {
                    Write-Progress -Activity "解压 $Label" -Status ("收尾中，请稍候…（{0:N0} MB 已写满，耗时 {1}）" -f ($bytes/1MB), $sw.Elapsed.ToString('mm\:ss')) -PercentComplete 100
                } elseif ($expected -gt 0) {
                    Write-Progress -Activity "解压 $Label" -Status ("{0:N0} / {1:N0} MB（耗时 {2}）" -f ($bytes/1MB), ($expected/1MB), $sw.Elapsed.ToString('mm\:ss')) -PercentComplete ([math]::Min(100, [int](100 * $bytes / $expected)))
                } else {
                    Write-Progress -Activity "解压 $Label" -Status ("已解压 {0:N0} MB（耗时 {1}）" -f ($bytes/1MB), $sw.Elapsed.ToString('mm\:ss'))
                }
                Start-Sleep -Seconds 2
            }
            if ($p.ExitCode -ne 0) {
                if ($Lenient) { Write-Warn "tar.exe 退出码 $($p.ExitCode)（解压 $Label 有个别条目失败；成败由后续入口存在性判定）" }
                else { throw "tar.exe 退出码 $($p.ExitCode)（解压 $Label 失败）" }
            }
        } finally { Write-Progress -Activity "解压 $Label" -Completed; $ProgressPreference = $prevProgress }
    } elseif (-not $TarOnly) {
        # 回退：Expand-Archive 后台作业 + 同款心跳
        $job = Start-Job -ScriptBlock { param($a, $d) Expand-Archive -Path $a -DestinationPath $d -Force } -ArgumentList $Archive, $DestDir
        try {
            while ($job.State -eq 'Running') {
                $bytes = (Get-ChildItem $DestDir -Recurse -ErrorAction SilentlyContinue | Where-Object { -not $_.PSIsContainer } | Measure-Object Length -Sum).Sum
                if (-not $bytes) { $bytes = 0L }
                if ($expected -gt 0 -and $bytes -ge $expected) {
                    Write-Progress -Activity "解压 $Label" -Status ("收尾中，请稍候…（{0:N0} MB 已写满，耗时 {1}）" -f ($bytes/1MB), $sw.Elapsed.ToString('mm\:ss')) -PercentComplete 100
                } elseif ($expected -gt 0) {
                    Write-Progress -Activity "解压 $Label" -Status ("{0:N0} / {1:N0} MB（耗时 {2}）" -f ($bytes/1MB), ($expected/1MB), $sw.Elapsed.ToString('mm\:ss')) -PercentComplete ([math]::Min(100, [int](100 * $bytes / $expected)))
                } else {
                    Write-Progress -Activity "解压 $Label" -Status ("已解压 {0:N0} MB（耗时 {1}）" -f ($bytes/1MB), $sw.Elapsed.ToString('mm\:ss'))
                }
                Start-Sleep -Seconds 2
            }
            $null = $job | Receive-Job
            if ($job.State -eq 'Failed') { throw "Expand-Archive 失败（解压 $Label）: $($job.ChildJobs[0].JobStateInfo.Reason.Message)" }
        } finally { Remove-Job $job -Force -ErrorAction SilentlyContinue; Write-Progress -Activity "解压 $Label" -Completed; $ProgressPreference = $prevProgress }
    } else {
        throw '系统缺少 tar.exe（需 Win10 1803+），无法解包 tar.gz'
    }
}

function Test-FileSha256([string]$Path, [string]$Expected, [string]$DisplayName) {
    if ([string]::IsNullOrWhiteSpace($Expected)) {
        Write-Warn "$DisplayName 未提供 SHA256，跳过校验（manifest 占位阶段）"
        return
    }
    Write-Host "    校验 $DisplayName SHA256 ..."
    $actual = (Get-FileHash -Algorithm SHA256 -Path $Path).Hash.ToLowerInvariant()
    if ($actual -ne $Expected.ToLowerInvariant()) {
        # 校验失败立即删除坏文件：防止断点续传把毒文件（旧半截+新内容拼接）留给下一轮反复失败
        Remove-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
        throw "$DisplayName SHA256 校验失败！期望 $Expected，实际 $actual。已删除损坏文件，重跑制作器将重新完整下载。"
    }
    Write-Ok "$DisplayName 校验通过"
}

# 1.7.3 stale-cache 续传混合自愈：Get-FileViaBits 的 Range 续传可能把旧缓存（旧半截/旧完整文件）
# 与远端新内容拼出毒文件（版本号不随发布变的组件如 claude.exe 尤甚）。Test-FileSha256 判毒后已删坏文件，
# 此处立即干净重下一次（文件已删 → 必为全新下载，不再续传）并复验——一次续传事故不再打死整轮制作
function Get-FileVerifiedViaBits([string]$Url, [string]$Dest, [string]$Expected, [string]$DisplayName) {
    Get-FileViaBits -Url $Url -Dest $Dest -DisplayName $DisplayName
    try {
        Test-FileSha256 -Path $Dest -Expected $Expected -DisplayName $DisplayName
    } catch {
        Write-Warn "$DisplayName 校验失败（坏文件已删除），立即重新完整下载一次..."
        Get-FileViaBits -Url $Url -Dest $Dest -DisplayName $DisplayName
        Test-FileSha256 -Path $Dest -Expected $Expected -DisplayName $DisplayName
    }
}

# ---------------- 制作时签发 USB token（可选，可跳过；幂等） ----------------

# 向 portal 提交 JSON POST，成功返回解析后的对象；失败抛异常（含服务端错误信息）
function Invoke-PortalJson([string]$Path, [string]$Body) {
    $req = [System.Net.HttpWebRequest]::Create($Script:PortalApiBase + $Path)
    $req.Method = 'POST'
    $req.ContentType = 'application/json'
    # portal 网关中间件要求 POST 带 AJAX 标识头（2026-10-14 实测缺头 403）
    $req.Headers.Add('X-Requested-With', 'XMLHttpRequest')
    $req.Timeout = $Script:HttpTimeoutSec * 1000
    $req.UserAgent = "ai-repair-usb-maker/$Script:ScriptVersion"
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($Body)
    $req.ContentLength = $bytes.Length
    $rs = $req.GetRequestStream()
    $rs.Write($bytes, 0, $bytes.Length)
    $rs.Close()
    try {
        $resp = $req.GetResponse()
    } catch [System.Net.WebException] {
        # 4xx（如验证码错误）带错误体：读出服务端 message 再抛，便于用户理解
        if ($_.Exception.Response) {
            $esr = New-Object System.IO.StreamReader($_.Exception.Response.GetResponseStream(), [System.Text.Encoding]::UTF8)
            $errText = $esr.ReadToEnd()
            $esr.Close()
            throw "服务端返回错误: $errText"
        }
        throw
    }
    $sr = New-Object System.IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
    $text = $sr.ReadToEnd()
    $sr.Close(); $resp.Close()
    return ($text | ConvertFrom-Json)
}

# 邮箱验证 → 签发 USB token → 写入 U盘 config\auth_token（UTF-8 无 BOM 无换行）
# 任何失败都不阻塞制作流程：提示开机后系统内会再引导配置（welcome.sh 保留手输兜底）
function Initialize-UsbToken([string]$Root) {
    $tokenFile = Join-Path $Root 'config\auth_token'
    if ((Test-Path $tokenFile) -and -not [string]::IsNullOrWhiteSpace((Get-Content $tokenFile -Raw))) {
        Write-Ok '检测到已有 AI 服务凭证（config\auth_token），跳过配置'
        return
    }
    Write-Host ''
    $ans = Read-Host (Msg 'ask_token_cfg')
    if ($ans -ne 'y' -and $ans -ne 'Y') {
        Write-Warn '已跳过。开机进入维修系统后也会引导您完成配置。'
        return
    }
    # 首次 + 最多 2 次重试；仍失败不阻塞制作
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        try {
            $email = Read-Host (Msg 'ask_email2')
            if ([string]::IsNullOrWhiteSpace($email)) { throw '邮箱不能为空' }
            Invoke-PortalJson -Path '/activate/request-code' -Body (@{ email = $email } | ConvertTo-Json) | Out-Null
            Write-Ok "验证码已发送到邮箱（10 分钟内有效）"
            $code = Read-Host (Msg 'ask_code2')
            if ($code -notmatch '^\d{6}$') { throw '验证码应为 6 位数字' }
            # v0.3.1：顺手设置登录密码 → 用户可凭邮箱+密码登录 tokeneff.com 查余额/管理 Key。
            # PS 5.1 的 Read-Host 无 -Mask 参数，密码会回显——用户自己机器上可接受。
            Write-Host '    提示：若该邮箱已注册过官网账号，此密码将同步修改其登录密码。' -ForegroundColor Yellow
            $pwd1 = Read-Host (Msg 'ask_pwd1')
            if (-not [string]::IsNullOrWhiteSpace($pwd1)) {
                if ($pwd1.Length -lt 8) { throw '密码至少 8 位' }
                $pwd2 = Read-Host (Msg 'ask_pwd2')
                if ($pwd1 -ne $pwd2) { throw '两次输入的密码不一致' }
            } else { $pwd1 = $null }
            $verifyBody = @{ email = $email; code = $code }
            if ($pwd1) { $verifyBody.password = $pwd1 }
            $resp = Invoke-PortalJson -Path '/activate/verify' -Body ($verifyBody | ConvertTo-Json)
            $tok = $resp.token
            if (-not $tok) { $tok = $resp.usb_token }   # 兼容字段名差异（token / usb_token）
            if (-not $tok) { throw '服务器未返回 token' }
            # UTF-8 无 BOM、无换行写入（Set-Content 在 5.1 下必带 BOM 或换行，故用 WriteAllText）
            [System.IO.File]::WriteAllText($tokenFile, "$tok", (New-Object System.Text.UTF8Encoding($false)))
            Write-Ok 'AI 服务凭证已写入 U盘（config\auth_token），开机后可直接使用'
            return
        } catch {
            Write-Warn "配置失败（第 $attempt 次尝试）: $($_.Exception.Message)"
            if ($attempt -lt 3) {
                $retry = Read-Host (Msg 'ask_retry')
                if ($retry -eq 'n' -or $retry -eq 'N') { break }
            }
        }
    }
    Write-Warn '未完成 AI 服务配置。不影响 U盘 制作——开机进入维修系统后会再引导您配置。'
}

# ---------------- 0. 版本输出（供应链自检，§2.5.5-③） ----------------
Write-Host ""
Write-Host "===============================================" -ForegroundColor Cyan
Write-Host (Msg 'mkr_title') -ForegroundColor Cyan
Write-Host ((Msg 'mkr_ver') + $Script:ScriptVersion) -ForegroundColor Cyan
Write-Host (Msg 'mkr_site') -ForegroundColor Cyan
Write-Host "===============================================" -ForegroundColor Cyan
Write-Host ""
Write-Host (Msg 'mkr_tip1')

# ---------------- 1. 管理员权限自检（自提权） ----------------
$currentIdentity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($currentIdentity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Warn '制作 U盘 需要管理员权限，正在请求提权（请在弹出的 UAC 窗口点「是」）...'
    # 自提权重启自身：irm|iex 管道执行时脚本无文件路径，且 PS5.1 下无法可靠取回脚本本文
    # （$MyInvocation.MyInvocation.ScriptContents 在 iex 场景不存在 —— verifier 发现 B4）。
    # 可靠做法：从版本化 URL 重新下载自身落盘，再以管理员身份执行该文件。
    if ([string]::IsNullOrWhiteSpace($PSCommandPath)) {
        $selfPath = Join-Path $env:TEMP ("usb-" + $Script:ScriptVersion + ".ps1")
        Write-Step '正在重新下载安装器以完成提权 ...'
        try {
            $selfText = Get-WebTextWithRetry -Url $Script:ScriptUrl -TimeoutSec $Script:HttpTimeoutSec
            if ([string]::IsNullOrWhiteSpace($selfText) -or $selfText.Length -lt 1000) {
                throw '下载内容异常（为空或过短）'
            }
            [System.IO.File]::WriteAllText($selfPath, $selfText, (New-Object System.Text.UTF8Encoding($true)))
        } catch {
            Die '自动提权准备失败（重新下载安装器时出错）。' "请改用两段式命令：先 irm $Script:ScriptUrl -OutFile usb.ps1 下载，然后右键「以管理员身份运行 PowerShell」执行。`n详细原因: $($_.Exception.Message)"
        }
    } else {
        $selfPath = $PSCommandPath
    }
    try {
        Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$selfPath`""
        )
    } catch {
        Die '用户取消了管理员授权，无法继续。' '请重新运行，并在 UAC 弹窗中点击「是」。'
    }
    exit 0
}
Write-Ok '已获得管理员权限'

# ---------------- 1.5 环境自审：贴错命令 / 装错场景自动纠偏 ----------------
# 一键命令随处可见：已有成品U盘的用户常把制盘命令误当「修电脑」入口。检测到成品U盘
# 在场时先告知两种意图的正确入口，用户确认后再继续制作器（升级/重做）。
$madeUsbRoots = @()
try {
    $madeUsbRoots = @(
        Get-Volume -ErrorAction SilentlyContinue |
            Where-Object { $_.DriveType -eq 'Removable' -and $_.DriveLetter } |
            ForEach-Object {
                $r = "{0}:\" -f $_.DriveLetter
                if ((Test-Path -LiteralPath (Join-Path $r 'repair-on-windows.ps1')) -or
                    (Test-Path -LiteralPath (Join-Path $r 'repair-on-linux.sh')) -or
                    (Test-Path -LiteralPath (Join-Path $r '.ai-repair-maker-session'))) { $r }
            }
    )
} catch { }
$upgradeMode = $false; $upgradeRoot = $null
if ($madeUsbRoots.Count -gt 0) {
    Write-Warn (Msg 'up_warn')
    foreach ($r in $madeUsbRoots) { Write-Host "      · $r" }
    Write-Host ''
    Write-Host (Msg 'up_next')
    Write-Host (Msg 'up_1')
    Write-Host (Msg 'up_2')
    Write-Host (Msg 'up_3')
    $auditAns = (Read-Host (Msg 'ask_upgrade_choice')).Trim()
    if ([string]::IsNullOrWhiteSpace($auditAns)) { $auditAns = '1' }
    switch ($auditAns) {
        '1' {
            $upgradeMode = $true
            if (@($madeUsbRoots).Count -gt 1) {
                for ($k = 0; $k -lt $madeUsbRoots.Count; $k++) { Write-Host ("      [{0}] {1}" -f ($k + 1), $madeUsbRoots[$k]) }
                $sel = (Read-Host ((Msg 'ask_which_disk') -f $madeUsbRoots.Count)).Trim()
                $selNum = 0
                if (-not [int]::TryParse($sel, [ref]$selNum) -or $selNum -lt 1 -or $selNum -gt $madeUsbRoots.Count) {
                    Die (Msg 'err_bad_num') (Msg 'adv_bad_num')
                }
                $upgradeRoot = "$($madeUsbRoots[$selNum - 1])"
            } else {
                $upgradeRoot = "$(@($madeUsbRoots)[0])"
            }
            Write-Ok "进入无损升级模式（目标: $upgradeRoot）——盘中文件、凭证、配置全保留"
        }
        '2' {
            Write-Ok '进入重新制作流程（U盘将被清空，请注意备份）'
        }
        '3' {
            $r0 = @($madeUsbRoots)[0]
            Write-Host ''
            Write-Host "要修电脑，请运行:  $r0\repair-on-windows.ps1" -ForegroundColor Green
            Read-Host (Msg 'tip_pause_exit')
            exit 0
        }
        default {
            Die "无效选择: $auditAns（可选 1/2/3）。" '请重新运行本脚本。'
        }
    }
}

# ---------------- 2. 拉取组件清单 manifest.json ----------------
Write-Step '正在获取组件清单 (manifest.json) ...'
$manifestText = $null
try {
    $manifestText = Get-WebTextWithRetry -Url $Script:ManifestUrl -TimeoutSec $Script:HttpTimeoutSec
} catch {
    Die '无法下载组件清单。' "请检查网络连接后重试；若多次失败，请访问 https://tokeneff.com/usb 查看服务公告。`n详细原因: $($_.Exception.Message)"
}
try {
    $manifest = $manifestText | ConvertFrom-Json
    if (-not $manifest.components -or $manifest.components.Count -eq 0) { throw 'manifest 缺少 components 数组' }
} catch {
    Die '组件清单解析失败（服务器返回内容异常）。' "请稍后重试；若持续失败请联系客服并提供脚本版本 $Script:ScriptVersion。`n详细原因: $($_.Exception.Message)"
}
Write-Ok "组件清单获取成功（清单版本: $($manifest.version)，生成时间: $($manifest.generated)）"

function Get-Component([string]$Name) {
    $c = $manifest.components | Where-Object { $_.name -eq $Name } | Select-Object -First 1
    if ($null -eq $c) { throw "manifest 中缺少必需组件: $Name" }
    return $c
}

# ---------------- 3. 枚举 USB 磁盘（硬过滤系统盘/固定盘；基础门槛 MinBaseGB） ----------------
Write-Step '正在检测已插入的 U盘 ...'
# 只取 BusType=USB 的物理磁盘 —— 硬过滤：系统盘、内置 NVMe/SATA 固定盘一律不列出（§2.5.3-2 双保险）
$usbDisks = @(Get-Disk | Where-Object { $_.BusType -eq 'USB' })
if ($usbDisks.Count -eq 0) {
    Die '未检测到 U盘。' '请插入容量 ≥8GB 的 U盘 后重新运行本脚本。'
}
# 候选 = 满足容量要求的 USB 磁盘；不达标的（读卡器/加密狗等小存储）提示后忽略
$candidates = @($usbDisks | Where-Object { $_.Size -ge ($Script:MinBaseGB * 1GB) })
foreach ($d in ($usbDisks | Where-Object { $_.Size -lt ($Script:MinBaseGB * 1GB) })) {
    Write-Host ("  已忽略磁盘 {0}（{1}，容量不足 {2} GB，非制作目标）" -f $d.Number, $d.FriendlyName, [math]::Round($d.Size / 1GB, 1)) -ForegroundColor DarkGray
}

Write-Host ""
if ($candidates.Count -eq 0) {
    Die "所有 USB 磁盘容量均不足 $Script:MinBaseGB GB。" "请更换容量 ≥${Script:MinBaseGB}GB（推荐 128GB）的 U盘 后重新运行；若还要装 Windows 镜像/多个 Agent，容量越大越好。"
} elseif ($upgradeMode) {
    # 升级模式：目标盘 = 检测到的数据分区所在物理盘（不再人工选盘，不清盘）
    $upLetter = $upgradeRoot.Substring(0, 1)
    $targetDisk = $null
    try {
        $upPart = Get-Partition -DriveLetter $upLetter -ErrorAction Stop
        $targetDisk = Get-Disk -Number $upPart.DiskNumber -ErrorAction Stop
    } catch {
        Die "无法定位 $upgradeRoot 对应的物理U盘。" "请重新插好U盘后重试；若反复失败，请重新运行并选「重新制作」。"
    }
    if ($targetDisk.BusType -ne 'USB' -or $targetDisk.Size -lt ($Script:MinBaseGB * 1GB)) {
        Die "升级目标定位异常（磁盘 $($targetDisk.Number): $($targetDisk.FriendlyName)）。" '请重新插好U盘后重试。'
    }
    Write-Ok ("升级目标已锁定: 磁盘 {0}  |  {1}  |  {2} GB（{3} 所在的U盘）" -f $targetDisk.Number, $targetDisk.FriendlyName, [math]::Round($targetDisk.Size / 1GB, 1), $upgradeRoot)
    # 1.7.3 防误清：成品盘识别只看入口文件（repair-on-*），手拷入口脚本到普通U盘会被误判为成品盘
    # → 升级模式强制要求目标盘存在 Ventoy 卷；否则后续 /I 全新安装会整盘重建、清掉用户数据
    if (-not (Get-Partition -DiskNumber $targetDisk.Number -ErrorAction SilentlyContinue |
              Get-Volume -ErrorAction SilentlyContinue |
              Where-Object { $_.FileSystemLabel -eq 'Ventoy' })) {
        Die "目标盘没有 Ventoy 卷，不是本项目成品U盘（可能只是拷入了入口脚本）。" '为防误清数据已中止。若确为本项目成品盘且改过卷标，请将数据分区卷标改回 Ventoy 后重试；若确实要重新制作此盘，请重新运行并选「重新制作」。'
    }
} elseif ($candidates.Count -eq 1) {
    # 唯一合格 U盘 → 自动选中，免除编号输入（防误写由下方整盘清空 YES 确认兜底，§2.5.3-2）
    $targetDisk = $candidates[0]
    $sizeGB = [math]::Round($targetDisk.Size / 1GB, 1)
    Write-Host ("检测到唯一合格 U盘，已自动选中：磁盘 {0}  |  {1}  |  {2} GB" -f $targetDisk.Number, $targetDisk.FriendlyName, $sizeGB) -ForegroundColor Green
} else {
    # 多只合格 U盘 → 必须人工指定（自动选择无从判断用户意图）
    Write-Host (Msg 'tip_multi_disk') -ForegroundColor White
    for ($k = 0; $k -lt $candidates.Count; $k++) {
        $d = $candidates[$k]
        $sizeGB = [math]::Round($d.Size / 1GB, 1)
        Write-Host ("  [{0}] 磁盘 {1}  |  {2}  |  {3} GB" -f ($k + 1), $d.Number, $d.FriendlyName, $sizeGB)
    }
    Write-Host ""
    $sel = Read-Host ((Msg 'ask_disk_num') -f $candidates.Count)
    $selNum = 0
    if (-not [int]::TryParse($sel, [ref]$selNum) -or $selNum -lt 1 -or $selNum -gt $candidates.Count) {
        Die (Msg 'err_bad_num') (Msg 'adv_bad_num')
    }
    $targetDisk = $candidates[$selNum - 1]
}
$sizeGB = [math]::Round($targetDisk.Size / 1GB, 1)

if ($targetDisk.Size -lt ($Script:MinBaseGB * 1GB)) {
    Die "所选 U盘 容量 ${sizeGB} GB，小于最低要求 $Script:MinBaseGB GB。" "请更换容量 ≥${Script:MinBaseGB}GB（推荐 128GB）的 U盘 后重新运行；若还要装 Windows 镜像/多个 Agent，容量越大越好。"
}

# ---------------- 4. 毁盘警告 + YES 确认（升级模式 → 绿色无损升级确认） ----------------
Write-Host ""
if ($upgradeMode) {
    Write-Host '================================================' -ForegroundColor Green
    Write-Host ((Msg 'box_up1') -f $targetDisk.Number, $targetDisk.FriendlyName, $sizeGB) -ForegroundColor Green
    Write-Host (Msg 'box_up2') -ForegroundColor Green
    Write-Host '================================================' -ForegroundColor Green
    Read-Host (Msg 'ask_upgrade_go') | Out-Null
} else {
    Write-Host '!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!' -ForegroundColor Red
    Write-Host (Msg 'warn_wipe1') -ForegroundColor Red
    Write-Host ((Msg 'warn_wipe2') -f $targetDisk.Number, $targetDisk.FriendlyName, $sizeGB) -ForegroundColor Red
    Write-Host (Msg 'warn_wipe3') -ForegroundColor Red
    Write-Host '!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!' -ForegroundColor Red
    $confirm = Read-Host (Msg 'ask_yes')
    if ($confirm -ne 'YES') { Write-Host (Msg 'tip_canceled'); exit 0 }
}

# ---------------- 5. Win ISO 选择（默认全选推荐，可跳过；升级模式跳过不动盘上镜像） ----------------
if ($upgradeMode) {
    Write-Ok '升级模式：Windows 镜像保持盘上现状（要重新下载请选「重新制作」）'
    $wantWin10 = $false; $wantWin11 = $false
} else {
    Write-Step 'Windows 安装镜像选择'
    Write-Host '制作器将从微软官方服务器下载 Windows 安装镜像（推荐，装机必备）。'
    Write-Host '  [1] Win10 + Win11 都下载（推荐）'
    Write-Host '  [2] 仅 Win11'
    Write-Host '  [3] 仅 Win10'
    Write-Host '  [4] 跳过（稍后可手动从微软官网下载拷入 U盘 ISO 目录）'
    $isoChoice = Read-Host '请选择（直接回车 = 1 推荐）'
    if ([string]::IsNullOrWhiteSpace($isoChoice)) { $isoChoice = '1' }
    $wantWin10 = ($isoChoice -in '1','3')
    $wantWin11 = ($isoChoice -in '1','2')
}

# ---------------- 5.5 Agent / Linux 镜像勾选（P-A A4）+ 容量动态复查 ----------------
# Codex 可用性由 manifest 驱动：清单含 codex 组件（url 非空）才列出；否则提示跳过且 agents.json 不记 codex 条目
$codexComponent = $null
foreach ($c in $manifest.components) { if ($c.name -eq 'codex' -and -not [string]::IsNullOrWhiteSpace($c.url)) { $codexComponent = $c; break } }
if (-not $codexComponent) { Write-Warn 'Codex CLI 暂不可用（发布清单未提供），本次制作已跳过，不影响其他组件。' }

# P-B：OpenClaw / Pi / 便携 Node 同样由 manifest 驱动显隐（§4.0；Node 仅作 [3]/[4] 的运行时，不单列勾选项）
$openclawComponent = $null; $piComponent = $null; $nodeComponent = $null
foreach ($c in $manifest.components) {
    if ([string]::IsNullOrWhiteSpace($c.url)) { continue }
    switch ($c.name) {
        'openclaw' { $openclawComponent = $c }
        'pi'       { $piComponent = $c }
        'node'     { $nodeComponent = $c }
    }
}
if (-not $openclawComponent) { Write-Warn 'OpenClaw 暂不可用（发布清单未提供），已跳过。' }
if (-not $piComponent)       { Write-Warn 'Pi 暂不可用（发布清单未提供），已跳过。' }
if (($openclawComponent -or $piComponent) -and -not $nodeComponent) {
    Write-Warn '便携 Node 运行时未提供，OpenClaw/Pi 将无法运行（如需使用请等待发布更新）。'
}

$DebianName   = 'debian-12.8.0-amd64-netinst.iso'
$DebianUrl    = 'https://cdimage.debian.org/cdimage/archive/12.8.0/amd64/iso-cd/debian-12.8.0-amd64-netinst.iso'   # 官方存档直链（点版本永久保留）
$DebianSha256 = '04396d12b0f377958a070c38a923c227832fa3b3e18ddc013936ecf492e9fbb3'                                     # 官方 SHA256SUMS 钉值
$DebianGB     = [math]::Round(0.65, 2)   # ~650MB

# Windows ISO 体积估算（用于容量复查；manifest 未列 win iso —— Fido 动态解析无法预知精确值，按 ~5.6GB/个估算）
$winIsoEstGB = 5.6
$codexEstGB  = [math]::Round($codexComponent.sizeBytes / 1GB, 2)
if ($codexEstGB -le 0) { $codexEstGB = 0.34 }   # 兜底估算（官方 codex.exe ~334MB）
$fwEstGB = 0.3   # 固件库 ~116MB 下载 / ~263MB 落盘（审计 M6）
# P-B：OpenClaw/Pi/Node 估算（manifest 尺寸为下载压缩体积，落盘后约 ×2.3；容量预算按解压后估算，另见 §4.0-0）
$openclawEstGB = [math]::Round(($openclawComponent.sizeBytes / 1GB) * 2.3, 2); if ($openclawEstGB -le 0) { $openclawEstGB = 0.38 }
$piEstGB       = [math]::Round(($piComponent.sizeBytes / 1GB) * 2.3, 2);       if ($piEstGB -le 0)       { $piEstGB = 0.09 }
$nodeEstGB     = [math]::Round(($nodeComponent.sizeBytes / 1GB) * 2.9, 2);      if ($nodeEstGB -le 0)     { $nodeEstGB = 0.11 }   # zip 解压率更高

if ($upgradeMode) {
    # 升级模式：勾选沿用盘上现状（Claude 为核心引擎始终更新；改选请走「重新制作」）
    $wantClaude   = $true
    $wantCodex    = ($null -ne $codexComponent    -and (Test-Path -LiteralPath (Join-Path $upgradeRoot 'bin\codex.exe')))
    $wantOpenclaw = ($null -ne $openclawComponent -and (Test-Path -LiteralPath (Join-Path $upgradeRoot 'bin\openclaw')))
    $wantPi       = ($null -ne $piComponent       -and (Test-Path -LiteralPath (Join-Path $upgradeRoot 'bin\pi')))
    $wantNode     = ($null -ne $nodeComponent     -and (Test-Path -LiteralPath (Join-Path $upgradeRoot 'bin\node')))
    $wantDebian   = (Test-Path -LiteralPath (Join-Path $upgradeRoot ("ISO\" + $DebianName)))
    Write-Ok ("升级沿用盘上勾选: Claude Code = 装 / Codex = {0} / OpenClaw = {1} / Pi = {2} / Node = {3} / Debian 12 = {4}（要改选请选重新制作）" -f `
        $(if ($wantCodex){'装'}else{'不装'}), $(if ($wantOpenclaw){'装'}else{'不装'}), `
        $(if ($wantPi){'装'}else{'不装'}), $(if ($wantNode){'装'}else{'不装'}), $(if ($wantDebian){'装'}else{'不装'}))
} else {
$agentSel = $null
while ($true) {
    Write-Host ''
    Write-Step 'AI 引擎与扩展镜像勾选（可多选，编号用空格/逗号分隔；直接回车 = 1）'
    Write-Host '  [1] Claude Code（维修/办公 AI 引擎，推荐）'
    if ($codexComponent) { Write-Host "  [2] Codex CLI（OpenAI 风格命令行助手，约 ${codexEstGB}GB）" }
    if ($openclawComponent) { Write-Host "  [3] OpenClaw（个人 AI 助理，约 ${openclawEstGB}GB，需 Node 运行时）" }
    if ($piComponent)       { Write-Host "  [4] Pi（轻量编码 agent，约 ${piEstGB}GB，需 Node 运行时）" }
    Write-Host "  [5] Linux 安装镜像 Debian 12 netinst（约 ${DebianGB}GB，装 Linux 用）"
    $raw = Read-Host '请输入编号'
    if ([string]::IsNullOrWhiteSpace($raw)) { $raw = '1' }
    # 中文逗号/空格分隔 → 去重；只接受当前可选项（1 / 2/3/4(仅可用时) / 5）
    $valid = @('1','5'); if ($codexComponent) { $valid += '2' }
    if ($openclawComponent) { $valid += '3' }; if ($piComponent) { $valid += '4' }
    $picks = @($raw -split '[，, ]+' | Where-Object { $_ } | Select-Object -Unique)
    $bad = @($picks | Where-Object { $_ -notin $valid })
    if ($bad.Count -gt 0) {
        Write-Warn "无效编号: $($bad -join ' ')（可选: $($valid -join ' / ')），请重新输入。"
        continue
    }
    $agentSel = $picks
    $wantClaude   = ($agentSel -contains '1')
    $wantCodex    = ($agentSel -contains '2')
    $wantOpenclaw = ($agentSel -contains '3')
    $wantPi       = ($agentSel -contains '4')
    $wantDebian   = ($agentSel -contains '5')

    # P-B §4.0-0：Node 运行时 —— 仅当勾选了 [3]/[4] 才提示安装（默认装；不装则两者无法运行）
    $wantNode = $false
    if (($wantOpenclaw -or $wantPi) -and $nodeComponent) {
        $ny = (Read-Host "检测到 OpenClaw/Pi 需要 Node 运行时（约 ${nodeEstGB}GB），是否一并安装？[Y/n]").Trim().ToLower()
        if ([string]::IsNullOrWhiteSpace($ny) -or $ny -eq 'y') { $wantNode = $true }
        else {
            Write-Warn '未安装 Node 运行时，OpenClaw/Pi 无法运行——已取消 OpenClaw/Pi 勾选（重跑制作命令可一并补装）。'
            $wantOpenclaw = $false; $wantPi = $false
        }
    }

    # —— 容量动态复查（P-A A4 第二段）：MinBaseGB + WinISO + Σ勾选项 ——
    $needGB = [double]$Script:MinBaseGB
    if ($wantWin10) { $needGB += $winIsoEstGB }
    if ($wantWin11) { $needGB += $winIsoEstGB }
    if ($wantCodex)    { $needGB += $codexEstGB }
    if ($wantOpenclaw) { $needGB += $openclawEstGB }
    if ($wantPi)       { $needGB += $piEstGB }
    if ($wantNode)     { $needGB += $nodeEstGB }
    if ($wantDebian)   { $needGB += $DebianGB }
    $needGB += $fwEstGB   # 固件库默认勾选（审计 M6；取消项不列——联网脱困核心）
    $needGB = [math]::Round($needGB, 1)
    if ($needGB -le $sizeGB) { break }

    # 不足 → 打印「建议取消项」（优先 Debian → Win ISO → codex → openclaw/pi/node），允许 继续/重选/退出
    Write-Warn "勾选后预计需要约 ${needGB}GB，所选 U盘（${sizeGB} GB）可能不足。建议取消（按优先级）："
    $tips = @()
    if ($wantDebian) { $tips += "取消 [5] Debian 12（省 ${DebianGB}GB）" }
    if ($wantWin10 -and $wantWin11) { $tips += "Windows 镜像只保留一个（省约 ${winIsoEstGB}GB）" }
    elseif ($wantWin10 -or $wantWin11) { $tips += "取消 Windows 镜像（省约 ${winIsoEstGB}GB）" }
    if ($wantCodex)    { $tips += "取消 [2] Codex CLI（省 ${codexEstGB}GB）" }
    if ($wantOpenclaw) { $tips += "取消 [3] OpenClaw（省 ${openclawEstGB}GB）" }
    if ($wantPi)       { $tips += "取消 [4] Pi（省 ${piEstGB}GB）" }
    $tips | ForEach-Object { Write-Host "    - $_" -ForegroundColor Yellow }
    $rc = (Read-Host '输入 C 继续（空间不足风险自负）/ R 重新勾选 / 其他任意键退出').Trim().ToUpper()
    if ($rc -eq 'C') { break }
    if ($rc -ne 'R') { Write-Host (Msg 'tip_canceled'); exit 0 }
    # R → 回到勾选循环
}
}
Write-Ok "勾选结果: Claude Code = $(if($wantClaude){'装'}else{'不装'}) / Codex = $(if($wantCodex){'装'}else{'不装'})$(if($codexComponent){''}else{'（不可用）'}) / OpenClaw = $(if($wantOpenclaw){'装'}else{'不装'})$(if($openclawComponent){''}else{'（不可用）'}) / Pi = $(if($wantPi){'装'}else{'不装'})$(if($piComponent){''}else{'（不可用）'}) / Node = $(if($wantNode){'装'}else{'不装'}) / Debian 12 = $(if($wantDebian){'装'}else{'不装'})"

# ---------------- 6. 准备工作目录并下载自产组件 ----------------
Write-Step '开始下载组件（支持断点续传 + 实时进度）...'
New-Item -ItemType Directory -Force -Path $Script:WorkDir | Out-Null
# 1.3.7：下载缓存保留（换盘重跑免重新下载）；30 天未见使用的缓存条目清掉，防 TEMP 撑爆
New-Item -ItemType Directory -Force -Path $Script:CacheDir | Out-Null
Get-ChildItem -LiteralPath $Script:CacheDir -Recurse -File -ErrorAction SilentlyContinue |
    Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-30) } |
    Remove-Item -Force -ErrorAction SilentlyContinue

# 本机暂存盘空间预检（1.3.7 两段式）：需容纳 Σ勾选下载包 + Σ解压树 + 余量；不足给人话
$dlEstGB = 0.24 * [int]$wantClaude + 0.15 * [int]($wantClaude -or $wantCodex) + 0.65 * [int]$wantDebian
if ($wantCodex -and $codexComponent)    { $dlEstGB += ($codexComponent.sizeBytes / 1GB) }
if ($wantOpenclaw -and $openclawComponent) { $dlEstGB += ($openclawComponent.sizeBytes / 1GB) }
if ($wantPi -and $piComponent)          { $dlEstGB += ($piComponent.sizeBytes / 1GB) }
if ($wantNode -and $nodeComponent)      { $dlEstGB += ($nodeComponent.sizeBytes / 1GB) }
$extractEstGB = $openclawEstGB * [int]$wantOpenclaw + $piEstGB * [int]$wantPi + $nodeEstGB * [int]$wantNode + 0.4 * [int]($wantClaude -or $wantCodex) + 0.02
$needLocalGB = [math]::Round($dlEstGB + $extractEstGB + 2, 1)   # +2GB 余量（Ventoy 解压/日志等）
$tempDrive = Get-PSDrive -Name ($env:TEMP.Substring(0, 1)) -ErrorAction SilentlyContinue
if ($tempDrive -and $tempDrive.Free -lt ($needLocalGB * 1GB)) {
    Die "本机系统盘（$($tempDrive.Name):）空间不足：制作需约 ${needLocalGB}GB 暂存（下载缓存 + 解压），当前仅剩 $([math]::Round($tempDrive.Free / 1GB, 1))GB。" '请清理系统盘（C 盘）临时文件后重试；下载缓存位于 %TEMP%\ai-repair-usb-maker\cache，30 天未用会自动清理。'
}
Write-Ok "本机暂存空间检查通过（预计需要约 ${needLocalGB}GB）"
$downloads = @{}   # name -> 本地路径

$selfMadeNames = @('ventoy', 'ai-repair-live', 'winpe', 'memtest86+')
foreach ($name in $selfMadeNames) {
    try {
        $c = Get-Component $name

        # —— 空 URL 分流 ——
        # ventoy：manifest 未发布托管 → 动态解析 Ventoy 官方直链（GitHub + 国内镜像兜底）
        # winpe / memtest86+：本项目自产组件尚未发布（P4.5 后填充）→ 警告跳过，不阻断制作
        if ([string]::IsNullOrWhiteSpace($c.url) -and $name -eq 'ventoy') {
            $url = $null
            foreach ($u in $Script:VentoyUrlCandidates) {
                try {
                    Invoke-WebRequest -Uri $u -Method Head -UseBasicParsing -TimeoutSec $Script:HttpTimeoutSec | Out-Null
                    $url = $u; break
                } catch { }
            }
            if (-not $url) { throw "Ventoy v$($Script:VentoyVersion) 官方直链与镜像均不可达" }
            $c.filename = $Script:VentoyAsset
            $c.sha256 = ''   # 官方包无固定哈希，跳过校验（来源 = github.com/ventoy 官方 Release）
            Write-Host ("  Ventoy 直链解析成功（v{0}，源: {1}）" -f $Script:VentoyVersion, ([uri]$url).Host) -ForegroundColor DarkGray
        } elseif ([string]::IsNullOrWhiteSpace($c.url)) {
            Write-Warn "组件 $($c.name)（$($c.filename)）尚未发布，本次制作跳过——不影响维修系统主体功能。"
            continue
        } else {
            $url = $c.url
        }

        $dest = Join-Path $Script:CacheDir $c.filename
        Get-FileVerifiedViaBits -Url $url -Dest $dest -Expected $c.sha256 -DisplayName "$($c.name) ($($c.filename))"
        $downloads[$name] = $dest
    } catch {
        Die "组件 $name 下载/校验失败。" "请检查网络后重新运行。详细原因: $($_.Exception.Message)"
    }
}

# ---------------- 6.5 场景③便携运行时：claude.exe + MinGit（可选组件，失败不阻断） ----------------
# U盘 bin\ 内置后，任意 Windows 双击 repair-on-windows.bat 免安装直跑；
# 任一下载失败只警告：双击入口自动回落在线安装（方案 5.3 降级链不变）。
# P-A A4：按勾选裁剪——claude 仅 [1] 勾选时下载；PortableGit 为 [1][2] 共用，任一勾选即安装
$Script:ClaudeExeLocal  = $null
$Script:ClaudeExeSha256 = ''
$MinGitLocal = $null
if ($wantClaude) {
    try {
        $claudeVer = (Get-WebTextWithRetry -Url "$($Script:ClaudeGcsBase)/stable" -TimeoutSec $Script:HttpTimeoutSec).Trim()
        $cm = (Get-WebTextWithRetry -Url "$($Script:ClaudeGcsBase)/$claudeVer/manifest.json" -TimeoutSec $Script:HttpTimeoutSec) | ConvertFrom-Json
        $Script:ClaudeExeSha256 = $cm.platforms.'win32-x64'.checksum
        if ([string]::IsNullOrWhiteSpace($Script:ClaudeExeSha256)) { throw 'manifest 缺少 win32-x64 checksum' }
        $claudeDir = Join-Path $Script:CacheDir 'portable-bin'
        New-Item -ItemType Directory -Force -Path $claudeDir | Out-Null
        Write-Host "  便携版 claude $claudeVer（win32-x64，约 236MB）..."
        $Script:ClaudeExeLocal = Join-Path $claudeDir 'claude.exe'
        Get-FileVerifiedViaBits -Url "$($Script:ClaudeGcsBase)/$claudeVer/win32-x64/claude.exe" -Dest $Script:ClaudeExeLocal -Expected $Script:ClaudeExeSha256 -DisplayName "claude.exe ($claudeVer)"
        $Script:ClaudePortableVer = $claudeVer   # 1.7.1：供 bin\claude-win.ver 跳拷比对
        Write-Ok "便携版 claude.exe 就绪（$claudeVer，官方 sha256 校验通过）"
    } catch {
        Write-Warn "便携版 claude.exe 获取失败（$($_.Exception.Message)）。不阻断制作——场景③双击入口将回落为在线安装。"
        $Script:ClaudeExeLocal = $null
    }
} else {
    Write-Host '  未勾选 Claude Code，跳过 claude.exe 下载。'
}
if ($wantClaude -or $wantCodex) {
    try {
        $pgDir = Join-Path $Script:CacheDir 'portable-bin'
        New-Item -ItemType Directory -Force -Path $pgDir | Out-Null
        Write-Host '  便携 Git（Bash 工具依赖，约 154MB）...'
        $MinGitLocal = Join-Path $pgDir 'PortableGit.zip'
        Get-FileVerifiedViaBits -Url $Script:PortableGitUrl -Dest $MinGitLocal -Expected $Script:PortableGitSha256 -DisplayName 'PortableGit-2.56.0.2-64-bit.zip'
        Write-Ok '便携 Git 就绪（2.56.0.2，自托管 sha256 校验通过）'
    } catch {
        Write-Warn "便携 Git 获取失败（$($_.Exception.Message)）。不阻断制作——目标电脑已装 Git 时不受影响，未装则 Bash 工具受限。"
        $MinGitLocal = $null
    }
} else {
    Write-Host '  未勾选任何 AI 引擎，跳过便携 Git 下载。'
}

# ---------------- 6.6 Codex CLI（P-A A4：勾选了 codex 才走；失败降级 installed=false） ----------------
$Script:CodexExeLocal = $null
if ($wantCodex -and $codexComponent) {
    try {
        Write-Host "  Codex CLI $($codexComponent.version)（约 $($codexComponent.sizeBytes / 1MB)MB）..."
        $Script:CodexExeLocal = Join-Path $Script:CacheDir $codexComponent.filename
        Get-FileVerifiedViaBits -Url $codexComponent.url -Dest $Script:CodexExeLocal -Expected $codexComponent.sha256 -DisplayName "$($codexComponent.name) ($($codexComponent.filename))"
        Write-Ok 'Codex CLI 就绪（发布侧 sha256 校验通过）'
    } catch {
        Write-Warn "Codex CLI 下载/校验失败（$($_.Exception.Message)）。不阻断制作——盘上将不装 Codex，启动器不显示其入口。"
        $Script:CodexExeLocal = $null
    }
}

# ---------------- 6.7 Debian 12 netinst（P-A A4：勾选了 Debian 才走；官方直链 + 官方钉值） ----------------
$DebianIsoLocal = $null
if ($wantDebian) {
    try {
        Write-Host "  Debian 12 netinst（$DebianName，官方 cdimage 存档直链，约 650MB）..."
        $DebianIsoLocal = Join-Path $Script:CacheDir $DebianName
        Get-FileVerifiedViaBits -Url $DebianUrl -Dest $DebianIsoLocal -Expected $DebianSha256 -DisplayName $DebianName
        Write-Ok 'Debian 12 netinst 就绪（官方 SHA256SUMS 钉值校验通过）'
    } catch {
        Write-Warn "Debian 12 镜像下载/校验失败（$($_.Exception.Message)）。不阻断制作——盘上将无 Linux 安装镜像。"
        $DebianIsoLocal = $null
    }
}

# ---------------- 6.8 OpenClaw / Pi / 便携 Node（P-B：勾选了才走；失败降级 installed=false） ----------------
$Script:NodeZipLocal = $null; $Script:OpenclawTarLocal = $null; $Script:PiTarLocal = $null
if ($wantNode -and $nodeComponent) {
    try {
        Write-Host "  便携 Node $($nodeComponent.version)（约 $($nodeComponent.sizeBytes / 1MB)MB zip，解压后约 ${nodeEstGB}GB）..."
        $Script:NodeZipLocal = Join-Path $Script:CacheDir $nodeComponent.filename
        Get-FileVerifiedViaBits -Url $nodeComponent.url -Dest $Script:NodeZipLocal -Expected $nodeComponent.sha256 -DisplayName "$($nodeComponent.name) ($($nodeComponent.filename))"
        Write-Ok '便携 Node 运行时就绪（官方 SHASUMS 钉值校验通过）'
    } catch {
        Write-Warn "便携 Node 下载/校验失败（$($_.Exception.Message)）。OpenClaw/Pi 将无法运行，但不阻断制作。"
        $Script:NodeZipLocal = $null
    }
}
if ($wantOpenclaw -and $openclawComponent) {
    try {
        Write-Host "  OpenClaw $($openclawComponent.version) 预装包（约 $($openclawComponent.sizeBytes / 1MB)MB tar.gz）..."
        $Script:OpenclawTarLocal = Join-Path $Script:CacheDir $openclawComponent.filename
        Get-FileVerifiedViaBits -Url $openclawComponent.url -Dest $Script:OpenclawTarLocal -Expected $openclawComponent.sha256 -DisplayName "$($openclawComponent.name) ($($openclawComponent.filename))"
        Write-Ok 'OpenClaw 预装包就绪（发布侧 sha256 校验通过）'
    } catch {
        Write-Warn "OpenClaw 下载/校验失败（$($_.Exception.Message)）。不阻断制作——启动器不显示其入口。"
        $Script:OpenclawTarLocal = $null
    }
}
if ($wantPi -and $piComponent) {
    try {
        Write-Host "  Pi $($piComponent.version) 预装包（约 $($piComponent.sizeBytes / 1MB)MB tar.gz）..."
        $Script:PiTarLocal = Join-Path $Script:CacheDir $piComponent.filename
        Get-FileVerifiedViaBits -Url $piComponent.url -Dest $Script:PiTarLocal -Expected $piComponent.sha256 -DisplayName "$($piComponent.name) ($($piComponent.filename))"
        Write-Ok 'Pi 预装包就绪（发布侧 sha256 校验通过）'
    } catch {
        Write-Warn "Pi 下载/校验失败（$($_.Exception.Message)）。不阻断制作——启动器不显示其入口。"
        $Script:PiTarLocal = $null
    }
}

# ---------------- 7. Win10/Win11 ISO：Fido 式官方动态解析 ----------------
# 实现说明（§2.5.3-4 / 风险表 Fido 行）：参考 Fido 项目思路（GPL-3.0，不内嵌其代码），
# 自行实现微软公开下载页的两步流程：① 请求 software-download 页面建立会话并提取
# 产品/会话参数 ② 用会话换取有时效的真实下载直链（文件始终从微软服务器下载，
# 本项目不分发微软任何字节）。微软可能随时调整页面结构 → 解析失败时给兜底指引。
function Get-MsIsoUrl([string]$ProductPageUrl, [string]$EditionKeyword) {
    # 第一步：建立会话，取下载页 HTML
    $session = $null
    $page = $null
    for ($i = 1; $i -le $Script:BitsMaxRetry; $i++) {
        try {
            $page = Invoke-WebRequest -Uri $ProductPageUrl -UseBasicParsing `
                -WebSession ([ref]$session).Value -TimeoutSec $Script:HttpTimeoutSec `
                -UserAgent 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)' -SessionVariable session
            break
        } catch {
            if ($i -eq $Script:BitsMaxRetry) { throw "无法访问微软下载页: $($_.Exception.Message)" }
            Start-Sleep -Seconds (2 * $i)
        }
    }
    # 第二步：从页面提取会话参数并换取直链。
    # TODO(K0/P8): 微软下载页结构以实测为准 —— 需抓取 product-edition id、
    # sku 换取接口（api/product/...）与最终 DownloadUrl。微软改页面结构时此处需同步更新，
    # 解析失败会走兜底提示，不影响其余组件制作。
    $html = $page.Content
    $m = [regex]::Match($html, 'option value="(?<id>\d+)"[^>]*>\s*' + [regex]::Escape($EditionKeyword))
    if (-not $m.Success) { throw '未能从微软下载页解析出版本选项（页面结构可能已变更）' }
    $productEditionId = $m.Groups['id'].Value

    $skuBody = @{ sessionId = [guid]::NewGuid().ToString(); productEditionId = $productEditionId; sku = ''; language = 'Chinese (Simplified)'; friendlyName = '' } | ConvertTo-Json
    # TODO(K0/P8): 上述请求字段名需对照微软实时接口实测修正（参考 Fido 思路自行实现）
    throw '微软直链接口字段待 K0/P8 实测确认（设计占位：禁止静默产出错误链接）'
}

$winIsoLocal = @{}
foreach ($win in @(@{key='win10'; flag=$wantWin10; name='Windows 10'}, @{key='win11'; flag=$wantWin11; name='Windows 11'})) {
    if (-not $win.flag) { continue }
    $c = $manifest.components | Where-Object { $_.name -eq $win.key } | Select-Object -First 1
    if ($null -eq $c) { Write-Warn "manifest 中无 $($win.key) 条目，跳过"; continue }
    Write-Host "    正在向微软服务器请求 $($win.name) 官方下载直链 ..."
    try {
        $url = Get-MsIsoUrl -ProductPageUrl $c.sourceUrl -EditionKeyword $c.editionKeyword
        $dest = Join-Path $Script:CacheDir $c.filename
        Get-FileVerifiedViaBits -Url $url -Dest $dest -Expected $c.sha256 -DisplayName "$($win.name) 官方 ISO"
        $winIsoLocal[$win.key] = $dest
    } catch {
        Write-Warn "获取 $($win.name) 官方下载链接失败: $($_.Exception.Message)"
        Write-Warn '兜底方案: 制作完成后可手动从微软官网下载 ISO，拷入 U盘 ISO 目录即可使用。'
        Write-Host '      微软官方下载: https://www.microsoft.com/zh-cn/software-download/' -ForegroundColor Yellow
    }
}

# 1.7.0 升级提速②：盘中同名镜像 sha256 = 发布侧钉值 → 跳过整文件重写（Live ISO 1.5GB 大头）
# 读校验 ~10-20 秒 vs 重写 3-13 分钟；对不上（含缺失）照常重写，不改变既有正确性
function Test-DestSameAsRelease([string]$SrcPath, [string]$DestDir, [string]$Expected) {
    if ([string]::IsNullOrEmpty($Expected)) { return $false }
    $dst = Join-Path $DestDir (Split-Path $SrcPath -Leaf)
    if (-not (Test-Path -LiteralPath $dst)) { return $false }
    Write-Host "    校验盘中已有 $(Split-Path $SrcPath -Leaf) ..."
    return ((Get-FileHash -LiteralPath $dst -Algorithm SHA256).Hash -eq $Expected)
}

# ---------------- 8. Ventoy 无人值守写入（1.7.3：解压移到跳刷判定之后，跳过刷写时不再白解压 30~60 秒） ----------------
$ventoyZip = $downloads['ventoy']
$ventoyDir = Join-Path $Script:WorkDir 'ventoy-extracted'

# 已装 Ventoy → /U 无损升级（数据分区文件与 ISO 全部保留）；未装 → /I 全新安装（重建分区，GPT + 盘尾保留）
$hasVentoy = [bool](Get-Partition -DiskNumber $targetDisk.Number -ErrorAction SilentlyContinue |
    Get-Volume -ErrorAction SilentlyContinue |
    Where-Object { $_.FileSystemLabel -eq 'Ventoy' })
if ($hasVentoy) {
    Write-Warn '检测到 U盘已安装 Ventoy → 执行无损升级（盘中已有文件与 ISO 将全部保留）'
    $ventoyArgs = "VTOYCLI /U /PhyDrive:$($targetDisk.Number)"
} else {
    $ventoyArgs = "VTOYCLI /I /PhyDrive:$($targetDisk.Number) /GPT /R:$($Script:VentoyReserveMB)"
}

# 1.7.0 升级提速①：盘上 ventoy_version 标记 = 本版 → 跳过 Ventoy2Disk 刷写（省 1~3 分钟）
# 标记由第 9 步挂载数据分区后写入（sh/ps1 双侧同名互认）；读不到（≤1.6.x 旧盘）→ 照常刷写
$ventoySkip = $false
if ($upgradeMode -and $hasVentoy -and (Test-Path -LiteralPath (Join-Path $upgradeRoot 'ventoy_version'))) {
    if (((Get-Content -LiteralPath (Join-Path $upgradeRoot 'ventoy_version') -Raw) -replace '\s', '') -eq $Script:VentoyVersion) {
        $ventoySkip = $true
    }
}
if ($ventoySkip) {
    Write-Ok "盘上 Ventoy 引导层已是 v$($Script:VentoyVersion)（版本一致，跳过刷写）"
} else {
# —— 实刷路径才解压（1.7.3：$ventoyExe 仅本分支内定义与使用）——
Write-Step '正在将 Ventoy 引导层写入 U盘...'
if (Test-Path $ventoyDir) { Remove-Item $ventoyDir -Recurse -Force }
Expand-WithProgress -Archive $ventoyZip -DestDir $ventoyDir -Label 'Ventoy'
$ventoyExe = Get-ChildItem -Path $ventoyDir -Recurse -Filter 'Ventoy2Disk.exe' | Select-Object -First 1
if ($null -eq $ventoyExe) { Die 'Ventoy 包内未找到 Ventoy2Disk.exe。' 'manifest 指向的 Ventoy 包可能损坏，请联系客服。' }

Write-Host "    执行: Ventoy2Disk.exe $ventoyArgs"
Write-Host '    正在写入引导层（请勿拔盘）...' -ForegroundColor DarkGray

# Ventoy CLI 无控制台输出：进度写 cli_percent.txt（0-100），结束写 cli_done.txt（0=成功 1=失败），均在运行目录
$exeDir     = $ventoyExe.DirectoryName
$cliPercent = Join-Path $exeDir 'cli_percent.txt'
$cliDone    = Join-Path $exeDir 'cli_done.txt'
Remove-Item $cliPercent, $cliDone -ErrorAction SilentlyContinue
$proc = Start-Process -FilePath $ventoyExe.FullName -ArgumentList $ventoyArgs -PassThru `
    -WindowStyle Hidden -WorkingDirectory $exeDir
$sw = [System.Diagnostics.Stopwatch]::StartNew()
while (-not $proc.HasExited -and -not (Test-Path $cliDone)) {
    Start-Sleep -Milliseconds 400
    $pct  = 0; $tmp = 0
    $raw  = if (Test-Path $cliPercent) { Get-Content $cliPercent -Raw -ErrorAction SilentlyContinue } else { '' }
    if ([int]::TryParse((" $raw" -replace '\D', ''), [ref]$tmp) -and $tmp -le 100) { $pct = $tmp }
    $barW = 24; $fill = [int]([math]::Floor($pct / 100.0 * $barW))
    $bar  = '#' * $fill + '.' * ($barW - $fill)
    Write-Host ("`r    [{0}] {1,3}%  已用时 {2:mm\分ss\秒} " -f $bar, $pct, $sw.Elapsed) -NoNewline
}
Write-Host ("`r    写入结束，用时 {0:mm\分ss\秒}        " -f $sw.Elapsed)

# 成功判定：官方约定 cli_done.txt 内容 0=成功；文件缺失时回退——全新安装看盘上是否出现 Ventoy 卷，升级看退出码
$ventoyOk = $false
if (Test-Path $cliDone) {
    $ventoyOk = ((Get-Content $cliDone -Raw -ErrorAction SilentlyContinue) -replace '\D', '' -eq '0')
} elseif ($hasVentoy) {
    $ventoyOk = ($proc.ExitCode -eq 0)   # 升级路径盘上本来就有 Ventoy 卷，不能拿卷标当证据
} else {
    Start-Sleep -Seconds 2
    $ventoyOk = [bool](Get-Partition -DiskNumber $targetDisk.Number -ErrorAction SilentlyContinue |
        Get-Volume -ErrorAction SilentlyContinue | Where-Object { $_.FileSystemLabel -eq 'Ventoy' })
}
if (-not $ventoyOk) {
    $doneTxt = if (Test-Path $cliDone) { (Get-Content $cliDone -Raw) } else { '缺失' }
    Get-Content (Join-Path $exeDir 'cli_log.txt') -ErrorAction SilentlyContinue | Select-Object -Last 10 |
        ForEach-Object { Write-Host "    | $_" -ForegroundColor DarkGray }
    Die "Ventoy 写入失败（cli_done=$($doneTxt.Trim())，退出码 $($proc.ExitCode)）。" '请重新插拔 U盘后重试；若反复失败请换一只 U盘。'
}
Write-Ok 'Ventoy 引导层写入完成'
}

# ---------------- 9. 挂载数据分区，拷入 ISO / ventoy.json / config 骨架 ----------------
Write-Step '正在拷入系统镜像与配置 ...'
Start-Sleep -Seconds 3   # 等分区刷新
$targetDisk | Update-Disk -ErrorAction SilentlyContinue

$dataPart = Get-Partition -DiskNumber $targetDisk.Number |
    Where-Object { $_.Type -ne 'Reserved' -and $_.Size -gt 1GB } |
    Sort-Object Size -Descending | Select-Object -First 1
if ($null -eq $dataPart) { Die '未找到 U盘 数据分区。' 'Ventoy 写入异常，请重新运行。' }
if (-not $dataPart.DriveLetter) {
    $freeLetter = (69..90 | ForEach-Object { [char]$_ } | Where-Object { -not (Get-PSDrive -Name $_ -ErrorAction SilentlyContinue) } | Select-Object -First 1)
    $dataPart | Set-Partition -NewDriveLetter $freeLetter
    $dataPart = Get-Partition -DiskNumber $targetDisk.Number -PartitionNumber $dataPart.PartitionNumber
}
$Script:UsbRoot = "$($dataPart.DriveLetter):\"
Write-Ok "数据分区已挂载: $Script:UsbRoot"

# 1.3.7 掉盘标识：Ventoy 已写完、盘符已定 → 在盘根写 nonce；掉盘重插后凭它与本机 cache\session-nonce 比对找回同一只盘
# （全新 /I 会清盘，故必须等 Ventoy 段结束、数据分区确定之后才写）
$Script:SessionNonce = [guid]::NewGuid().ToString('N')
try {
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [IO.File]::WriteAllText((Join-Path $Script:UsbRoot $Script:NonceFile), $Script:SessionNonce, $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $Script:CacheDir 'session-nonce'), $Script:SessionNonce, $utf8NoBom)
    # 1.7.0 升级提速①：引导层版本标记（与 sh 侧同名互认），下次升级版本一致则跳过刷引导
    [IO.File]::WriteAllText((Join-Path $Script:UsbRoot 'ventoy_version'), $Script:VentoyVersion, $utf8NoBom)
    # maker_version（与 sh 侧同名互认）：repair-on-*.ps1/sh 激活上报归因字段，缺则 unknown
    [IO.File]::WriteAllText((Join-Path $Script:UsbRoot 'maker_version'), $Script:ScriptVersion, $utf8NoBom)
} catch { Write-Warn "掉盘标识写入失败（$($_.Exception.Message)）——掉盘后将无法自动续拷，但制作不受影响。" }
Write-Host ''
Write-Host '    >>> 接下来开始向 U盘 写入文件，此步最慢（小文件多、U盘 写速有限），请勿拔盘 <<< ' -ForegroundColor Yellow

New-Item -ItemType Directory -Force -Path (Join-Path $Script:UsbRoot 'ISO') | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $Script:UsbRoot 'ventoy') | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $Script:UsbRoot 'config') | Out-Null

# 拷入自产 ISO（robocopy 百分比进度；仅拷实际下载到的组件，未发布的自动跳过；掉盘自动恢复+三振）
foreach ($name in $selfMadeNames) {
    if ($name -eq 'ventoy' -or -not $downloads.ContainsKey($name)) { continue }
    $src = $downloads[$name]
    if (Test-DestSameAsRelease $src (Join-Path $Script:UsbRoot 'ISO') (Get-Component $name).sha256) {
        Write-Ok "盘中 $(Split-Path $src -Leaf) 已是最新（跳过重写）"
        continue
    }
    Invoke-UsbCopy -Label "镜像 $name" -Action { Copy-FileWithProgress $src (Join-Path $Script:UsbRoot 'ISO') }
}
# 升级模式：清理旧版维修系统 ISO（新版已拷入；旧版留着白占 ~1.4GB）
if ($upgradeMode) {
    $liveNow = (Get-Component 'ai-repair-live').filename
    Get-ChildItem -LiteralPath (Join-Path $Script:UsbRoot 'ISO') -Filter 'AI-Repair-Live-v*.iso' -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -ne $liveNow } |
        ForEach-Object { Remove-Item -LiteralPath $_.FullName -Force; Write-Ok "已清理旧版维修系统: $($_.Name)" }
}
foreach ($k in $winIsoLocal.Keys) {
    $src = $winIsoLocal[$k]
    Invoke-UsbCopy -Label "Windows 镜像 $k" -Action { Copy-FileWithProgress $src (Join-Path $Script:UsbRoot 'ISO') }
}

# Debian 12 netinst（P-A A4：勾选且下载成功才拷入）
if ($DebianIsoLocal -and (Test-Path $DebianIsoLocal)) {
    $src = $DebianIsoLocal
    if (Test-DestSameAsRelease $src (Join-Path $Script:UsbRoot 'ISO') $DebianSha256) {
        Write-Ok "盘中 Debian 镜像已是最新（跳过重写）: $DebianName"
    } else {
        Invoke-UsbCopy -Label "Debian 镜像" -Action { Copy-FileWithProgress $src (Join-Path $Script:UsbRoot 'ISO') }
    }
    Write-Ok "已放入 Linux 安装镜像: $DebianName"
}

# ventoy.json：默认启动 AI-Repair-Live、菜单超时 3 秒、中文菜单别名（与 make-usb.sh 生成逻辑一致）
$liveFile = (Get-Component 'ai-repair-live').filename
# P-A A4：勾选 Debian 时增 "/ISO/<debian>" => "安装 Debian 12" 别名分支
$aliasList = @(
    @{ image = "/ISO/$liveFile"; alias = 'AI 电脑维修助手（推荐）' }
    @{ image = '/ISO/WinPE_x64.iso'; alias = 'WinPE 装机维护环境' }
    @{ image = '/ISO/MemTest86+.iso'; alias = 'MemTest86+ 内存检测' }
)
if ($DebianIsoLocal -and (Test-Path $DebianIsoLocal)) {
    $aliasList += @{ image = "/ISO/$DebianName"; alias = '安装 Debian 12' }
}
$ventoyJson = @{
    control = @(
        @{ VTOY_DEFAULT_MENU_MODE = '0' }
        @{ VTOY_MENU_TIMEOUT = '3' }
        @{ VTOY_MENU_LANGUAGE = 'zh_CN' }   # 启动菜单默认中文；菜单界面按 L 键可随时切换中/英文
        @{ VTOY_DEFAULT_IMAGE = "/ISO/$liveFile" }
    )
    boot_menu_alias = $aliasList
} | ConvertTo-Json -Depth 5
# 1.7.3：Set-Content -Encoding UTF8 在 PS5.1 必带 BOM，Ventoy 解析 ventoy.json 会异常；
# 与 sh 侧同为无 BOM 写入（同 nonce/ventoy_version 的 UTF8Encoding($false) 模式）
[IO.File]::WriteAllText((Join-Path $Script:UsbRoot 'ventoy\ventoy.json'), $ventoyJson, (New-Object System.Text.UTF8Encoding($false)))

# config 骨架：Claude Code 配置与凭证占位（§2.2.4，token 由用户首次使用时自行写入）
Set-Content -Path (Join-Path $Script:UsbRoot 'config\README.txt') -Encoding UTF8 -Value @"
AI 电脑维修 U盘 配置目录
- auth_token: 首次使用时由维修助手引导您创建，存放网关访问凭证
- 请勿手动删除本目录
"@
# 5.1 settings.conf（Windows 启动器硬依赖 ACTIVATE_URL/BALANCE_URL；bash 与 PS 逐行解析双兼容格式）
# 1.6.0：已存在即保留（现场配置/促销码不覆盖；升级与重跑均生效）
$settingsConf = Join-Path $Script:UsbRoot 'config\settings.conf'
if (Test-Path -LiteralPath $settingsConf) {
    Write-Ok '保留现有 config\settings.conf（现场配置不覆盖）'
} else {
    Set-Content -Path $settingsConf -Encoding ascii -Value @"
RECORD_MODE=customer
GATEWAY_BASE_URL=https://tokeneff.com
ACTIVATE_URL=https://tokeneff.com/api/usb/activate
BALANCE_URL=https://tokeneff.com/api/usb/balance
PROMO_CODE=
CONFIG_OVERRIDE=1
"@
}

# 离线固件库（N2，设计 §5.5）：默认勾选推荐组件；失败告警不阻断（降级语义）
# 审计 C1：Get-FileVerifiedViaBits 是 void（成功不返回、失败 throw），不能 `if (-not …)` 当布尔用
#          （恒真 → 成功也走失败分支，固件从不落地）——全脚本 12 处兄弟调用点均 try/catch 惯例
# 审计 I1：$ErrorActionPreference='Stop' 下任何 throw 会杀死整个制作器（违背"不影响制作"），
#          三段各自 try/catch 降级；缺 tar.exe 的 Win10<1803 先行降级（Expand :493 会 throw）
function Deploy-FirmwarePack {
    $entry = $manifest.firmwarePack
    if (-not $entry) { Write-Ok (Msg 'fw_skip_old'); return }
    $haveTar = [bool](Get-Command tar.exe -ErrorAction SilentlyContinue)
    if (-not $haveTar) { Write-Warn (Msg 'fw_fail_unpack'); return }
    $tmp  = Join-Path $Script:WorkDir 'firmware-pack.tar.gz'
    $xdir = Join-Path $Script:WorkDir 'fwpk'
    try {
        Get-FileVerifiedViaBits -Url $entry.url -Dest $tmp -Expected $entry.sha256 -DisplayName (Msg 'fw_label')
    } catch {
        Write-Warn (Msg 'fw_fail_dl')   # ——Live 端只用 ISO 内置固件（不影响制作）
        return
    }
    Remove-Item -Recurse -Force $xdir -ErrorAction SilentlyContinue
    try {
        Expand-WithProgress -Archive $tmp -DestDir $xdir -Label (Msg 'fw_label') -Lenient
    } catch {
        Write-Warn (Msg 'fw_fail_unpack')
        return
    }
    $src = Join-Path $xdir 'firmware-pack'
    if (-not (Test-Path $src)) { Write-Warn (Msg 'fw_fail_unpack'); return }   # -Lenient 吞个别条目失败：结构缺失兜底
    $dstRoot = Join-Path $Script:UsbRoot 'firmware'
    $changed = 0; $total = 0
    try {
        Get-ChildItem -Recurse -File $src |
            Where-Object { $_.Name -ne 'SHA256SUMS' } | ForEach-Object {
                $total++
                $rel = $_.FullName.Substring("$xdir\firmware-pack".Length).TrimStart('\')
                $dst = Join-Path $dstRoot $rel
                if ((Test-Path $dst) -and ((Get-FileHash $dst).Hash -eq (Get-FileHash $_.FullName).Hash)) { return }
                New-Item -ItemType Directory -Force (Split-Path $dst) | Out-Null
                Copy-Item $_.FullName $dst -Force
                $changed++
            }
    } catch {
        Write-Warn (Msg 'fw_fail_copy')   # 盘满/接触不良：中止拷入，不留半截继续（不影响制作）
        return
    }
    Remove-Item -Recurse -Force $xdir -ErrorAction SilentlyContinue   # 清解压树（审计 M1）
    Write-Ok ((Msg 'fw_done') -f "$changed/$total")
}
# 勾选（设计 §5.5 默认勾选）：y/n 默认 Y；ps1 无自动化参数，始终交互（实物 :555 同款模式）
$ans = (Read-Host (Msg 'fw_ask')).Trim()
if ($ans -notin 'n','N') { Deploy-FirmwarePack }

# 场景③ 在线维修入口（与 sh 侧投放清单一致：repair-on-windows.bat/.ps1 + AI-Workstation.bat
# + repair-on-linux.sh，与制作脚本同源同目录；
# WebClient 二进制下载，避免 Set-Content 给 bat 写入 BOM 导致 @echo off 失效）
# P-A A4：双入口投放（repair-on-windows.bat 与 AI-Workstation.bat 同内容，设计 §9-3）
foreach ($f in @('repair-on-windows.bat', 'repair-on-windows.ps1', 'AI-Workstation.bat', 'repair-on-linux.sh')) {
    try {
        $wc = New-Object System.Net.WebClient
        $wc.Headers.Add('User-Agent', "ai-repair-usb-maker/$Script:ScriptVersion")
        $dst = Join-Path $Script:UsbRoot $f
        # 1.7.5：同盘 .ai-part 暂存+原子改名——下载中断不再在真实文件名上留半截入口（对齐 sh usb_place_file）
        $part = "$dst.ai-part"
        try {
            $wc.DownloadFile('https://usb.tokeneff.com/maker/' + $f, $part)
            # ps1 须带 UTF-8 BOM（PS 5.1 无 BOM 按 GBK 读中文串会炸语法）；线上已带 BOM，此处补写双保险
            if ($f -like '*.ps1') {
                $txt = [IO.File]::ReadAllText($part, [Text.Encoding]::UTF8)
                [IO.File]::WriteAllText($part, $txt, [Text.UTF8Encoding]::new($true))
            }
            Move-Item -LiteralPath $part -Destination $dst -Force
        } catch {
            Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue
            throw
        }
        Write-Ok "已放入在线维修入口: $f"
    } catch {
        Write-Warn "$f 获取失败（下载/落盘）——在线维修入口缺失，不影响 U盘 启动维修。网络恢复后重新制作即可补上。"
    }
}

# 1.7.1 升级提速②：便携运行时同版本跳拷（盘上 bin\*.ver 标记 = 当前版本 → 跳过解压+重拷，
# 省约 390MB 盘写入；标记与 sh 侧同名互认，规则同 ventoy_version——仅升级模式生效，读不到即照常写）
function Test-RuntimeVerSkip([string]$MarkerRel, [string]$Expected, [string]$SpotRel) {
    if (-not $script:upgradeMode -or [string]::IsNullOrWhiteSpace($Expected)) { return $false }
    if (-not (Test-Path -LiteralPath (Join-Path $Script:UsbRoot $SpotRel))) { return $false }
    $m = Join-Path $Script:UsbRoot $MarkerRel
    if (-not (Test-Path -LiteralPath $m)) { return $false }
    return ((Get-Content -LiteralPath $m -Raw) -replace '\s', '') -eq ($Expected -replace '\s', '')
}
function Write-RuntimeVerMarker([string]$MarkerRel, [string]$Value) {
    try { [IO.File]::WriteAllText((Join-Path $Script:UsbRoot $MarkerRel), $Value, $utf8NoBom) } catch { }
}

# 场景③便携运行时 → U盘 bin\（claude.exe 直跑 + MinGit 提供 bash；失败已在上游警告跳过）
if ($Script:ClaudeExeLocal -and (Test-Path $Script:ClaudeExeLocal)) {
    New-Item -ItemType Directory -Force -Path (Join-Path $Script:UsbRoot 'bin') | Out-Null
    $src = $Script:ClaudeExeLocal
    if (Test-RuntimeVerSkip 'bin\claude-win.ver' $Script:ClaudePortableVer 'bin\claude.exe') {
        Write-Ok "盘上 claude.exe 已是 $($Script:ClaudePortableVer)（版本一致，跳过重拷）"
    } else {
        Invoke-UsbCopy -Label 'claude.exe' -Action { Copy-FileWithProgress $src (Join-Path $Script:UsbRoot 'bin') }
        Write-RuntimeVerMarker 'bin\claude-win.ver' $Script:ClaudePortableVer
        Write-Ok '便携版 claude.exe 已放入 U盘 bin\'
    }
}
if ($MinGitLocal -and (Test-Path $MinGitLocal)) {
    if (Test-RuntimeVerSkip 'bin\portablegit.ver' $Script:PortableGitVersion 'bin\PortableGit\bin\git.exe') {
        Write-Ok "盘上便携 Git 已是 v$($Script:PortableGitVersion)（版本一致，跳过解压与重拷）"
    } else {
    # 1.3.7 两段式：先解压到本机暂存（快、可重试），再整树拷入U盘（掉盘可恢复+对账）
    $gitExtract = Join-Path $Script:ExtractDir 'PortableGit'
    Write-Host '    解压便携 Git（本机暂存）...'
    try {
        if (Test-Path $gitExtract) { Remove-Item -Recurse -Force $gitExtract }
        Expand-WithProgress -Archive $MinGitLocal -DestDir $gitExtract -Label 'PortableGit'
        Invoke-UsbCopy -Label '便携 Git' -Action {
            Copy-TreeWithRecovery -Source $gitExtract -Dest (Join-Path $Script:UsbRoot 'bin\PortableGit') -Label 'PortableGit'
            Assert-TreeSynced -Source $gitExtract -Dest (Join-Path $Script:UsbRoot 'bin\PortableGit') -Label 'PortableGit' -EntryFiles @('bin\git.exe')
        }
        Write-RuntimeVerMarker 'bin\portablegit.ver' $Script:PortableGitVersion
        Write-Ok '便携 Git 已解压并拷入 U盘 bin\PortableGit'
    } catch {
        Write-Warn "便携 Git 落盘失败（$($_.Exception.Message)）。不阻断制作——目标电脑已装 Git 时不受影响，未装则 Bash 工具受限。"
    }
    }
}

# 办公助手人格（P-A A2/A4）：config\office\CLAUDE.md（勾选了 claude 才投放）
if ($wantClaude) {
    try {
        $officeDir = Join-Path $Script:UsbRoot 'config\office'
        New-Item -ItemType Directory -Force -Path $officeDir | Out-Null
        $wc = New-Object System.Net.WebClient
        $wc.Headers.Add('User-Agent', "ai-repair-usb-maker/$Script:ScriptVersion")
        $wc.DownloadFile('https://usb.tokeneff.com/maker/office-CLAUDE.md', (Join-Path $officeDir 'CLAUDE.md'))
        Write-Ok '已放入: config\office\CLAUDE.md（办公助手人格）'
    } catch { Write-Warn "office-CLAUDE.md 获取失败（$($_.Exception.Message)）。不影响制作——办公模式将以通用模式启动。" }
}

# 维修技能（6 个，与 Live ISO 内置同源）：config\claude-skills\<名>\SKILL.md（勾选了 claude 才投放；
# 启动器在维修会话启动时拷入临时 CLAUDE_CONFIG_DIR\skills\，见 Initialize-ClaudeConfigDir）
if ($wantClaude) {
    $skillsDir = Join-Path $Script:UsbRoot 'config\claude-skills'
    New-Item -ItemType Directory -Force -Path $skillsDir | Out-Null
    $wc = New-Object System.Net.WebClient
    $wc.Headers.Add('User-Agent', "ai-repair-usb-maker/$Script:ScriptVersion")
    $skillNames = @('systematic-debugging', 'verification-before-completion', 'smart-diagnosis',
                    'data-rescue', 'network-triage', 'reinstall-guardrail')
    $got = 0
    foreach ($n in $skillNames) {
        New-Item -ItemType Directory -Force -Path (Join-Path $skillsDir $n) | Out-Null
        try {
            $wc.DownloadFile("https://usb.tokeneff.com/maker/claude-skills/$n.md", (Join-Path $skillsDir "$n\SKILL.md"))
            $got++
        } catch { }
    }
    if ($got -gt 0) {
        Write-Ok "已放入: config\claude-skills\（维修技能 $got/6 个）"
    } else {
        Write-Warn 'claude-skills 获取失败（0/6）。不影响制作——维修会话将以无技能模式启动。'
    }
}

# Codex CLI 落盘（P-A A3/A4：bin\codex.exe + config\codex\config.toml）
$codexInstalledFinal = $false
if ($Script:CodexExeLocal -and (Test-Path $Script:CodexExeLocal)) {
    try {
        New-Item -ItemType Directory -Force -Path (Join-Path $Script:UsbRoot 'bin') | Out-Null
        $codexSrc = $Script:CodexExeLocal
        if (Test-RuntimeVerSkip 'bin\codex.ver' $codexComponent.version 'bin\codex.exe') {
            Write-Ok "盘上 codex.exe 已是 $($codexComponent.version)（版本一致，跳过重拷）"
        } else {
            Invoke-UsbCopy -Label 'Codex CLI' -Action { Copy-FileWithProgress $codexSrc (Join-Path $Script:UsbRoot 'bin') 'codex.exe' }
            Write-RuntimeVerMarker 'bin\codex.ver' $codexComponent.version
        }
        $codexCfgDir = Join-Path $Script:UsbRoot 'config\codex'
        New-Item -ItemType Directory -Force -Path $codexCfgDir | Out-Null
        $configToml = @'
# Codex CLI 配置（制作器生成；AI 维修U盘 P-A）
model_provider = "tokeneff"
model = "glm-5.2"

[model_providers.tokeneff]
name = "tokeneff gateway"
base_url = "https://tokeneff.com/v1"
env_key = "TOKENEFF_API_KEY"
wire_api = "responses"
'@
        [IO.File]::WriteAllText((Join-Path $codexCfgDir 'config.toml'), $configToml)
        $codexInstalledFinal = $true
        Write-Ok '已放入: bin\codex.exe + config\codex\config.toml'
    } catch {
        Write-Warn "Codex 落盘失败（$($_.Exception.Message)）。不阻断制作——启动器将不显示 Codex 入口。"
        $codexInstalledFinal = $false
    }
}

# 便携 Node / OpenClaw / Pi 落盘（P-B §3.3-3.5：bin\node\ + bin\openclaw\ + bin\pi\）
# tar.gz 解包用系统自带 bsdtar（Win10 1803+ 的 C:\Windows\System32\tar.exe）；缺失则该项降级不阻断
$nodeInstalledFinal = $false; $openclawInstalledFinal = $false; $piInstalledFinal = $false
$haveTar = [bool](Get-Command tar.exe -ErrorAction SilentlyContinue)
if (-not $haveTar) { Write-Warn '系统缺少 tar.exe（需 Win10 1803+），OpenClaw/Pi 无法解包，本次跳过（不阻断制作）。' }
if ($Script:NodeZipLocal -and (Test-Path $Script:NodeZipLocal)) {
    # 1.7.4 同版本跳拷补漏：1.7.1 只做了 claude-win/portablegit/codex，Node/OpenClaw/Pi 漏网
    if (Test-RuntimeVerSkip 'bin\node.ver' $nodeComponent.version 'bin\node\node.exe') {
        $nodeInstalledFinal = $true
        Write-Ok "盘上 bin\node 已是 $($nodeComponent.version)（版本一致，跳过解压与重拷）"
    } else {
    try {
        # 1.3.7 两段式：解压到本机暂存 → 定位内层目录 → 整树拷入U盘（禁止跨卷 Move；掉盘可恢复+对账）
        Write-Host '  解压便携 Node（本机暂存）...'
        $nodeStaging = Join-Path $Script:ExtractDir 'node'
        if (Test-Path $nodeStaging) { Remove-Item -Recurse -Force $nodeStaging }
        Expand-WithProgress -Archive $Script:NodeZipLocal -DestDir $nodeStaging -Label '便携 Node'
        $inner = Get-ChildItem -Directory $nodeStaging | Select-Object -First 1
        if (-not $inner -or -not (Test-Path (Join-Path $inner.FullName 'node.exe'))) { throw 'zip 内未找到 node.exe' }
        $nodeSrc = $inner.FullName
        Invoke-UsbCopy -Label '便携 Node' -Action {
            Copy-TreeWithRecovery -Source $nodeSrc -Dest (Join-Path $Script:UsbRoot 'bin\node') -Label '便携 Node'
            Assert-TreeSynced -Source $nodeSrc -Dest (Join-Path $Script:UsbRoot 'bin\node') -Label '便携 Node' -EntryFiles @('node.exe')
        }
        Write-RuntimeVerMarker 'bin\node.ver' $nodeComponent.version
        $nodeInstalledFinal = $true
        Write-Ok '已落盘: bin\node\（便携 Node 运行时）'
    } catch {
        Write-Warn "便携 Node 落盘失败（$($_.Exception.Message)）。OpenClaw/Pi 将无法运行，不阻断制作。"
        $nodeInstalledFinal = $false
    }
    }
}
if ($Script:OpenclawTarLocal -and (Test-Path $Script:OpenclawTarLocal) -and $haveTar) {
    # 1.7.4 同版本跳拷补漏（同 Node）
    if (Test-RuntimeVerSkip 'bin\openclaw.ver' $openclawComponent.version 'bin\openclaw\node_modules\openclaw\openclaw.mjs') {
        $openclawInstalledFinal = $true
        Write-Ok "盘上 bin\openclaw 已是 $($openclawComponent.version)（版本一致，跳过解包与重拷）"
    } else {
    try {
        # 1.3.7 两段式：解包到本机暂存再整树拷入；tar 内为 node_modules\ 顶层，exFAT 无 symlink，预装包已 --dereference 烤平
        Write-Host '  解包 OpenClaw 预装包（本机暂存）...'
        $ocStaging = Join-Path $Script:ExtractDir 'openclaw'
        if (Test-Path $ocStaging) { Remove-Item -Recurse -Force $ocStaging }
        Expand-WithProgress -Archive $Script:OpenclawTarLocal -DestDir $ocStaging -Label 'OpenClaw' -TarOnly -Lenient
        if (-not (Test-Path (Join-Path $ocStaging 'node_modules\openclaw\openclaw.mjs'))) { throw '暂存入口 node_modules\openclaw\openclaw.mjs 缺失' }
        Invoke-UsbCopy -Label 'OpenClaw' -Action {
            Copy-TreeWithRecovery -Source $ocStaging -Dest (Join-Path $Script:UsbRoot 'bin\openclaw') -Label 'OpenClaw'
            Assert-TreeSynced -Source $ocStaging -Dest (Join-Path $Script:UsbRoot 'bin\openclaw') -Label 'OpenClaw' -EntryFiles @('node_modules\openclaw\openclaw.mjs')
        }
        Write-RuntimeVerMarker 'bin\openclaw.ver' $openclawComponent.version
        $openclawInstalledFinal = $true
        Write-Ok '已落盘: bin\openclaw\（OpenClaw，入口 node_modules\openclaw\openclaw.mjs）'
    } catch {
        Write-Warn "OpenClaw 落盘失败（$($_.Exception.Message)）。不阻断制作——启动器不显示其入口。"
        $openclawInstalledFinal = $false
    }
    }
}
if ($Script:PiTarLocal -and (Test-Path $Script:PiTarLocal) -and $haveTar) {
    # 1.7.4 同版本跳拷补漏（同 Node）
    if (Test-RuntimeVerSkip 'bin\pi.ver' $piComponent.version 'bin\pi\node_modules\@mariozechner\pi-coding-agent\dist\cli.js') {
        $piInstalledFinal = $true
        Write-Ok "盘上 bin\pi 已是 $($piComponent.version)（版本一致，跳过解包与重拷）"
    } else {
    try {
        Write-Host '  解包 Pi 预装包（本机暂存）...'
        $piStaging = Join-Path $Script:ExtractDir 'pi'
        if (Test-Path $piStaging) { Remove-Item -Recurse -Force $piStaging }
        Expand-WithProgress -Archive $Script:PiTarLocal -DestDir $piStaging -Label 'Pi' -TarOnly -Lenient
        $piEntry = 'node_modules\@mariozechner\pi-coding-agent\dist\cli.js'
        if (-not (Test-Path (Join-Path $piStaging $piEntry))) { throw "暂存入口 $piEntry 缺失" }
        Invoke-UsbCopy -Label 'Pi' -Action {
            Copy-TreeWithRecovery -Source $piStaging -Dest (Join-Path $Script:UsbRoot 'bin\pi') -Label 'Pi'
            Assert-TreeSynced -Source $piStaging -Dest (Join-Path $Script:UsbRoot 'bin\pi') -Label 'Pi' -EntryFiles @('node_modules\@mariozechner\pi-coding-agent\dist\cli.js')
        }
        Write-RuntimeVerMarker 'bin\pi.ver' $piComponent.version
        $piInstalledFinal = $true
        Write-Ok '已落盘: bin\pi\（Pi，入口 node_modules\@mariozechner\pi-coding-agent\dist\cli.js）'
    } catch {
        Write-Warn "Pi 落盘失败（$($_.Exception.Message)）。不阻断制作——启动器不显示其入口。"
        $piInstalledFinal = $false
    }
    }
}

# 断盘哨兵（1.3.7 改造）：config 不可访问=掉盘 → 走恢复路径找回同一只盘续拷（已写入部分全部保留）
if (-not (Test-Path (Join-Path $Script:UsbRoot 'config'))) {
    Wait-UsbReturn | Out-Null
}

# 制作时签发 USB token（可选步骤：邮箱验证 → 写 config\auth_token；可跳过，失败不阻塞）
Initialize-UsbToken -Root $Script:UsbRoot

# agents.json / isos.json（P-A A4：挂载后生成，启动器据此显隐入口）
# 语义（与设计 §4.0 对齐）：
#   installed=true                          → 启动器列出并启动
#   userDeclined=true（制作时明确不装）      → 启动器灰色行「未安装，可补装」
#   installed=false 且 userDeclined=false   → 下载失败降级，启动器隐藏（claude 则回落在线安装）
$agentsObj = [ordered]@{}
$agentsObj['claude'] = [ordered]@{
    installed    = [bool]($Script:ClaudeExeLocal -and (Test-Path $Script:ClaudeExeLocal))
    userDeclined = (-not $wantClaude)
}
if ($codexComponent) {
    $agentsObj['codex'] = [ordered]@{
        installed    = $codexInstalledFinal
        userDeclined = (-not $wantCodex)
    }
}
# P-B：OpenClaw / Pi / Node 勾选语义同上；node 非「引擎」但启动器需据此决定是否PATH前置 bin\node
if ($openclawComponent) {
    $agentsObj['openclaw'] = [ordered]@{
        installed    = $openclawInstalledFinal
        userDeclined = (-not $wantOpenclaw)
        version      = [string]$openclawComponent.version
    }
}
if ($piComponent) {
    $agentsObj['pi'] = [ordered]@{
        installed    = $piInstalledFinal
        userDeclined = (-not $wantPi)
        version      = [string]$piComponent.version
    }
}
if ($nodeComponent) {
    $agentsObj['node'] = [ordered]@{
        installed    = $nodeInstalledFinal
        userDeclined = (-not $wantNode)
        version      = [string]$nodeComponent.version
    }
}
$isosObj = [ordered]@{}
if ($DebianIsoLocal -and (Test-Path $DebianIsoLocal)) {
    $isosObj['debian'] = [ordered]@{
        filename = $DebianName
        sha256   = $DebianSha256
        source   = $DebianUrl
    }
}
try {
    # 1.3.7 原子写：先写同目录 tmp 再原子替换（掉盘发生在两步之间不会留下半截 agents.json；tmp 覆盖写不额外清理）
    $agentsTmp = Join-Path $Script:UsbRoot 'config\agents.json.tmp'
    [IO.File]::WriteAllText($agentsTmp, ($agentsObj | ConvertTo-Json -Depth 4))
    Move-Item -LiteralPath $agentsTmp -Destination (Join-Path $Script:UsbRoot 'config\agents.json') -Force
    # isos.json 无 installed 状态语义（豁免原子写）
    [IO.File]::WriteAllText((Join-Path $Script:UsbRoot 'config\isos.json'), ($isosObj | ConvertTo-Json -Depth 4))
    Write-Ok '已写入: config\agents.json + config\isos.json（AI 引擎勾选记录）'
} catch { Write-Warn "agents.json/isos.json 写入失败（$($_.Exception.Message)）。不影响启动，但启动器菜单将不显示 Codex 项。" }

Write-Ok '镜像与配置拷入完成'

# ---------------- 10. 逐文件 SHA256 复核（盘上文件重读校验，§2.5.3-6） ----------------
Write-Step '正在做最终校验 ...'
Write-Host '    正在等待杀毒软件扫描完成，可能需要几分钟，请勿拔盘 ...' -ForegroundColor DarkGray
foreach ($name in $selfMadeNames) {
    $c = Get-Component $name
    if ($name -eq 'ventoy') { continue }             # ventoy 包本身已解压写入，不重复校验
    if (-not $downloads.ContainsKey($name)) { continue }   # 未发布组件（winpe/memtest86+）未拷入，跳过
    Test-FileSha256 -Path (Join-Path $Script:UsbRoot ('ISO\' + $c.filename)) -Expected $c.sha256 -DisplayName $c.filename
}
foreach ($k in $winIsoLocal.Keys) {
    $c = $manifest.components | Where-Object { $_.name -eq $k } | Select-Object -First 1
    Test-FileSha256 -Path (Join-Path $Script:UsbRoot ('ISO\' + $c.filename)) -Expected $c.sha256 -DisplayName $c.filename
}
# 便携版 claude.exe 盘上重读复核（拷贝过程损坏会导致目标电脑静默回落在线安装，务必校验）
if ($Script:ClaudeExeLocal -and (Test-Path (Join-Path $Script:UsbRoot 'bin\claude.exe'))) {
    Test-FileSha256 -Path (Join-Path $Script:UsbRoot 'bin\claude.exe') -Expected $Script:ClaudeExeSha256 -DisplayName 'bin\claude.exe'
}
# Codex 盘上复核（P-A A4：勾选且已落盘才校验；未勾选不得因缺失报错）
if ($codexInstalledFinal) {
    Test-FileSha256 -Path (Join-Path $Script:UsbRoot 'bin\codex.exe') -Expected $codexComponent.sha256 -DisplayName 'bin\codex.exe'
    if (-not (Test-Path (Join-Path $Script:UsbRoot 'config\codex\config.toml'))) { Die 'config\codex\config.toml 缺失。' '请重新运行制作器。' }
}
# Debian 盘上复核（P-A A4：勾选且已拷入才校验）
if ($DebianIsoLocal -and (Test-Path (Join-Path $Script:UsbRoot ('ISO\' + $DebianName)))) {
    Test-FileSha256 -Path (Join-Path $Script:UsbRoot ('ISO\' + $DebianName)) -Expected $DebianSha256 -DisplayName $DebianName
}
# Node / OpenClaw / Pi 盘上复核（P-B：勾选且已落盘才校验；解压产物无法整树 sha，校验关键入口存在性）
if ($nodeInstalledFinal -and -not (Test-Path (Join-Path $Script:UsbRoot 'bin\node\node.exe'))) { Die 'bin\node\node.exe 缺失。' '请重新运行制作器。' }
if ($openclawInstalledFinal -and -not (Test-Path (Join-Path $Script:UsbRoot 'bin\openclaw\node_modules\openclaw\openclaw.mjs'))) { Die 'bin\openclaw 入口缺失。' '请重新运行制作器。' }
if ($piInstalledFinal -and -not (Test-Path (Join-Path $Script:UsbRoot 'bin\pi\node_modules\@mariozechner\pi-coding-agent\dist\cli.js'))) { Die 'bin\pi 入口缺失。' '请重新运行制作器。' }

# ---------------- 11. 完成 ----------------
# 1.3.7：清一次性解压暂存；下载缓存保留（下次/换盘重跑免重新下载，30 天未用自动清理）
Remove-Item -LiteralPath $Script:ExtractDir -Recurse -Force -ErrorAction SilentlyContinue
Show-StepTimingSummary
Write-Host ""
Write-Host '===============================================' -ForegroundColor Green
if ($upgradeMode) {
    Write-Host '  无损升级完成！盘中文件、凭证、配置均已保留。' -ForegroundColor Green
} else {
    Write-Host '  制作完成，可以拔下使用了！' -ForegroundColor Green
}
Write-Host '===============================================' -ForegroundColor Green
Write-Host ''
Write-Host '使用方法: 将 U盘 插入需要维修的电脑 → 开机按启动菜单键(F12/F9/Esc) → 选择 U盘 启动'
if (Test-Path (Join-Path $Script:UsbRoot 'AI-Workstation.bat')) {
    if (Test-Path (Join-Path $Script:UsbRoot 'bin\claude.exe')) {
        Write-Host '电脑还能进 Windows 时: 双击 U盘 根目录 AI-Workstation.bat（或 repair-on-windows.bat），即可在 Windows 内维修 / 办公助手（免安装直跑，无需重启）'
    } else {
        Write-Host '电脑还能进 Windows 时: 双击 U盘 根目录 AI-Workstation.bat（或 repair-on-windows.bat），即可在线维修（首次将在线安装 claude）'
    }
    if ($codexInstalledFinal) { Write-Host '模式菜单内可用 Codex CLI（OpenAI 风格命令行助手）' }
}
if (Test-Path (Join-Path $Script:UsbRoot 'repair-on-linux.sh')) {
    if (Test-Path (Join-Path $Script:UsbRoot 'bin\claude-linux')) {
        Write-Host '电脑还能进 Linux 时: 打开终端，cd 到U盘目录运行 bash repair-on-linux.sh，即可在 Linux 内在线维修/办公（免安装直跑，无需重启）'
    } else {
        Write-Host '电脑还能进 Linux 时: 打开终端，cd 到U盘目录运行 bash repair-on-linux.sh（首次将在线下载 Linux 版 claude）'
    }
}
if ($DebianIsoLocal -and (Test-Path (Join-Path $Script:UsbRoot ('ISO\' + $DebianName)))) {
    Write-Host '已附带 Debian 12 netinst: U盘 启动菜单选择「安装 Debian 12」即可装 Linux'
}
if ($wantWin10 -or $wantWin11) {
    if ($winIsoLocal.Count -lt ([int]$wantWin10 + [int]$wantWin11)) {
        Write-Warn '部分 Windows 镜像未能自动下载，请从微软官网手动下载后拷入 U盘 ISO 目录。'
    }
}
Write-Host ''
$eject = Read-Host '是否现在安全弹出 U盘？（y/N）'
if ($eject -eq 'y' -or $eject -eq 'Y') {
    try {
        $vol = Get-Volume -DriveLetter $dataPart.DriveLetter
        $vol | Get-Partition | Get-Disk | Set-Disk -IsOffline $true
        Write-Ok 'U盘 已安全弹出，可以拔下。'
    } catch { Write-Warn '自动弹出失败，请使用系统托盘「安全删除硬件」手动弹出。' }
}
Read-Host '按回车键退出'
