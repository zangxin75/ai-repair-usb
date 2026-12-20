# make-debian-installer.ps1 版本: 0.1  (AI 电脑维修 U盘 · 临时 Debian 安装盘制作)
# 创建日期: 2026-10-17 / 版本 0.1 / 状态: 实验脚本 / 作者: Claude Code + kt
#
# 目的：把整只 U盘临时改造成纯 Debian 安装盘（dd 式整盘写入 netinst ISO），
#       绕开 Mac grub 直启时 d-i iso-scan 探测不到 exFAT/FAT32 分区的问题。
#       Mac 装完系统后，重跑 usb-v1.0.ps1 + build-mac-dualboot.ps1 即可恢复维修盘。
#
# 警告：整盘重写，U盘所有数据（Ventoy、数据分区、config/ 凭证）都会丢失！
#       运行前请确认 F:\config 等重要数据已备份。

try { $OutputEncoding = [Console]::OutputEncoding = [Text.Encoding]::UTF8; chcp 65001 > $null } catch {}
$ErrorActionPreference = 'Stop'
$IsoName = 'debian-13.7.0-amd64-netinst.iso'
$IsoUrl  = 'https://usb.tokeneff.com/downloads/' + $IsoName
$IsoSha  = 'a7ef94ac2fb9a7fec454552abd629b7cc9d5155c886165a45649f5ce6167e355'
$IsoSize = 792723456

function Write-Step([string]$m) { Write-Host "`n==> $m" -ForegroundColor Cyan }
function Write-Ok([string]$m)   { Write-Host "[OK] $m" -ForegroundColor Green }
function Die([string]$m) { Write-Host "[失败] $m" -ForegroundColor Red; Read-Host '按回车键退出'; exit 1 }

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
           ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { Die '请以管理员身份运行 PowerShell。' }

# ---------------- 1. 定位 U盘（USB 总线） ----------------
Write-Step '正在定位 USB 磁盘 ...'
$usbDisks = @(Get-Disk | Where-Object { $_.BusType -eq 'USB' })
if ($usbDisks.Count -eq 0) { Die '未检测到 USB 磁盘。' }
if ($usbDisks.Count -gt 1) { Die "检测到 $($usbDisks.Count) 只 USB 磁盘，请只保留目标 U盘后重试。" }
$target = $usbDisks[0]
Write-Host ("  目标: 磁盘 {0}  {1}  {2:N1}GB" -f $target.DiskNumber, $target.FriendlyName, ($target.Size/1GB))

$ans = Read-Host ("确认【整盘重写】磁盘 {0}？所有数据将丢失，config/ 等已备份 (y/N)" -f $target.DiskNumber)
if ($ans -notin @('y','Y')) { Die '用户取消。' }

# ---------------- 2. 准备 ISO（本地有则校验，无则下载） ----------------
$isoPath = Join-Path $env:TEMP $IsoName
$dl = $false
$local = Get-ChildItem -LiteralPath "$($env:USERPROFILE)\Downloads", 'C:\ISO', 'F:\ISO' -Filter $IsoName -ErrorAction SilentlyContinue | Select-Object -First 1
if ($local) { $isoPath = $local.FullName } else {
    Write-Step "正在下载 $IsoName（约 756MB）..."
    $ProgressPreference = 'SilentlyContinue'
    & curl.exe -L --fail --retry 3 -o $isoPath $IsoUrl
    if ($LASTEXITCODE -ne 0) { Die 'ISO 下载失败，检查网络后重试。' }
    $dl = $true
}
$len = (Get-Item $isoPath).Length
if ($len -ne $IsoSize) { Die "ISO 尺寸不符（$len），删除后重试。" }
$actual = (Get-FileHash $isoPath -Algorithm SHA256).Hash.ToLower()
if ($actual -ne $IsoSha) { Die "ISO sha256 校验失败（$actual）。" }
Write-Ok "ISO 就绪: $isoPath"

# ISO 若在目标 U盘上，必须先复制到本地——后面清盘会把 F: 干掉
if ($isoPath -match '^([A-Z]):\\' -and (Get-Partition -DiskNumber $target.DiskNumber -ErrorAction SilentlyContinue |
        Where-Object DriveLetter | ForEach-Object { $_.DriveLetter }) -contains $Matches[1]) {
    Write-Step 'ISO 在目标 U盘上，先复制到本地临时目录 ...'
    $tmp = Join-Path $env:TEMP "iso-$IsoName"
    Copy-Item $isoPath $tmp -Force
    $isoPath = $tmp
    $actual = (Get-FileHash $isoPath -Algorithm SHA256).Hash.ToLower()
    if ($actual -ne $IsoSha) { Die '复制后校验失败。' }
    Write-Ok '已复制并校验'
}

# ---------------- 3. 清盘（diskpart，把 ISO 的分区表直接写进去） ----------------
Write-Step '正在清空磁盘分区表 ...'
' select disk ' + $target.DiskNumber + "`n clean" | diskpart | Out-Null
Write-Ok '磁盘已清空'

# ---------------- 4. 整盘原始写入（dd 式，绕过 Windows 对 ISO9660 的无知） ----------------
Write-Step '正在整盘写入 ISO（756MB，视 U盘速度 2~10 分钟，请勿拔盘）...'
$diskNo = $target.DiskNumber
# 解除卷占用：卸载所有该盘卷的挂载点
Get-Partition -DiskNumber $diskNo -ErrorAction SilentlyContinue |
    Where-Object DriveLetter |
    ForEach-Object { " select volume $($_.DriveLetter)`n remove letter=$($_.DriveLetter)" } | diskpart | Out-Null

$rawPath = "\\.\PHYSICALDRIVE$diskNo"
$out = [IO.FileStream]::new($rawPath, [IO.FileMode]::Open, [IO.FileAccess]::Write, [IO.FileShare]::ReadWrite)
$in = [IO.FileStream]::new($isoPath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
$buf = New-Object byte[] (4MB)
$total = $in.Length; $done = 0
while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) {
    $out.Write($buf, 0, $n); $done += $n
    if (($done / 1MB) % 64 -lt 4) { Write-Host ("  进度: {0:N0}/{1:N0} MB" -f ($done/1MB), ($total/1MB)) }
}
$in.Close()
# 刷新分区表并落盘
$out.Flush(); $out.Close()
" rescan" | diskpart | Out-Null
Write-Ok '写入完成'

Write-Host ''
Write-Host '================ 完成 ================' -ForegroundColor Green
Write-Host 'Mac 使用：插入 U盘 → 开机长按 Option → 选 EFI Boot → 进入 Debian 安装器'
Write-Host '  安装介质就是 U盘本身，不再有 iso-scan 探测问题。'
Write-Host '  安装走法：中文简体 → 使用整个磁盘 → 选【内置 SSD】→ 清华镜像 → GNOME + SSH'
Write-Host ''
Write-Host '装完恢复维修盘：管理员 PowerShell 依次重跑两只脚本（usb-v1.0.ps1、'
Write-Host '  build-mac-dualboot.ps1），'
Write-Host '  再把备份的 config\ 拷回 F:\config。'
Read-Host '按回车键退出'
