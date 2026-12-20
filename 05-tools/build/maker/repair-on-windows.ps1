# repair-on-windows.ps1 版本: 0.6.0  (AI 电脑维修 U盘 · 场景③ Windows 在线维修启动器)
# =====================================================================
# 创建日期: 2026-10-13
# 0.5.6（critic 审计修复）：POST 补 X-Requested-With（portal CSRF，配合服务端 /api/usb/* 豁免）；
#        Pi/Claude 启动前清宿主机残留 ANTHROPIC_API_KEY/OAUTH_TOKEN（双凭证残留下脏 x-api-key 会
#        打到网关，mock 实证）；Pi 钉死 --provider tokeneff --model glm-5.2；403 激活分支文案中性化
#        并透出服务端 detail（后端 suspended 实际返 403 而非设计契约 423，detail 可精确定位）
# 版本: 0.4.0（0.2.0 + 模式菜单先于提权：维修模式按需 UAC / 办公助手模式免提权 /
#        Codex CLI 入口按 agents.json 显隐；多Agent工作站 P-A A2）
# 0.4.0（P-B）：+OpenClaw / Pi 入口（便携 Node 运行时 + 自包含预装包，入口直启 node cli；状态目录重定向 U盘）
#        0.2.0（0.1.0 + 便携模式：U盘 bin\claude.exe 优先直跑、免安装；缺失/损坏回落在线安装）
#        0.1.0（W1 骨架 + W2 激活/余额/验证接入，RDD 需求表 R1-R41）
# 状态: 草稿（待 K1a 真机验收；网关 /api/usb/* 按 5.4 契约编码，未上线前靠 mock 驱动）
# 兼容: PowerShell 5.1+（Win10/Win11 自带，不依赖第三方模块）
# 设计依据: 技术方案_AI电脑维修U盘_场景三Windows在线维修新增功能_20261013.md V1.2
#           功能 1/3/4、5.1 settings.conf、5.3 安装失败降级链、5.4 API 契约、5.5 激活接入
#           技术方案_U盘便携多Agent工作站_v1.2_20261015.md §6（启动器多模式）
# 用法: 双击同目录 repair-on-windows.bat（不自动提权，由模式菜单按需触发），或直接运行本 ps1
# =====================================================================

#requires -Version 5.1
param(
    # 防提权循环标记：自提升重入时携带；也用于绕过模式菜单直接进维修流程
    [switch]$Elevated,
    # 0.5.0：自更新完成后重启时携带，避免新进程再次拉 manifest（已刚更新完）
    [switch]$NoUpdate
)

# ---------------- 全局常量（集中定义，改这里即可） ----------------
$Script:ScriptVersion   = '0.6.0'
$Script:HttpTimeoutSec  = 30        # API 请求超时
$Script:NetMaxRetry     = 3         # 网关请求总尝试次数（首次 + 重试 2 次，方案 5.3）
$Script:InstallMaxRetry = 3         # claude 安装总尝试次数（首次 + 重试 2 次，间隔 10s）
$Script:TempRoot        = Join-Path $env:TEMP 'ai-repair'          # 临时工作副本根（%TEMP%\ai-repair\）
$Script:TempClaudeDir   = Join-Path $Script:TempRoot 'claude'      # CLAUDE_CONFIG_DIR 指向（R27）
$Script:ClaudeInstallUrl = 'https://claude.ai/install.ps1'         # 官方安装器唯一渠道（供应链红线）
$Script:UpdateManifestUrl = 'https://usb.tokeneff.com/maker/manifest.json'  # 唯一版本源（0.5.0 分层更新）
$Script:UpgradeUrlFile  = 'upgrade-url.txt'                        # U盘根预置升级入口文件（方案 6.4 软着陆）
$Script:DefaultGatewayBase = 'https://tokeneff.com'

$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'

# ---------------- 工具函数（风格沿用 usb-v1.0.ps1） ----------------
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
# 表格式契约（smoke 深度感知解析互锁）：每行一键 'key' = 'value'，值内不含 '{' / '}'（参数占位符 {0} 除外）；
# en 值避免撇号（Don't → Do not）；ps1 占位符用 {0} 格式（调用方 -f），与 sh 侧 %s 语义同、写法异。
# 主干覆盖纪律（设计 §4）：菜单/提示/错误/确认全入表；状态流水（Write-Ok 进度类）保留中文不入表。
$Script:Msg = @{
    zh = @{
        'lbl_warn' = '警告'
        'lbl_fail' = '失败'
        'tip_advice' = '建议'
        'tip_pause_exit' = '按回车键退出'
        'tip_pause_back' = '按回车键返回'
        'menu_pick' = '请输入编号'
        'ask_email' = '邮箱地址'
        'ask_promo_d1' = '推广码（直接回车使用默认值 '
        'ask_promo_d2' = '）'
        'ask_promo_s' = '推广码（可留空直接回车跳过）'
        'ask_code' = '请输入收到的 6 位验证码（直接回车放弃）'
        'ban_title' = '  AI 电脑维修U盘 · Windows 在线维修（场景③）'
        'ban_ver' = '  启动器版本: '
        'ban_site' = '  官方发布页: https://tokeneff.com/usb'
        'off_1' = ' 兜底方案：请用此U盘重启电脑进入维修系统（场景②离线维修），'
        'off_2' = ' 开机按启动菜单键(F12/F9/Esc)选择 U盘 启动，'
        'off_3' = ' 无需在 Windows 内安装任何软件，也不依赖网络网关。'
        'tip_upgrade1' = '    升级 / 购买入口: '
        'tip_upgrade2' = '    升级 / 购买入口: https://tokeneff.com （U盘未预置升级 URL 文件）'
        'tip_after_upgrade' = '    升级套餐后即可继续使用，无任何隐性降速。'
        'warn_exhausted' = '本周免费额度已用完。'
        'warn_low' = '本周额度已不足 10%（剩余 {0} token），请合理安排使用或提前升级。'
        'warn_low_gate' = '本周额度已不足 10%（剩余 {0} token），请合理安排使用。'
        'warn_exhausted_repair' = '本周免费额度已用完，无法进入维修会话。'
        'warn_exhausted_office' = '本周免费额度已用完，无法进入办公助手会话。'
        'warn_exhausted_code' = '本周免费额度已用完，无法进入编码会话。'
        'warn_pipe_admin' = '当前以管道方式运行，无法自动提权，本次仅允许只读诊断类任务。'
        'warn_uac_ask' = '维修操作需要管理员权限，正在请求提权（UAC 弹窗请点「是」）...'
        'warn_uac_cancel' = '用户取消了管理员授权 —— 本次仅允许只读诊断类任务。'
        'warn_repair_admin' = '维修会话需要管理员权限。请回上级菜单重选「维修模式」并同意 UAC。'
        'warn_no_codex' = '此盘未安装 Codex CLI（制作时未勾选）。重跑制作命令可补装。'
        'warn_no_openclaw' = '此盘未安装 OpenClaw（制作时未勾选）。重跑制作命令可补装。'
        'warn_invalid' = '输入无效。'
        'warn_invalid_04' = '输入无效，请输入 0-4 的编号。'
        'warn_invalid_06' = '输入无效，请输入 0-6 的编号。'
        'menu_mode_title' = '---------------- 模式菜单 ----------------'
        'menu_m1' = '  [1] 维修模式（Claude · 需管理员权限，处理系统级问题）'
        'menu_m2' = '  [2] 办公 / 轻编码（推荐 Pi · 无需提权，写文档/表格/文案/轻量编码）'
        'menu_m2_nopi' = '；未装 Pi，本次用 Claude'
        'menu_m3' = '  [3] 查询余额 / 管理账号'
        'menu_m4' = '  [4] Codex CLI（命令行 AI 助手，OpenAI 风格）'
        'menu_m4_off' = '  [4] Codex CLI（未安装，重跑制作命令可补装）'
        'menu_m5' = '  [5] OpenClaw（个人 AI 助理）'
        'menu_m5_nonode' = '（Node 运行时缺失，重跑制作命令可补装）'
        'menu_m5_off' = '  [5] OpenClaw（未安装，重跑制作命令可补装）'
        'menu_m6' = '  [6] 编码模式（Claude · 软件开发/脚本，无需提权；轻编码/办公走 [2] Pi）'
        'menu_m0' = '  [0] 退出（清理本机临时文件）'
        'sub_title' = '---------------- 维修模式 ----------------'
        'sub_1' = '  [1] 只读诊断（收集信息 + 给出建议，不改系统）'
        'sub_2a' = '  [2] 维修会话（需管理员权限，已具备）'
        'sub_2b' = '  [2] 维修会话（不可用：未获管理员权限，请退回重选并同意 UAC）'
        'sub_3' = '  [3] 余额查询'
        'sub_4' = '  [4] U盘插入自动弹出（本机记忆，当前：{0}）'
        'sub_on' = '已开启'
        'sub_state_off' = '未开启'
        'sub_0' = '  [0] 返回上级菜单'
        'toggle_off' = '已关闭：本机插入这只U盘不再自动弹出。'
        'toggle_on' = '已开启：本机插入这只U盘（按卷序列号识别）将自动弹出启动页。'
    }
    en = @{
        'lbl_warn' = 'WARN'
        'lbl_fail' = 'FAIL'
        'tip_advice' = 'Advice'
        'tip_pause_exit' = 'Press Enter to exit'
        'tip_pause_back' = 'Press Enter to return'
        'menu_pick' = 'Enter number'
        'ask_email' = 'Email'
        'ask_promo_d1' = 'Promo code (Enter to keep default '
        'ask_promo_d2' = ')'
        'ask_promo_s' = 'Promo code (Enter to skip)'
        'ask_code' = 'Enter the 6-digit code (Enter to give up)'
        'ban_title' = '  AI Repair USB - Windows Online Repair'
        'ban_ver' = '  Launcher version: '
        'ban_site' = '  Official site: https://tokeneff.com/usb'
        'off_1' = ' Fallback: reboot from this USB into the offline repair system,'
        'off_2' = ' press the boot-menu key (F12/F9/Esc) and pick the USB drive.'
        'off_3' = ' Nothing to install on Windows; no gateway needed.'
        'tip_upgrade1' = '    Upgrade / purchase: '
        'tip_upgrade2' = '    Upgrade / purchase: https://tokeneff.com (no upgrade URL on USB)'
        'tip_after_upgrade' = '    Upgrade the plan to continue; no hidden throttling.'
        'warn_exhausted' = 'The free weekly quota is used up.'
        'warn_low' = 'Under 10% of the weekly quota left ({0} tokens); plan usage or upgrade.'
        'warn_low_gate' = 'Under 10% of the weekly quota left ({0} tokens); plan your usage.'
        'warn_exhausted_repair' = 'Weekly free quota used up; cannot enter the repair session.'
        'warn_exhausted_office' = 'Weekly free quota used up; cannot enter the office session.'
        'warn_exhausted_code' = 'Weekly free quota used up; cannot enter the coding session.'
        'warn_pipe_admin' = 'Running from a pipe; cannot self-elevate - read-only diagnosis only.'
        'warn_uac_ask' = 'Repair needs admin; requesting elevation (click Yes in the UAC prompt) ...'
        'warn_uac_cancel' = 'Admin not granted - read-only diagnosis only this time.'
        'warn_repair_admin' = 'Needs admin. Enter 0 to go back, re-pick Repair mode, accept UAC.'
        'warn_no_codex' = 'No Codex CLI on this USB (unchecked at build). Rerun maker to add.'
        'warn_no_openclaw' = 'No OpenClaw on this USB (unchecked at build). Rerun maker to add.'
        'warn_invalid' = 'Invalid input.'
        'warn_invalid_04' = 'Invalid input; enter a number 0-4.'
        'warn_invalid_06' = 'Invalid input; enter a number 0-6.'
        'menu_mode_title' = '---------------- Mode Menu ----------------'
        'menu_m1' = '  [1] Repair mode (Claude; needs admin for system-level fixes)'
        'menu_m2' = '  [2] Office / light coding (Pi recommended, no elevation)'
        'menu_m2_nopi' = '; Pi missing, using Claude this time'
        'menu_m3' = '  [3] Balance / account'
        'menu_m4' = '  [4] Codex CLI (OpenAI-style coding agent)'
        'menu_m4_off' = '  [4] Codex CLI (not installed; rerun maker to add)'
        'menu_m5' = '  [5] OpenClaw (personal AI assistant)'
        'menu_m5_nonode' = ' (Node runtime missing; rerun maker to add)'
        'menu_m5_off' = '  [5] OpenClaw (not installed; rerun maker to add)'
        'menu_m6' = '  [6] Coding mode (Claude; dev/scripts, no elevation; light work use [2] Pi)'
        'menu_m0' = '  [0] Exit (clean up local temp files)'
        'sub_title' = '---------------- Repair Mode ----------------'
        'sub_1' = '  [1] Read-only diagnosis (collect info & advise; no changes)'
        'sub_2a' = '  [2] Repair session (admin rights ready)'
        'sub_2b' = '  [2] Repair session (unavailable: needs admin; go back, accept UAC)'
        'sub_3' = '  [3] Balance query'
        'sub_4' = '  [4] Auto-launch on USB insert (this PC, now: {0})'
        'sub_on' = 'ON'
        'sub_state_off' = 'OFF'
        'sub_0' = '  [0] Back to menu above'
        'toggle_off' = 'Off: this USB will no longer auto-launch on insert.'
        'toggle_on' = 'On: inserting this USB (by volume serial) will auto-launch the start page.'
    }
}

function Die([string]$msg, [string]$advice) {
    Write-Fail $msg
    if ($advice) { Write-Host ("$(Msg 'tip_advice'): $advice") -ForegroundColor Yellow }
    Write-Host ""
    Read-Host (Msg 'tip_pause_exit')
    exit 1
}

# 场景②离线维修引导文案（方案 5.3 兜底：③完全依赖网关，不可用时统一引导离线）
function Show-OfflineFallback() {
    Write-Host ""
    Write-Host '-----------------------------------------------------------' -ForegroundColor Yellow
    Write-Host (Msg 'off_1') -ForegroundColor Yellow
    Write-Host (Msg 'off_2') -ForegroundColor Yellow
    Write-Host (Msg 'off_3') -ForegroundColor Yellow
    Write-Host '-----------------------------------------------------------' -ForegroundColor Yellow
}

# ---------------- 1. 权限状态检测（P-A A2：菜单先于提权，此处只检测不请求） ----------------
# 提权请求延迟到模式菜单选择「维修模式」时按需触发（-Verb RunAs 在主流程菜单分支内）；
# 拒绝提权不退出 —— 仅限制为只读诊断类任务（方案功能 1 定稿）。
$Script:IsAdmin = $false
$currentIdentity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($currentIdentity)
if ($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    $Script:IsAdmin = $true
}

# ---------------- 2. 盘符定位（R5/R6：读自身所在路径定位U盘根与 /config/） ----------------
if ([string]::IsNullOrWhiteSpace($PSScriptRoot)) {
    Die '无法确定脚本所在目录。' '请将 repair-on-windows.ps1 放在U盘数据分区根目录后，通过 repair-on-windows.bat 启动。'
}
$Script:UsbRoot = $PSScriptRoot
$Script:ConfigDir = Join-Path $Script:UsbRoot 'config'
if (-not (Test-Path (Join-Path $Script:ConfigDir 'settings.conf'))) {
    Die "未在脚本所在目录找到 config\settings.conf（定位到: $Script:UsbRoot）。" '请确认本脚本位于 AI 维修U盘 数据分区根目录，未被复制到电脑本地运行。'
}
Write-Ok "U盘定位成功: $Script:UsbRoot"

# ---------------- 3. settings.conf 解析（R7/R8：方案 5.1 双兼容规则） ----------------
# 规则：KEY=VALUE，等号两侧无空格，值不加引号；# 仅允许整行注释。
# PS 解析：剥离整行注释后逐行按首个 = 切分（禁止行内注释语义，切分后值中的 # 视为普通字符丢弃不解析）。
function Read-SettingsConf([string]$Path) {
    $map = @{}
    $lineNo = 0
    foreach ($raw in [System.IO.File]::ReadAllLines($Path)) {
        $lineNo++
        $line = $raw.Trim()
        if ($line.Length -eq 0) { continue }
        if ($line.StartsWith('#')) { continue }                 # 整行注释
        $idx = $line.IndexOf('=')
        if ($idx -le 0) {
            Write-Warn "settings.conf 第 $lineNo 行不符合 KEY=VALUE 格式（无等号），已忽略: $line"
            continue
        }
        $key = $line.Substring(0, $idx).Trim()
        $val = $line.Substring($idx + 1).Trim()
        if ($key -ne $line.Substring(0, $idx)) {
            Write-Warn "settings.conf 第 $lineNo 行 KEY 两侧含空格（违反 5.1 规则），已尽力解析: $key"
        }
        $map[$key] = $val
    }
    return $map
}

$Script:Conf = Read-SettingsConf -Path (Join-Path $Script:ConfigDir 'settings.conf')
foreach ($required in @('ACTIVATE_URL', 'BALANCE_URL')) {
    if (-not $Script:Conf.ContainsKey($required) -or [string]::IsNullOrWhiteSpace($Script:Conf[$required])) {
        Die "settings.conf 缺少必需配置项 $required（方案 5.1）。" '请用最新制作器重新制作U盘，或在 config\settings.conf 中补齐该行。'
    }
}
$Script:RecordMode = if ($Script:Conf.ContainsKey('RECORD_MODE')) { $Script:Conf['RECORD_MODE'] } else { 'customer' }
$Script:PromoDefault = if ($Script:Conf.ContainsKey('PROMO_CODE')) { $Script:Conf['PROMO_CODE'] } else { '' }
Write-Ok "配置解析成功（记录模式: $Script:RecordMode）"

# ---------------- 4. 指纹与序列号采集（R10/R11：功能 3，CIM 优先 / wmic 兜底） ----------------

# 机器指纹 = 主板序列号（比机器名稳：硬盘可能换）。wmic 在 Win11 24H2 起默认移除，仅兜底。
function Get-MachineFingerprint() {
    try {
        $bb = Get-CimInstance -ClassName Win32_BaseBoard -ErrorAction Stop | Select-Object -First 1
        if ($bb -and -not [string]::IsNullOrWhiteSpace($bb.SerialNumber)) {
            return $bb.SerialNumber.Trim()
        }
    } catch { Write-Warn "Get-CimInstance 取主板序列号失败: $($_.Exception.Message)" }
    try {
        $out = & wmic.exe baseboard get serialnumber /value 2>$null |
            Where-Object { $_ -match '^SerialNumber=(.+)$' } | Select-Object -First 1
        if ($out -match '^SerialNumber=(.+)$') { return $Matches[1].Trim() }
    } catch { Write-Warn "wmic 兜底取主板序列号失败: $($_.Exception.Message)" }
    Write-Warn '机器指纹采集失败（CIM 与 wmic 均不可用），本次以 UNKNOWN 参与（指纹仅作召回观察字段，不阻断）'
    return 'UNKNOWN'
}

# U盘序列号 = 脚本所在卷对应物理盘的 SerialNumber
function Get-UsbSerialNumber() {
    try {
        $driveLetter = $Script:UsbRoot.Substring(0, 1)
        $part = Get-Partition -DriveLetter $driveLetter -ErrorAction Stop
        $disk = Get-Disk -Number $part.DiskNumber -ErrorAction Stop
        if (-not [string]::IsNullOrWhiteSpace($disk.SerialNumber)) {
            return $disk.SerialNumber.Trim()
        }
    } catch { Write-Warn "取U盘序列号失败: $($_.Exception.Message)" }
    return 'UNKNOWN'
}

# maker_version 归因字段（U盘根文件，缺省 unknown）
function Get-MakerVersion() {
    $p = Join-Path $Script:UsbRoot 'maker_version'
    if (Test-Path $p) {
        $v = (Get-Content $p -Raw -ErrorAction SilentlyContinue)
        if (-not [string]::IsNullOrWhiteSpace($v)) { return $v.Trim() }
    }
    return 'unknown'
}

# ---------------- 5. auth_token 读写（R9/R14：沿用 /config/auth_token 语义） ----------------

function Read-AuthToken() {
    $p = Join-Path $Script:ConfigDir 'auth_token'
    if (Test-Path $p) {
        $t = (Get-Content $p -Raw -ErrorAction SilentlyContinue)
        if (-not [string]::IsNullOrWhiteSpace($t)) { return $t.Trim() }
    }
    return $null
}

function Write-AuthToken([string]$Key) {
    # 无 BOM UTF-8 + 末尾换行（bash 侧 welcome.sh 同读，行为一致）
    [System.IO.File]::WriteAllText((Join-Path $Script:ConfigDir 'auth_token'), ($Key + "`n"), (New-Object System.Text.UTF8Encoding($false)))
}

# BATCH_ID 写入 settings.conf：有则更新该行，无则追加（幂等，不重复追加）
function Write-BatchId([string]$BatchId) {
    $p = Join-Path $Script:ConfigDir 'settings.conf'
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.AddRange([System.IO.File]::ReadAllLines($p))
    $written = $false
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^BATCH_ID=') { $lines[$i] = "BATCH_ID=$BatchId"; $written = $true; break }
    }
    if (-not $written) { $lines.Add("BATCH_ID=$BatchId") }
    [System.IO.File]::WriteAllLines($p, $lines, (New-Object System.Text.UTF8Encoding($false)))
}

# ---------------- 6. 网关 API 封装（R13/R20/R26：重试 2 次 + 5.4 契约） ----------------

# 带重试的 POST/GET；网络层失败重试至 $NetMaxRetry 次；HTTP 错误状态以返回对象抛给调用方区分
function Invoke-GatewayApi([string]$Method, [string]$Url, [hashtable]$Body, [string]$AuthKey) {
    $lastErr = $null
    for ($i = 1; $i -le $Script:NetMaxRetry; $i++) {
        try {
            $params = @{
                Method      = $Method
                Uri         = $Url
                TimeoutSec  = $Script:HttpTimeoutSec
                ErrorAction = 'Stop'
            }
            if ($Body) { $params.Body = ($Body | ConvertTo-Json); $params.ContentType = 'application/json' }
            # X-Requested-With：portal CSRF 中间件对非豁免 POST 强制要求（缺则 403，
            # 曾被误报为"伪造序列号"）。启动器非浏览器，必须显式带上。
            $hdrs = @{ 'X-Requested-With' = 'XMLHttpRequest' }
            if ($AuthKey) { $hdrs['Authorization'] = "Bearer $AuthKey" }   # 后端 /api/usb/* 校验 Bearer 前缀，裸 key 会 401
            $params.Headers = $hdrs
            return Invoke-RestMethod @params
        } catch {
            $lastErr = $_
            # HTTP 4xx/5xx 属业务分支（429/403/423/409 等），不重试直接上抛由调用方处理
            if ($_.Exception.Response -and [int]$_.Exception.Response.StatusCode -ge 400) { throw }
            Write-Warn "网关请求失败（第 $i/$Script:NetMaxRetry 次）: $Url"
            if ($i -lt $Script:NetMaxRetry) { Start-Sleep -Seconds (5 * $i) }
        }
    }
    throw "网关暂不可用（已重试 $($Script:NetMaxRetry) 次）: $($lastErr.Exception.Message)"
}

# 从 WebException 提取 HTTP 状态码
function Get-HttpStatusCode([System.Management.Automation.ErrorRecord]$Err) {
    if ($Err.Exception.Response) { return [int]$Err.Exception.Response.StatusCode }
    return 0
}

# 提取网关错误响应的业务 detail（PS 5.1 把非 2xx 响应体放进 ErrorDetails.Message；FastAPI 返回 {"detail": ...}）
function Get-GatewayErrorDetail([System.Management.Automation.ErrorRecord]$Err) {
    try {
        $raw = $Err.ErrorDetails.Message
        if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
        if ($raw.TrimStart().StartsWith('{')) { return [string]($raw | ConvertFrom-Json).detail }
        return $raw
    } catch { return $null }
}

# ---------------- 7. 激活流程（R10-R21：方案 5.5，幂等五分支中文提示） ----------------

function Invoke-Activation() {
    Write-Step '首次使用：正在激活本U盘的免费维修额度 ...'
    $sn = Get-UsbSerialNumber
    $fp = Get-MachineFingerprint
    Write-Host "    U盘序列号: $sn"
    Write-Host "    机器指纹:   $fp"

    # 可选推广码（conf 有则作默认值，回车跳过）
    $promo = ''
    $prompt = if ([string]::IsNullOrWhiteSpace($Script:PromoDefault)) {
        (Msg 'ask_promo_s')
    } else {
        ((Msg 'ask_promo_d1') + $Script:PromoDefault + (Msg 'ask_promo_d2'))
    }
    $promoInput = Read-Host $prompt
    if (-not [string]::IsNullOrWhiteSpace($promoInput)) { $promo = $promoInput.Trim() }
    elseif (-not [string]::IsNullOrWhiteSpace($Script:PromoDefault)) { $promo = $Script:PromoDefault }

    $body = @{ usb_sn = $sn; machine_fp = $fp; maker_version = (Get-MakerVersion) }
    if (-not [string]::IsNullOrWhiteSpace($promo)) { $body.promo_code = $promo }

    try {
        # 200：新发 key 或同 SN 幂等返回原 key（并发竞态双方同 key 亦走此分支，R15/R21）
        $resp = Invoke-GatewayApi -Method Post -Url $Script:Conf['ACTIVATE_URL'] -Body $body
        if (-not $resp -or [string]::IsNullOrWhiteSpace($resp.key)) {
            Die '激活响应异常（缺少 key 字段）。' '请稍后重试；若持续失败请联系客服。'
        }
        Write-AuthToken -Key $resp.key
        if (-not [string]::IsNullOrWhiteSpace($resp.batch_id)) {
            Write-BatchId -BatchId $resp.batch_id
            Write-Ok "批次已记录: $($resp.batch_id)"
        }
        Write-Ok '激活成功，凭证已写回U盘（auth_token）'
        return $resp.key
    } catch {
        $code = Get-HttpStatusCode -Err $_
        switch ($code) {
            429 { Die '该网络今日激活次数已达上限（每 IP 每日限量）。' '请明日再试，或更换网络环境后重试。' }
            # 403 可能是停用/风控/网关拒绝等多种服务端原因，不能断言"伪造序列号"；
            # 设计契约 423=风控暂停，但后端 usb.py 实际对 suspended 返回 403——透出 detail 精确定位
            403 {
                $detail = Get-GatewayErrorDetail $_
                if ($detail) { Die "激活请求被服务端拒绝：$detail" '请联系支持并提供上方的U盘序列号，勿自行重做U盘。' }
                else { Die '激活请求被服务端拒绝（HTTP 403）。' '请联系支持并提供上方的U盘序列号，勿自行重做U盘。' }
            }
            423 { Die '该U盘已被风控暂停使用。' '请联系客服提供U盘序列号以核实处理。' }
            409 {
                # key 过期（12 个月）→ 走付费/续费通道（方案 5.4）
                Write-Fail '本U盘免费额度有效期已过（12 个月）。'
                Show-UpgradeHint
                Die '请走付费/续费通道后重试。' '免费 key 到期后不再重发，详见上方升级入口。'
            }
            default {
                # 网络失败重试 2 次后仍不可达 → 网关暂不可用，阻断并引导场景②（方案 5.3）
                Write-Fail "激活失败: $($_.Exception.Message)"
                Show-OfflineFallback
                Die '网关暂不可用，Windows 在线维修（场景③）完全依赖网关，本次无法继续。' '请按上方提示使用U盘离线维修（场景②），或稍后网络恢复再试。'
            }
        }
    }
}

# 升级入口提示（R19/R25：读U盘预置 URL 文件，方案 6.4 软着陆）
function Show-UpgradeHint() {
    $p = Join-Path $Script:UsbRoot $Script:UpgradeUrlFile
    if (Test-Path $p) {
        $url = (Get-Content $p -Raw -ErrorAction SilentlyContinue)
        if (-not [string]::IsNullOrWhiteSpace($url)) {
            Write-Host ((Msg 'tip_upgrade1') + $url.Trim()) -ForegroundColor Yellow
            return
        }
    }
    Write-Host (Msg 'tip_upgrade2') -ForegroundColor Yellow
}

# ---------------- 8. 余额查询与终端内邮箱验证（R22-R26：方案 5.4/5.5） ----------------

# 返回 $null 表示网关不可达（已重试 2 次）；返回 balance 对象为正常
function Get-Balance([string]$Key) {
    try {
        return Invoke-GatewayApi -Method Get -Url $Script:Conf['BALANCE_URL'] -Body $null -AuthKey $Key
    } catch {
        $code = Get-HttpStatusCode -Err $_
        if ($code -eq 401 -or $code -eq 403) {
            Die '凭证已失效（key 被吊销或校验失败）。' '请删除U盘 config\auth_token 后重新运行以重新激活，或联系客服。'
        }
        Write-Fail "余额查询失败: $($_.Exception.Message)"
        Show-OfflineFallback
        Die '网关暂不可用，Windows 在线维修（场景③）完全依赖网关，本次无法继续。' '请按上方提示使用U盘离线维修（场景②），或稍后网络恢复再试。'
    }
}

# 终端内邮箱验证：输邮箱 → POST /verify → 输码 → POST /verify/confirm（方案 5.4 定稿，不走网页跳转）
function Invoke-EmailVerification([string]$Key) {
    Write-Step '本U盘用量已触发邮箱验证（免费额度辅助风控）'
    Write-Host '    请输入您的邮箱收取验证码（验证一次后解除后续验证要求，限额不变）。'
    $email = (Read-Host (Msg 'ask_email')).Trim()
    if ([string]::IsNullOrWhiteSpace($email)) {
        Write-Warn '未输入邮箱，本次无法进入维修会话。'
        return $false
    }
    $verifyUrl = ($Script:Conf['BALANCE_URL'] -replace '/balance$') + '/verify'
    try {
        $vr = Invoke-GatewayApi -Method Post -Url $verifyUrl -Body @{ key = $Key; email = $email }
        if ($vr.already_verified) {
            Write-Ok '该凭证此前已通过邮箱验证，无需复核'
            return $true
        }
        Write-Ok '验证码已发送（有效期 10 分钟，请查收邮箱，注意垃圾箱）'
    } catch {
        $code = Get-HttpStatusCode -Err $_
        if ($code -eq 429) { Write-Warn '发送过于频繁（60 秒冷却 / 每日限 5 封），请稍后再试。' }
        else { Write-Warn "验证码发送失败: $($_.Exception.Message)" }
        return $false
    }
    $code = (Read-Host (Msg 'ask_code')).Trim()
    if ([string]::IsNullOrWhiteSpace($code)) { return $false }
    $confirmUrl = $verifyUrl + '/confirm'
    try {
        Invoke-GatewayApi -Method Post -Url $confirmUrl -Body @{ key = $Key; code = $code } | Out-Null
        Write-Ok '邮箱验证通过'
        return $true
    } catch {
        Write-Warn '验证码错误或已过期（单码最多尝试 5 次，超限作废需重发）。可重新查询余额再试。'
        return $false
    }
}

# ---------------- 9. CLAUDE_CONFIG_DIR 临时副本（R27/R28：功能 1 定稿，绝不覆写本地） ----------------

function Initialize-ClaudeConfigDir() {
    # 每次启动重建临时副本（旧残留先清），源缺失则建空目录不报错
    if (Test-Path $Script:TempClaudeDir) { Remove-Item $Script:TempClaudeDir -Recurse -Force -ErrorAction SilentlyContinue }
    New-Item -ItemType Directory -Force -Path $Script:TempClaudeDir | Out-Null
    $src = Join-Path $Script:ConfigDir 'claude-config'
    if (Test-Path $src) {
        Copy-Item -Path (Join-Path $src '*') -Destination $Script:TempClaudeDir -Recurse -Force -ErrorAction SilentlyContinue
        Write-Ok "配置副本已就绪: $Script:TempClaudeDir"
    } else {
        Write-Warn "U盘缺少 config\claude-config\，已创建空临时配置目录"
    }
    # 维修技能（0.4.1）：config\claude-skills\* → 临时配置 skills\（缺失不报错，维修会话以无技能模式启动）
    $skillsSrc = Join-Path $Script:ConfigDir 'claude-skills'
    if (Test-Path $skillsSrc) {
        New-Item -ItemType Directory -Force -Path (Join-Path $Script:TempClaudeDir 'skills') | Out-Null
        Copy-Item -Path (Join-Path $skillsSrc '*') -Destination (Join-Path $Script:TempClaudeDir 'skills') -Recurse -Force -ErrorAction SilentlyContinue
        Write-Ok '维修技能已载入临时配置（config\claude-skills\ → skills\）'
    }
    # 注意：全程不触碰 %USERPROFILE%\.claude\（R28 零覆写红线）
    $env:CLAUDE_CONFIG_DIR = $Script:TempClaudeDir
}

# ---------------- 10. claude 检测与安装降级链（R29-R32：方案 5.3） ----------------

function Get-UsbClaudeExe() {
    # 便携模式（v0.2 决策）：制作器已把 Windows 原生版 claude.exe 放入 U盘 bin\，
    # 目标电脑无需在线安装直接运行；>100MB 为基本完整性判据（损坏/截断的 exe 走在线安装兜底）
    $p = Join-Path $Script:UsbRoot 'bin\claude.exe'
    if ((Test-Path $p) -and ((Get-Item $p).Length -gt 100MB)) { return $p }
    return $null
}

function Test-ClaudeAvailable() {
    if (Get-UsbClaudeExe) { return $true }
    return ($null -ne (Get-Command claude -ErrorAction SilentlyContinue))
}

function Install-Claude() {
    if (Get-UsbClaudeExe) {
        Write-Ok '检测到 U盘 内置 claude.exe（便携模式），无需安装'
        return $true
    }
    Write-Step '正在通过官方安装器安装 claude（首次使用需要，约 1-2 分钟）...'
    for ($i = 1; $i -le $Script:InstallMaxRetry; $i++) {
        try {
            $installText = Invoke-WebRequest -Uri $Script:ClaudeInstallUrl -UseBasicParsing -TimeoutSec $Script:HttpTimeoutSec -ErrorAction Stop
            if ([string]::IsNullOrWhiteSpace($installText.Content) -or $installText.Content.Length -lt 100) {
                throw '安装器内容异常（为空或过短）'
            }
            # 以脚本块方式执行官方安装器（irm | iex 等价，可控超时与异常）
            $scriptBlock = [scriptblock]::Create($installText.Content)
            & $scriptBlock
            if (Test-ClaudeAvailable) {
                Write-Ok 'claude 安装成功'
                return $true
            }
            throw '安装器执行完毕但 claude 命令仍不可用（可能需重开终端刷新 PATH）'
        } catch {
            Write-Warn "安装失败（第 $i/$Script:InstallMaxRetry 次尝试）: $($_.Exception.Message)"
            if ($i -lt $Script:InstallMaxRetry) {
                Write-Host '    10 秒后重试...'
                Start-Sleep -Seconds 10
            }
        }
    }
    # 3 次均失败 → 常见原因中文诊断指引（方案 5.3 第 2 步）
    Write-Fail 'claude 在线安装多次失败，请依次排查以下常见原因：'
    Write-Host '  1) 安全软件拦截: 360/火绒/Defender 可能拦截 PowerShell 下载执行，' -ForegroundColor Yellow
    Write-Host '     请将 powershell.exe 加入白名单后重试' -ForegroundColor Yellow
    Write-Host '  2) 代理网络: 需代理上网请先配系统代理（或 $env:HTTPS_PROXY）后重试' -ForegroundColor Yellow
    Write-Host '  3) 磁盘空间: 请确认系统盘剩余空间大于 1GB' -ForegroundColor Yellow
    Write-Host '  4) 执行策略: 以管理员运行 powershell 执行' -ForegroundColor Yellow
    Write-Host '     Set-ExecutionPolicy RemoteSigned 后重试' -ForegroundColor Yellow
    Show-OfflineFallback
    Die 'claude 安装失败，无法进行 Windows 在线维修。' '请按上方指引排查后重试，或直接用U盘离线维修（场景②），无需在 Windows 内安装任何软件。'
}

# ---------------- 10.5 agents.json 解析（P-A A2/A4：制作器勾选结果，驱动入口显隐） ----------------
# 存量盘无 agents.json → $null，全按现状兼容（Claude 在则用，菜单不出现 Codex 项）
$Script:Agents = $null
$agentsPath = Join-Path $Script:ConfigDir 'agents.json'
if (Test-Path $agentsPath) {
    try { $Script:Agents = Get-Content $agentsPath -Raw -Encoding UTF8 | ConvertFrom-Json }
    catch { Write-Warn 'agents.json 解析失败，按无 Codex 处理' }
}
$Script:ClaudeDeclined = $false
$Script:CodexInstalled = $false
$Script:CodexDeclined  = $false
$Script:NodeInstalled  = $false
$Script:OpenclawInstalled = $false; $Script:OpenclawDeclined = $false
$Script:PiInstalled      = $false; $Script:PiDeclined = $false
if ($Script:Agents) {
    if ($Script:Agents.PSObject.Properties['claude'] -and $Script:Agents.claude.userDeclined -eq $true) {
        $Script:ClaudeDeclined = $true
    }
    if ($Script:Agents.PSObject.Properties['codex'] -and $Script:Agents.codex) {
        # installed=true → 可启动；userDeclined=true（未装）→ 灰色行提示；两者皆无 → 隐藏
        if ($Script:Agents.codex.installed -eq $true) { $Script:CodexInstalled = $true }
        elseif ($Script:Agents.codex.userDeclined -eq $true) { $Script:CodexDeclined = $true }
    }
    # P-B：OpenClaw / Pi / Node 同语义
    if ($Script:Agents.PSObject.Properties['node'] -and $Script:Agents.node -and $Script:Agents.node.installed -eq $true) {
        $Script:NodeInstalled = $true
    }
    if ($Script:Agents.PSObject.Properties['openclaw'] -and $Script:Agents.openclaw) {
        if ($Script:Agents.openclaw.installed -eq $true) { $Script:OpenclawInstalled = $true }
        elseif ($Script:Agents.openclaw.userDeclined -eq $true) { $Script:OpenclawDeclined = $true }
    }
    if ($Script:Agents.PSObject.Properties['pi'] -and $Script:Agents.pi) {
        if ($Script:Agents.pi.installed -eq $true) { $Script:PiInstalled = $true }
        elseif ($Script:Agents.pi.userDeclined -eq $true) { $Script:PiDeclined = $true }
    }
}

function Start-CodexSession() {
    # Codex CLI 会话（P-A A3）：便携 bin\codex.exe + CODEX_HOME 指向 config\codex
    $codexExe = Join-Path $Script:UsbRoot 'bin\codex.exe'
    if (-not (Test-Path $codexExe)) {
        Write-Warn 'bin\codex.exe 缺失（下载失败或已被删除）。重跑制作命令可补装。'
        Read-Host (Msg 'tip_pause_back') | Out-Null
        return
    }
    $codexHome = Join-Path $Script:ConfigDir 'codex'
    if (-not (Test-Path (Join-Path $codexHome 'config.toml'))) {
        Write-Warn "config\codex\config.toml 缺失，无法启动 Codex。重跑制作命令可补装。"
        Read-Host (Msg 'tip_pause_back') | Out-Null
        return
    }
    if ([string]::IsNullOrWhiteSpace($Script:AuthKey)) {
        Write-Warn '未获取到凭证（auth_token），无法启动 Codex。请先经「查询余额 / 管理账号」完成激活。'
        Read-Host (Msg 'tip_pause_back') | Out-Null
        return
    }
    # 环境注入：key 仅进本进程环境，不落盘（功能 4 BYOK；同 Start-ClaudeSession 语义）
    $env:CODEX_HOME = $codexHome
    $env:TOKENEFF_API_KEY = $Script:AuthKey
    # PATH 前置 bin\ 与便携 Git（Codex 沙箱依赖 bash/git，与 claude 直跑共用 PortableGit）
    $binDir = Join-Path $Script:UsbRoot 'bin'
    $pg = Join-Path $binDir 'PortableGit'
    if (Test-Path (Join-Path $pg 'bin\bash.exe')) {
        $env:PATH = "$pg\cmd;$pg\bin;$pg\usr\bin;$binDir;$env:PATH"
    } else {
        $env:PATH = "$binDir;$env:PATH"
    }
    Write-Step '启动 Codex CLI 会话（退出会话后返回本菜单）'
    # --no-daemon：npm 装的 codex.exe 无完整本地包，后台 daemon 模式直接报错
    & $codexExe --no-daemon
    Write-Host ''
    Write-Ok '会话已结束，按回车返回'
    Read-Host | Out-Null
}

# ---------------- 0.7 残留 node 进程清理（0.5.5：SQLite 锁根治） ----------------
function Stop-NodeAgentProcesses {
    # 只杀命令行里带 U盘 openclaw/pi 路径的 node.exe（路径含盘符与 bin\node_modules，
    # 不会误伤客户机自己的 node 进程）。找不到/杀不掉均静默——退出清理处有重试兜底。
    $targets = @(
        (Join-Path $Script:UsbRoot 'bin\openclaw\node_modules'),
        (Join-Path $Script:UsbRoot 'bin\pi\node_modules')
    )
    foreach ($t in $targets) {
        try {
            Get-CimInstance Win32_Process -Filter "Name='node.exe'" -ErrorAction Stop |
                Where-Object { $_.CommandLine -and $_.CommandLine.Contains($t) } |
                ForEach-Object {
                    try { Stop-Process -Id $_.ProcessId -Force -ErrorAction Stop } catch { }
                }
        } catch { }
    }
}

function Start-NodeAgentSession([string]$Name, [string]$PersonaFile = '') {
    # P-B §3.3-3.5：OpenClaw / Pi 共用便携 Node 直启（不经 npm run——exFAT 无 .bin 符号链接）
    # $Name = 'openclaw' | 'pi'
    $nodeExe = Join-Path $Script:UsbRoot 'bin\node\node.exe'
    if (-not (Test-Path $nodeExe)) {
        Write-Warn 'bin\node\node.exe 缺失（Node 运行时未安装或已损坏）。重跑制作命令可补装。'
        Read-Host (Msg 'tip_pause_back') | Out-Null
        return
    }
    if ($Name -eq 'openclaw') {
        $entry = Join-Path $Script:UsbRoot 'bin\openclaw\node_modules\openclaw\openclaw.mjs'
        $title = 'OpenClaw 个人 AI 助理'
    } else {
        $entry = Join-Path $Script:UsbRoot 'bin\pi\node_modules\@mariozechner\pi-coding-agent\dist\cli.js'
        $title = 'Pi 编码 agent'
        if ($PersonaFile) { $title = 'Pi 办公助手' }
    }
    if (-not (Test-Path $entry)) {
        Write-Warn "入口缺失（$entry）。重跑制作命令可补装。"
        Read-Host (Msg 'tip_pause_back') | Out-Null
        return
    }
    # settings.conf 的 AUTH_TOKEN 允许缺失（老盘手工补的骨架无此键），回退读 auth_token 文件
    $token = $Script:Conf['AUTH_TOKEN']
    if ([string]::IsNullOrWhiteSpace($token)) { $token = Read-AuthToken }
    if ([string]::IsNullOrWhiteSpace($token)) {
        Write-Warn '未获取到凭证（auth_token），无法启动。请先经「查询余额 / 管理账号」完成激活。'
        Read-Host (Msg 'tip_pause_back') | Out-Null
        return
    }
    $binDir = Join-Path $Script:UsbRoot 'bin'
    # 环境注入：与 Claude 相同的两个网关变量（Anthropic 协议）；状态目录/npm 缓存重定向到 U盘（零残留 §3.3）
    $env:ANTHROPIC_BASE_URL = 'https://tokeneff.com'
    $env:ANTHROPIC_AUTH_TOKEN = $token   # 与 Claude 会话同源同款（仅 AUTH_TOKEN，避免个别 SDK 优先 API_KEY 走偏计费路径）
    # 清掉宿主机残留的内置 anthropic 凭证：Pi 只认 ANTHROPIC_API_KEY/OAUTH_TOKEN 判定
    # 内置 provider "已认证"，残留会让它无视 models.json 的 tokeneff provider，默认选
    # anthropic/claude-opus-4-7 直连 api.anthropic.com（国内网络 3 次重试全超时 →
    # "Request timed out"，网关日志零 Pi 流量实证）
    $env:ANTHROPIC_API_KEY = $null
    $env:ANTHROPIC_OAUTH_TOKEN = $null
    # 清掉宿主机模型选择残留（OpenClaw/Pi 不走 ANTHROPIC_MODEL，但宿主机残留可能
    # 经 settings.json 劫持 Claude Code——见 Claude 启动器段注释）
    $env:ANTHROPIC_MODEL = $null
    $env:ANTHROPIC_SMALL_FAST_MODEL = $null
    $env:npm_config_cache = Join-Path $Script:ConfigDir 'npm-cache'
    $stateDir = Join-Path $Script:ConfigDir $Name
    New-Item -ItemType Directory -Force -Path $stateDir | Out-Null
    if ($Name -eq 'openclaw') {
        # 0.4.4：状态必须放本机 NTFS（%TEMP%\ai-repair\openclaw，退出随 TempRoot 统一清理）——
        # OpenClaw 用 SQLite 存状态，exFAT 不支持其锁机制，写 U盘直接 EIO
        # （0.4.3：CONFIG_DIR 是无效变量，勿用）
        $stateDir = Join-Path $Script:TempRoot 'openclaw'
        $env:OPENCLAW_STATE_DIR = $stateDir
        $env:OPENCLAW_CONFIG_PATH = (Join-Path $stateDir 'openclaw.json')
        # 0.4.5：环境变量只改请求端点，不会注册 provider——/model 一度显示
        # “No models available”（默认 defaultProvider=openai 也因此报 auth failed）。
        # 必须在 openclaw.json 写 models.providers 才有模型可选（schema 实证自
        # openclaw dist config-provider-contract：baseUrl/apiKey/api 键名，
        # apiKey 支持 "${ENV}" 引用——token 不落盘；config 随 TempRoot 退出清理）
        $env:TOKENEFF_OC_KEY = $token
        New-Item -ItemType Directory -Force -Path $stateDir | Out-Null
        $oc = @{
            models = @{ providers = @{ tokeneff = @{
                baseUrl = 'https://tokeneff.com'
                api     = 'anthropic-messages'
                apiKey  = '${TOKENEFF_OC_KEY}'
                # 0.4.6：compat.cacheControlFormat=anthropic —— OpenClaw 仅在模型声明
                # 此兼容位时才给 system/末工具/末消息打 cache_control 标记（extra-params
                # 实证：compatEligible 门控），否则网关 glm-5.2 passthrough 的块级缓存
                # 全程 0% 命中，13k 上下文每轮全价重算（首字延迟+token 双输）
                models  = @(@{ id = 'glm-5.2'; name = 'GLM 5.2'; reasoning = $false; input = @('text')
                               cost = @{ input = 0; output = 0; cacheRead = 0; cacheWrite = 0 }
                               contextWindow = 128000; maxTokens = 8192
                               compat  = @{ cacheControlFormat = 'anthropic' } }) } } }
            agents = @{ defaults = @{ model = @{ primary = 'tokeneff/glm-5.2' } } }
        }
        [IO.File]::WriteAllText((Join-Path $stateDir 'openclaw.json'),
            ($oc | ConvertTo-Json -Depth 6), (New-Object System.Text.UTF8Encoding($false)))
    }
    else {
        # Pi 0.73.1 只认 PI_CODING_AGENT_DIR（PI_CONFIG_DIR/PI_HOME 是无效变量——曾致 Pi 把配置写到
        # 客户机 %USERPROFILE%\.pi\，违反零残留红线且读不到网关配置）
        $env:PI_CODING_AGENT_DIR = $stateDir
        # 网关自定义 provider（models.json）：Pi 内置 anthropic 模型钉死 api.anthropic.com，必须自定义
        # provider 才能走到 tokenEff 网关；apiKey 用环境变量名（TOKENEFF_PI_KEY），token 不落盘
        $env:TOKENEFF_PI_KEY = $token
        $mj = @{ providers = @{ tokeneff = @{
            baseUrl = 'https://tokeneff.com'
            api     = 'anthropic-messages'
            apiKey  = 'TOKENEFF_PI_KEY'
            models  = @(@{ id = 'glm-5.2'; name = 'GLM 5.2'; reasoning = $false; input = @('text')
                           cost = @{ input = 0; output = 0; cacheRead = 0; cacheWrite = 0 }
                           contextWindow = 128000; maxTokens = 8192 }) } } }
        [IO.File]::WriteAllText((Join-Path $stateDir 'models.json'),
            ($mj | ConvertTo-Json -Depth 6), (New-Object System.Text.UTF8Encoding($false)))
    }
    # PATH 前置 bin\node 与便携 Git（与 Claude/Codex 会话共用）
    $pg = Join-Path $binDir 'portablegit'
    if (Test-Path (Join-Path $pg 'bin\bash.exe')) {
        $env:PATH = "$pg\cmd;$pg\bin;$binDir\node;$binDir;$env:PATH"
    } else {
        $env:PATH = "$binDir\node;$binDir;$env:PATH"
    }
    Write-Step "启动 $title 会话（退出会话后返回本菜单）"
    $entryArgs = @()
    if ($Name -eq 'openclaw') { $entryArgs = @('chat') }
    # Pi 必须显式钉死 provider/model：不传时它按回退链选"首个已认证内置 provider"，
    # 一旦宿主机残留 ANTHROPIC_API_KEY 就会直连 api.anthropic.com 超时（见上方环境清理注释）
    elseif ($Name -eq 'pi') { $entryArgs = @('--provider', 'tokeneff', '--model', 'glm-5.2') }
    # 0.4.7：Pi 人格注入 —— Pi 无 --system-prompt 参数（CLI 实证），靠 cwd 的
    # AGENTS.md 发现机制（--no-context-files 可关，默认开）。人格文件临时拷到
    # U盘根（cwd），会话结束即删；只在启动前一刻拷、早退路径不会遗留。
    $agentsMd = $null
    if ($Name -eq 'pi' -and $PersonaFile -and (Test-Path $PersonaFile)) {
        $agentsMd = Join-Path $Script:UsbRoot 'AGENTS.md'
        Copy-Item $PersonaFile $agentsMd -Force
    }
    & $nodeExe $entry @entryArgs
    # 0.5.5：TUI 退出后其 worker/gateway 子进程可能仍存活并锁住临时 SQLite，
    # 不杀掉会导致 %TEMP%\ai-repair\ 删除失败留痕（且妨碍下一次会话）
    Stop-NodeAgentProcesses
    if ($agentsMd -and (Test-Path $agentsMd)) { Remove-Item $agentsMd -Force }
    Write-Host ''
    Write-Ok '会话已结束，按回车返回'
    Read-Host | Out-Null
}

# ---------------- 11. 会话启动（R29/R34/R35） ----------------

function Start-ClaudeSession([string]$Mode) {
    # 制作时明确未勾选 Claude 的盘：不触发在线安装回落，仅提示补装（P-A A2）
    if ($Script:ClaudeDeclined) {
        Write-Warn '此盘未安装 Claude 引擎（制作时未勾选）。重跑制作命令可补装。'
        Read-Host (Msg 'tip_pause_back') | Out-Null
        return
    }
    # 环境变量注入：key 仅进本进程环境，不落盘（功能 4 BYOK）
    $gateway = if ($Script:Conf.ContainsKey('GATEWAY_BASE_URL') -and -not [string]::IsNullOrWhiteSpace($Script:Conf['GATEWAY_BASE_URL'])) {
        $Script:Conf['GATEWAY_BASE_URL']
    } else { $Script:DefaultGatewayBase }
    $env:ANTHROPIC_BASE_URL = $gateway
    $env:ANTHROPIC_AUTH_TOKEN = $Script:AuthKey
    # 清掉宿主机残留的内置 anthropic 凭证（同 Pi 路径）：Claude Code 在双凭证残留下会把
    # x-api-key（残留脏 key）和 Authorization: Bearer（网关 key）一起发出去（本机 mock 实测），
    # 网关解析顺序未定——赌错就 401。清掉后只发 Bearer，与 5.1「仅 AUTH_TOKEN」设计一致。
    $env:ANTHROPIC_API_KEY = $null
    $env:ANTHROPIC_OAUTH_TOKEN = $null
    # 清掉宿主机/旧会话残留的模型选择，钉死套餐内模型（2026-11-04 实证：
    # 客户机 ANTHROPIC_MODEL=deepseek-v4-flash 残留 → 撞套餐白名单 → 402 被支付墙
    # 包装成「请支付¥5」误导文案；auto 路由命中 key 白名单外模型 → 403 被误分类为
    # 「sign in」。claude-sonnet-5 经 MODEL_MAP → glm-5.2，在两层白名单内。）
    $env:ANTHROPIC_MODEL = 'claude-sonnet-5'
    $env:ANTHROPIC_SMALL_FAST_MODEL = 'claude-sonnet-5'

    Initialize-ClaudeConfigDir

    if (-not (Test-ClaudeAvailable)) { Install-Claude }

    # 便携模式优先：直接运行 U盘 bin\claude.exe；exe 固化在盘上，禁用其自动更新
    $claudeCmd = Get-UsbClaudeExe
    if ($claudeCmd) {
        $env:DISABLE_AUTOUPDATER = '1'
        $env:CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC = '1'
        # 便携 Git（U盘 bin\PortableGit）前置 PATH：Bash 工具依赖其 bash/git，目标电脑无需安装
        # PortableGit 布局：bin\bash.exe（bash 入口）、cmd\git.exe、usr\bin\coreutils
        $pg = Join-Path $Script:UsbRoot 'bin\PortableGit'
        if (Test-Path (Join-Path $pg 'bin\bash.exe')) {
            $env:PATH = "$pg\cmd;$pg\bin;$pg\usr\bin;$env:PATH"
        }
    } else {
        $claudeCmd = 'claude'
    }

    # 系统提示词：U盘根 CLAUDE.md 优先，其次 config\claude-config\CLAUDE.md
    $sysPrompt = $null
    foreach ($cand in @((Join-Path $Script:UsbRoot 'CLAUDE.md'), (Join-Path $Script:ConfigDir 'claude-config\CLAUDE.md'))) {
        if (Test-Path $cand) { $sysPrompt = $cand; break }
    }

    # 组装 claude 启动参数（splatting，避免空参数展开问题）
    $claudeArgs = @()
    if ($sysPrompt) { $claudeArgs += @('--system-prompt', (Get-Content $sysPrompt -Raw)) }
    if ($Mode -eq 'readonly') {
        Write-Step '启动只读诊断会话（本会话禁止任何写操作，仅收集信息与给出建议）'
        # 只读约束通过 --append-system-prompt 注入（不修改U盘上的 CLAUDE.md）
        $claudeArgs += @('--append-system-prompt', '【只读诊断模式】你处于只读诊断模式：禁止执行任何写操作（不改注册表、不删改文件、不停启用服务/驱动），只允许收集信息、诊断并给出文字建议。')
    } elseif ($Mode -eq 'office') {
        # 办公助手模式（P-A A2）：注入 config\office\CLAUDE.md 人格，无需提权
        Write-Step '启动办公助手会话（写文档/表格/文案，退出会话后返回本菜单）'
        $officeMd = Join-Path $Script:ConfigDir 'office\CLAUDE.md'
        if (Test-Path $officeMd) {
            # 人格同样经 --append-system-prompt 注入（已验证参数，不修改U盘上的 CLAUDE.md）
            $claudeArgs += @('--append-system-prompt', (Get-Content $officeMd -Raw))
        } else {
            Write-Warn "config\office\CLAUDE.md 缺失，将以通用模式启动（无人格注入）。"
        }
    } elseif ($Mode -eq 'code') {
        # 编码模式（0.5.2）：主力编码用 Claude（重编码/工程级任务），无需提权
        # 0.5.3：编码场景授予完全控制（跳过权限确认，工程级连续作业不被打断）
        Write-Step '启动编码会话（软件开发 / 脚本编写，完全控制权限，退出会话后返回本菜单）'
        Write-Host '    [权限] 已授完全控制（--dangerously-skip-permissions）：' -ForegroundColor Yellow
        Write-Host '    文件读写/命令执行不再逐条确认' -ForegroundColor Yellow
        $claudeArgs += '--dangerously-skip-permissions'
    } else {
        Write-Step '启动维修会话（退出会话后返回本菜单）'
    }
    & $claudeCmd @claudeArgs
    # 会话结束回落菜单
    Write-Host ''
    Write-Ok '会话已结束，按回车返回主菜单'
    Read-Host | Out-Null
}

# ---------------- 12. 退出清理（R36-R38：功能 4，脚本只清理临时副本本身） ----------------

function Invoke-ExitCleanup() {
    Write-Step '正在清理本机临时文件 ...'
    # 显式清除 key 环境变量示意（进程退出即消亡，双保险）
    $env:ANTHROPIC_AUTH_TOKEN = $null
    $env:ANTHROPIC_BASE_URL   = $null
    $env:ANTHROPIC_API_KEY    = $null
    $env:ANTHROPIC_OAUTH_TOKEN = $null
    $env:ANTHROPIC_MODEL = $null
    $env:ANTHROPIC_SMALL_FAST_MODEL = $null
    # 删除 %TEMP%\ai-repair\（含 claude 配置临时副本与临时 CLAUDE_CONFIG_DIR 下的会话历史，customer 语义）
    # 0.5.5：先杀残留 node 进程再删；失败重试 3 次；结果如实上报（不再删一半还报"无残留"）
    $tempRemoved = $true
    if (Test-Path $Script:TempRoot) {
        $tempRemoved = $false
        for ($i = 1; $i -le 3; $i++) {
            try {
                Remove-Item $Script:TempRoot -Recurse -Force -ErrorAction Stop
                $tempRemoved = $true
                break
            } catch {
                if ($i -lt 3) { Stop-NodeAgentProcesses; Start-Sleep -Seconds 2 }
            }
        }
        if ($tempRemoved) { Write-Ok '已删除本机临时目录（%TEMP%\ai-repair\）' }
        else { Write-Warn "临时目录删除失败（文件被占用，已重试 3 次）。残留：$Script:TempRoot —— 请手动删除或重启电脑由系统清理 TEMP。" }
    }
    # enterprise 模式：本地记录/会话历史保留由收尾任务文本驱动，脚本不硬编码删除（方案功能 4 定稿）
    if ($Script:RecordMode -eq 'enterprise') {
        if (Test-UsbAutoLaunch) { Write-Host '    [企业运维模式] 保留本机「插入自动弹出」注册（师傅自用机常驻）。' -ForegroundColor Cyan }
        Write-Host '    [企业运维模式] 会话历史与维修记录按企业模式保留（可审计可续修），' -ForegroundColor Cyan
        Write-Host '    收尾清理请按维修会话中的收尾任务指引执行。' -ForegroundColor Cyan
    } else {
        # 0.5.1：上门模式无痕迹红线——若本机注册过「插入自动弹出」则顺带移除
        if (Test-UsbAutoLaunch) {
            try { Remove-UsbAutoLaunch; Write-Ok '已移除本机「插入自动弹出」注册（无痕迹红线）' }
            catch { Write-Warn "「插入自动弹出」注册移除失败（需手动清理）: $($_.Exception.Message)" }
        }
        if ($tempRemoved) { Write-Ok '上门服务模式：本机无维修痕迹残留（会话历史随临时目录一并清理）' }
        else { Write-Warn '上门服务模式：临时目录仍有残留（见上方警告），请手动删除后再离开客户机。' }
    }
    Write-Host ''
    Write-Host '===============================================' -ForegroundColor Green
    Write-Host '  感谢使用 AI 电脑维修U盘，再见！' -ForegroundColor Green
    Write-Host '===============================================' -ForegroundColor Green
    Read-Host (Msg 'tip_pause_exit')
    exit 0
}

# ---------------- 0.5 在线自更新（0.5.0：分层更新策略 · 第一/二层） ----------------
# 策略定稿 2026-10-16：轻资产（人格/技能，KB 级）启动时静默哈希同步；启动器本体有新版则
# 两段式替换后自重启；重组件（bin\ 下 OpenClaw/Pi/Node/Codex，30-160MB）不自动更新，
# 走菜单主动更新（后续实现）；GB 级 ISO 永不在线更新，Web 制作器重做 U盘是唯一升级通道。
# 红线：所有下载 sha256 校验（manifest 钉值）；exFAT 两段式替换（.new → Move-Item），
# 任何失败 → 告警后离线继续，绝不阻塞维修主流程。
function Update-SelfFromManifest {
    # 提权重入不检查：自替换+重启会丢失管理员身份，维修优先
    if ($Script:Elevated -or $NoUpdate) { return }
    if ([string]::IsNullOrWhiteSpace($PSCommandPath)) { return }   # 管道执行无法自替换

    Write-Step '检查更新 ...'
    $m = $null
    try {
        $m = Invoke-RestMethod -Uri $Script:UpdateManifestUrl -TimeoutSec 15 -ErrorAction Stop
    } catch {
        Write-Warn '检查更新失败（更新源不可达），离线模式继续。'
        return
    }
    $wc = New-Object System.Net.WebClient

    # ── 第二层：轻资产哈希同步（KB 级，静默；差异文件才下载） ──
    $synced = 0
    foreach ($a in @($m.assets)) {
        if (-not $a.path -or -not $a.url -or -not $a.sha256) { continue }
        try {
            $local = Join-Path $Script:UsbRoot $a.path
            $need = $true
            if (Test-Path $local) {
                $need = ((Get-FileHash -Path $local -Algorithm SHA256).Hash.ToLower() -ne $a.sha256.ToLower())
            }
            if ($need) {
                New-Item -ItemType Directory -Force -Path (Split-Path $local -Parent) | Out-Null
                $tmp = "$local.new"
                $wc.DownloadFile($a.url, $tmp)
                if ((Get-FileHash -Path $tmp -Algorithm SHA256).Hash.ToLower() -ne $a.sha256.ToLower()) {
                    Remove-Item $tmp -Force -ErrorAction SilentlyContinue
                    throw 'sha256 校验失败'
                }
                Move-Item $tmp $local -Force    # exFAT 两段式
                $synced++
            }
        } catch {
            Write-Warn "资产更新失败（$($a.path)）：$($_.Exception.Message)，保留本地现有版本。"
        }
    }
    if ($synced -gt 0) { Write-Ok "轻资产已同步 $synced 个文件（技能/人格最新版）。" }

    # ── 第一层：启动器本体更新（有新版：校验 + 两段式替换 + 自重启） ──
    try {
        if ($m.launcher -and $m.launcher.version -and ([version]$m.launcher.version -gt [version]$Script:ScriptVersion)) {
            Write-Host "  发现启动器新版本 $($m.launcher.version)（当前 $Script:ScriptVersion），" -ForegroundColor Yellow
    Write-Host "  正在升级 ..." -ForegroundColor Yellow
            $newFile = "$PSCommandPath.new"
            $wc.DownloadFile($m.launcher.url, $newFile)
            if ((Get-FileHash -Path $newFile -Algorithm SHA256).Hash.ToLower() -ne $m.launcher.sha256.ToLower()) {
                Remove-Item $newFile -Force -ErrorAction SilentlyContinue
                throw 'sha256 校验失败'
            }
            Move-Item $newFile $PSCommandPath -Force   # 运行中的 ps1 仅解析期持有句柄，可安全替换
            Write-Ok '启动器已升级，正在以新版本重启 ...'
            Start-Sleep -Seconds 1
            Start-Process -FilePath 'powershell.exe' -ArgumentList @(
                '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"", '-NoUpdate'
            )
            exit 0
        }
    } catch {
        Write-Warn "启动器升级失败：$($_.Exception.Message)，本次以当前版本继续。"
    }
}

# ---------------- 0.6 U盘插入自动弹出（0.5.1：本机记忆，opt-in） ----------------
# 原理：注册「事件触发计划任务」——System 的 Kernel-PnP 事件 410（设备启动，该日志默认开启）
# 命中后由核对脚本把关：插入卷的序列号 == 本U盘序列号 才启动 AI-Workstation.bat，其它U盘静默。
# 触发器不加 USBSTOR 过滤（UserData XPath 兼容性不稳），靠序列号门禁兜底（多弹一个隐藏 2 秒的
# powershell 进程，无感）。需管理员注册（维修模式内天然具备）；上门服务模式退出清理时顺带移除（无痕迹红线）。
$Script:AutoLaunchTaskName = 'AI-Repair-USB-AutoLaunch'

function Get-UsbVolumeSerial {
    # U盘根所在卷的序列号（注册与触发均用 Get-Volume 同一来源，口径一致）
    try {
        $dl = ($Script:UsbRoot -replace '^([A-Za-z]:).*$', '$1').Substring(0, 1)
        return (Get-Volume -DriveLetter $dl -ErrorAction Stop).SerialNumber
    } catch { return $null }
}

function Test-UsbAutoLaunch {
    return [bool](Get-ScheduledTask -TaskName $Script:AutoLaunchTaskName -ErrorAction SilentlyContinue)
}

function Register-UsbAutoLaunch {
    if (-not $Script:IsAdmin) { Write-Warn '注册需要管理员权限，请重选「维修模式」提权后再试。'; return $false }
    $serial = Get-UsbVolumeSerial
    if (-not $serial) { Write-Warn '无法读取U盘卷序列号，注册取消。'; return $false }
    # 核对脚本（任务动作执行）：单引号风格避免与任务参数外层双引号打架
    $inner = "`$s = '$serial'; " +
        "Start-Sleep -Seconds 2; " +
        "Get-Volume -ErrorAction SilentlyContinue | " +
        "Where-Object { `$_.SerialNumber -eq `$s -and `$_.DriveLetter } | " +
        "ForEach-Object { `$p = `$_.DriveLetter + ':\AI-Workstation.bat'; if (Test-Path `$p) { Start-Process `$p } }"
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' `
        -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -Command `"$inner`""
    # 事件触发器：New-ScheduledTaskTrigger 不支持事件类，需 CIM 实例
    $sub = "<QueryList><Query Id='0' Path='Microsoft-Windows-Kernel-PnP/Configuration'>" +
        "<Select Path='Microsoft-Windows-Kernel-PnP/Configuration'>*[System[EventID=410]]</Select>" +
        "</Query></QueryList>"
    $cls  = Get-CimClass -Namespace 'root/Microsoft/Windows/TaskScheduler' -ClassName 'MSFT_TaskEventTrigger'
    $trig = New-CimInstance -CimClass $cls -ClientOnly -Property @{ Subscription = $sub }
    Register-ScheduledTask -TaskName $Script:AutoLaunchTaskName -Action $action -Trigger $trig `
        -Settings (New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 2)) `
        -Description 'AI 维修U盘插入自动弹出（按卷序列号匹配本U盘，其它U盘不触发）' -Force | Out-Null
    return (Test-UsbAutoLaunch)
}

function Remove-UsbAutoLaunch {
    Unregister-ScheduledTask -TaskName $Script:AutoLaunchTaskName -Confirm:$false -ErrorAction Stop
}

# ---------------- 0. 版本输出 ----------------
Write-Host ""
Write-Host "===============================================" -ForegroundColor Cyan
Write-Host (Msg 'ban_title') -ForegroundColor Cyan
Write-Host ((Msg 'ban_ver') + $Script:ScriptVersion) -ForegroundColor Cyan
Write-Host (Msg 'ban_site') -ForegroundColor Cyan
Write-Host "===============================================" -ForegroundColor Cyan

# ---------------- 主流程 ----------------

# --- 激活闸门（R9-R21）：无 key → activate；有 key 直接进 ---
$Script:AuthKey = Read-AuthToken
if ([string]::IsNullOrWhiteSpace($Script:AuthKey)) {
    $Script:AuthKey = Invoke-Activation
} else {
    Write-Ok '已读取U盘凭证（auth_token）'
}

# --- 余额查询（R22）：每次启动必查 ---
Write-Step '正在查询剩余额度 ...'
$balance = Get-Balance -Key $Script:AuthKey
$remaining = $balance.remaining_weekly
Write-Ok "本周剩余额度: $remaining token（本月累计: $($balance.total_used_monthly)）"

# 低余额 / 用尽软着陆（R24/R25）
$lowBalance = $false
$exhausted  = $false
if ($remaining -is [int] -or $remaining -is [long] -or $remaining -is [double]) {
    if ($remaining -le 0) { $exhausted = $true }
    elseif ($remaining -lt 2000000) { $lowBalance = $true }   # <10% of 周 2000 万（宽松组基线）
}
if ($exhausted) {
    Write-Warn (Msg 'warn_exhausted')
    Show-UpgradeHint
    Write-Host (Msg 'tip_after_upgrade') -ForegroundColor Yellow
} elseif ($lowBalance) {
    Write-Warn ((Msg 'warn_low') -f $remaining)
    Show-UpgradeHint
}

# --- 邮箱验证（R23）：verification_required=true 时先行 ---
if ($balance.verification_required -eq $true) {
    $verified = Invoke-EmailVerification -Key $Script:AuthKey
    if (-not $verified) {
        Write-Warn '未完成邮箱验证：维修会话可能受限（超阈值未验证的 key 将被网关降档）。可稍后在菜单中重新触发。'
    }
}

# --- 在线更新检查（0.5.0）：轻资产静默同步 + 启动器自更新；失败离线继续 ---
Update-SelfFromManifest

# --- 模式菜单（P-A A2：菜单先于提权，选「维修模式」才触发 UAC） ---
# 激活/余额/邮箱验证对三种模式共用，已在上方完成；[2]/[3] 全程普通权限。
# -Elevated：提权重入（Start-Process -Verb RunAs 携带）直进维修模式，跳过模式菜单
$skipModeMenu = $Elevated.IsPresent
while ($true) {
    if ($skipModeMenu) { $choice = '1'; $skipModeMenu = $false }
    else {
        Write-Host ""
        Write-Host (Msg 'menu_mode_title') -ForegroundColor Cyan
        Write-Host (Msg 'menu_m1')
        $_m2 = (Msg 'menu_m2')
        if (-not ($Script:PiInstalled -and (Test-Path (Join-Path $Script:UsbRoot 'bin\node\node.exe')))) { $_m2 += (Msg 'menu_m2_nopi') }
        Write-Host $_m2
        Write-Host (Msg 'menu_m3')
        if ($Script:CodexInstalled) {
            Write-Host (Msg 'menu_m4')
        } elseif ($Script:CodexDeclined) {
            Write-Host (Msg 'menu_m4_off') -ForegroundColor DarkGray
        }
        if ($Script:OpenclawInstalled) {
            $_m5 = (Msg 'menu_m5')
            if (-not $Script:NodeInstalled) { $_m5 += (Msg 'menu_m5_nonode') }
            Write-Host $_m5
        } elseif ($Script:OpenclawDeclined) {
            Write-Host (Msg 'menu_m5_off') -ForegroundColor DarkGray
        }
        Write-Host (Msg 'menu_m6')
        Write-Host (Msg 'menu_m0')
        $choice = (Read-Host (Msg 'menu_pick')).Trim()
    }
    switch ($choice) {
        '1' {
            # 维修模式：未提权时此处按需请求 UAC（拒绝 → 降级只读诊断，沿用 R3/R4 语义）
            if (-not $Script:IsAdmin) {
                if ([string]::IsNullOrWhiteSpace($PSCommandPath)) {
                    # 从管道执行（无文件路径）时无法自提升 → 只读诊断降级
                    Write-Warn (Msg 'warn_pipe_admin')
                } else {
                    Write-Warn (Msg 'warn_uac_ask')
                    try {
                        # 自提升并传 -Elevated 标记：新进程直进维修模式，防循环
                        Start-Process -FilePath 'powershell.exe' -Verb RunAs -WindowStyle Normal -ArgumentList @(
                            '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"", '-Elevated'
                        )
                        exit 0    # 原低权进程退出，由提权后的新进程继续
                    } catch {
                        Write-Warn (Msg 'warn_uac_cancel')
                    }
                }
            }
            # --- 维修模式子菜单（R33：原主菜单） ---
            while ($true) {
                Write-Host ""
                Write-Host (Msg 'sub_title') -ForegroundColor Cyan
                Write-Host (Msg 'sub_1')
                if ($Script:IsAdmin) { Write-Host (Msg 'sub_2a') }
                else { Write-Host (Msg 'sub_2b') -ForegroundColor DarkGray }
                Write-Host (Msg 'sub_3')
                Write-Host ((Msg 'sub_4') -f $(if (Test-UsbAutoLaunch) { Msg 'sub_on' } else { Msg 'sub_state_off' }))
                Write-Host (Msg 'sub_0')
                $sub = (Read-Host (Msg 'menu_pick')).Trim()
                switch ($sub) {
                    '1' { Start-ClaudeSession -Mode 'readonly' }
                    '2' {
                        if (-not $Script:IsAdmin) {
                            Write-Warn (Msg 'warn_repair_admin')
                        } elseif ($exhausted) {
                            Write-Warn (Msg 'warn_exhausted_repair')
                            Show-UpgradeHint
                        } else {
                            Start-ClaudeSession -Mode 'repair'
                        }
                    }
                    '3' {
                        Write-Step '正在查询剩余额度 ...'
                        $b = Get-Balance -Key $Script:AuthKey
                        Write-Ok "本周剩余: $($b.remaining_weekly) token / 本月累计: $($b.total_used_monthly) / 有效期至: $($b.expires_at)"
                        if ($b.verification_required -eq $true) { Invoke-EmailVerification -Key $Script:AuthKey | Out-Null }
                    }
                    '4' {
                        # 0.5.1：插入自动弹出开关（toggle；注册需管理员，维修模式内已具备）
                        if (Test-UsbAutoLaunch) {
                            try { Remove-UsbAutoLaunch; Write-Ok (Msg 'toggle_off') }
                            catch { Write-Warn "移除失败：$($_.Exception.Message)" }
                        } elseif (Register-UsbAutoLaunch) {
                            Write-Ok (Msg 'toggle_on')
                        }
                    }
                    '0' { break }
                    default { Write-Warn (Msg 'warn_invalid_04') }
                }
            }
        }
        '2' {
            # 办公助手模式（P-A A2）：无需提权；用尽则拦截，低余额仅提醒
            if ($exhausted) {
                Write-Warn (Msg 'warn_exhausted_office')
                Show-UpgradeHint
            } else {
                if ($lowBalance) { Write-Warn ((Msg 'warn_low_gate') -f $remaining) }
                # 0.4.7 使用关系定稿：办公助理推荐 Pi（已装则直启，注入 office 人格），
                # 未装回落 Claude；维修/编码仍以 Claude 为主力
                if ($Script:PiInstalled -and (Test-Path (Join-Path $Script:UsbRoot 'bin\node\node.exe'))) {
                    Start-NodeAgentSession -Name pi -PersonaFile (Join-Path $Script:ConfigDir 'office\CLAUDE.md')
                } else {
                    Start-ClaudeSession -Mode 'office'
                }
            }
        }
        '3' {
            Write-Step '正在查询剩余额度 ...'
            $b = Get-Balance -Key $Script:AuthKey
            Write-Ok "本周剩余: $($b.remaining_weekly) token / 本月累计: $($b.total_used_monthly) / 有效期至: $($b.expires_at)"
            if ($b.verification_required -eq $true) { Invoke-EmailVerification -Key $Script:AuthKey | Out-Null }
        }
        '4' {
            if ($Script:CodexInstalled) { Start-CodexSession }
            elseif ($Script:CodexDeclined) { Write-Warn (Msg 'warn_no_codex') }
            else { Write-Warn (Msg 'warn_invalid') }
        }
        '5' {
            if ($Script:OpenclawInstalled) { Start-NodeAgentSession -Name 'openclaw' }
            elseif ($Script:OpenclawDeclined) { Write-Warn (Msg 'warn_no_openclaw') }
            else { Write-Warn (Msg 'warn_invalid') }
        }
        '6' {
            # 0.5.2 编码模式：主力编码 Claude（重编码/工程级）；闸门同办公模式（用尽拦截，低余额提醒）
            if ($exhausted) {
                Write-Warn (Msg 'warn_exhausted_code')
                Show-UpgradeHint
            } else {
                if ($lowBalance) { Write-Warn ((Msg 'warn_low_gate') -f $remaining) }
                Start-ClaudeSession -Mode 'code'
            }
        }
        '0' { Invoke-ExitCleanup }
        default { Write-Warn (Msg 'warn_invalid_06') }
    }
}
