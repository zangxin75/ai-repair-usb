#!/usr/bin/env bash
# smoke.sh — Live 端脚本最小运行级冒烟测试（实施计划 R8a）
# 用途：在构建机上用 mock 夹具运行各脚本的可测逻辑，在真机验收前拦截运行级缺陷
# 用法：bash tests/smoke.sh   （在项目 05-tools/ 目录下执行）
set -uo pipefail

cd "$(dirname "$0")/.."
BIN="build/live/usr/local/bin"
PASS=0; FAIL=0
ok()   { echo "  ✓ $1"; PASS=$((PASS+1)); }
bad()  { echo "  ✗ $1"; FAIL=$((FAIL+1)); }
# 断言逐文件生效：grep 多文件时命中任一即返回 0，「双侧/三端齐备」类检查会单侧放行（1.7.3 审计）
require_each() {  # $1=计分变量名 $2=BRE 模式 $3=失败文案，其余=相对 $MAKER 的文件
  local __s="$1" __pat="$2" __msg="$3"; shift 3
  local __f
  for __f in "$@"; do
    if ! grep -q "$__pat" "$MAKER/$__f"; then
      eval "$__s=0"
      bad "$__f $__msg"
    fi
  done
}

# 否定型正则断言依赖 GNU grep（ugrep 对组内 ^ 交替整体失配 → 静默恒真，2026-11-25 实证）
grep --version 2>/dev/null | head -n1 | grep -q 'GNU grep' \
  || { echo "✗ 需要 GNU grep 运行本冒烟（ugrep 等会让否定型正则检查静默失效）"; exit 1; }

echo "=== 冒烟测试 1/4：--help 全量可运行 ==="
for f in "$BIN"/*.sh; do
  if bash "$f" --help >/dev/null 2>&1; then ok "$(basename "$f") --help"; else bad "$(basename "$f") --help 退出非零"; fi
done

echo "=== 冒烟测试 2/4：check-network.sh 五级逻辑（mock curl/ip/getent） ==="
MOCK=$(mktemp -d)
trap 'rm -rf "$MOCK"' EXIT
# mock：链路 UP、路由正常、DNS 正常、公网通、网关 401（视为通过）
cat > "$MOCK/ip" <<'EOF'
#!/bin/bash
if [[ "$1 $2" == "link show" ]]; then echo "2: eth0: <BROADCAST,UP> state UP"; exit 0; fi
if [[ "$1" == "route" ]]; then echo "default via 192.168.1.1 dev eth0"; exit 0; fi
EOF
cat > "$MOCK/getent" <<'EOF'
#!/bin/bash
echo "1.2.3.4 tokeneff.com"
EOF
cat > "$MOCK/curl" <<'EOF'
#!/bin/bash
# 区分第4级（公网）与第5级（网关API）：按 URL 返回不同码
for a in "$@"; do [[ "$a" == *tokeneff.com/v1/messages* ]] && { echo 401; exit 0; }; done
echo 200
EOF
chmod +x "$MOCK"/*
if PATH="$MOCK:$PATH" bash "$BIN/check-network.sh" --quiet; then
  ok "check-network 全通路径（mock 网关 401 → 通过）"
else
  bad "check-network 全通路径应退出 0"
fi
# mock 网关 500 → 应失败（退出码非零）
cat > "$MOCK/curl" <<'EOF'
#!/bin/bash
for a in "$@"; do [[ "$a" == *tokeneff.com/v1/messages* ]] && { echo 500; exit 0; }; done
echo 200
EOF
if PATH="$MOCK:$PATH" bash "$BIN/check-network.sh" --quiet >/dev/null 2>&1; then
  bad "check-network 网关 500 应判失败却通过了"
else
  ok "check-network 网关 500 正确判失败"
fi

echo "=== 冒烟测试 3/4：mount-ventoy-data.sh 幂等分支（已挂载时直接退出 0） ==="
# mock mountpoint 返回已挂载；脚本自提权用真 sudo（mock sudo 会因 EUID 不变造成无限递归）
cat > "$MOCK/mountpoint" <<'EOF'
#!/bin/bash
exit 0
EOF
chmod +x "$MOCK/mountpoint"
if sudo -n true 2>/dev/null; then
  if sudo -n env PATH="$MOCK:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
       bash "$BIN/mount-ventoy-data.sh" >/dev/null 2>&1; then
    ok "mount-ventoy-data 幂等分支（已挂载 → exit 0）"
  else
    bad "mount-ventoy-data 幂等分支应退出 0"
  fi
else
  echo "  - 本机 sudo 需密码，跳过该项（真机 Live 环境 live 用户免密 sudo，P2 验证）"
fi

echo "=== 冒烟测试 4/4：任务文本首行前缀一致性 ==="
PREFIX_OK=1
for t in build/live/usr/local/share/tasks/*.txt; do
  head -1 "$t" | grep -q "（系统流程，请直接开始执行，不要复述任务）" || { PREFIX_OK=0; bad "前缀缺失: $t"; }
done
[[ $PREFIX_OK -eq 1 ]] && ok "5 个任务文本首行前缀全部一致"

echo "=== 冒烟测试 5/8：技能 SKILL.md 结构（6 个） ==="
SKILLS="build/live/etc/skel/.claude/skills"
# 共享白名单：连续英文词检查的豁免 + 存在性校验的三类目标（防两处漂移，v1.1 计划 S3）
#   命令→包名映射（核对 package-lists）
CMD_PKG="smartctl:smartmontools ddrescue:gddrescue photorec:testdisk"
#   直名即包名（核对 package-lists）
CMD_DIRECT="testdisk rsync lshw sensors ntfs-3g"
#   脚本（核对 build/live/usr/local/bin）
CMD_SCRIPTS="disk-check.sh backup-user-data.sh install-windows.sh bitlocker-unlock.sh check-network.sh win-reset-password.sh"
#   基础系统隐式依赖，仅豁免英文词检查，不做存在性核对（grep package-lists 会误报）
CMD_EXEMPT="lsblk dmesg journalctl lspci badblocks ntfsfix efibootmgr wimlib"

# 检查 5-1：恰好 6 个技能目录、SKILL.md 存在、frontmatter 合法（name=目录名、description 非空 ≤60 字）
SKILL_NAMES="systematic-debugging verification-before-completion smart-diagnosis data-rescue reinstall-guardrail network-triage"
n=0
for d in "$SKILLS"/*/; do n=$((n+1)); done
[[ $n -eq 6 ]] && ok "技能目录恰好 6 个" || bad "技能目录数=$n（应为 6，防第 7 个混入）"
FM_OK=1
for s in $SKILL_NAMES; do
  f="$SKILLS/$s/SKILL.md"
  [[ -f "$f" ]] || { FM_OK=0; bad "缺失 $f"; continue; }
  name=$(awk '/^name:/{sub(/^name: */,"");print;exit}' "$f")
  [[ "$name" == "$s" ]] || { FM_OK=0; bad "$s: name=\"$name\" 与目录名不一致"; }
  desc=$(awk '/^description:/{sub(/^description: */,"");print;exit}' "$f")
  dlen=$(printf '%s' "$desc" | wc -m)
  [[ -n "$desc" && $dlen -le 60 ]] || { FM_OK=0; bad "$s: description 空或 ${dlen} 字（>60）"; }
done
[[ $FM_OK -eq 1 ]] && ok "6 个 SKILL.md 存在且 frontmatter 合法（name 一致、description ≤60 字）"

# 检查 5-2：正文 ≤120 行；连续 ≥4 个英文单词的行 = 0（白名单豁免）
LEN_OK=1; EN_OK=1
for s in $SKILL_NAMES; do
  f="$SKILLS/$s/SKILL.md"
  lines=$(wc -l < "$f")
  [[ $lines -le 120 ]] || { LEN_OK=0; bad "$s: 正文 $lines 行（>120）"; }
  # 提取白名单词逐一替换成占位符后再查连续 4 个英文词
  tmp=$(mktemp)
  cp "$f" "$tmp"
  for w in $CMD_PKG $CMD_DIRECT $CMD_SCRIPTS $CMD_EXEMPT; do
    c=${w%%:*}   # 映射条目取冒号前的命令名
    sed -i "s/\b${c//./\\.}\b/温/g" "$tmp"
  done
  if grep -nE '[A-Za-z]+ +[A-Za-z]+ +[A-Za-z]+ +[A-Za-z]+' "$tmp" >/dev/null; then
    EN_OK=0; bad "$s: 存在连续 ≥4 英文单词的行（疑似未本地化）: $(grep -nE '[A-Za-z]+ +[A-Za-z]+ +[A-Za-z]+ +[A-Za-z]+' "$tmp" | head -1)"
  fi
  rm -f "$tmp"
done
[[ $LEN_OK -eq 1 ]] && ok "6 个正文均 ≤120 行"
[[ $EN_OK -eq 1 ]] && ok "无连续 ≥4 英文单词的行（白名单豁免）"

# 检查 5-3：正文引用的命令/脚本存在（映射表三类目标）
PKG_LIST="live-build-config/config/package-lists"
REF_OK=1
for entry in $CMD_PKG; do
  c=${entry%%:*}; p=${entry##*:}
  grep -rqw -- "$c" "$SKILLS" || continue   # 正文未引用则不校验
  grep -rqw -- "$p" "$PKG_LIST"/*.list.chroot || { REF_OK=0; bad "命令 $c 已被引用但包 $p 不在 package-lists"; }
done
for c in $CMD_DIRECT; do
  grep -rqw -- "$c" "$SKILLS" || continue
  grep -rqw -- "$c" "$PKG_LIST"/*.list.chroot || { REF_OK=0; bad "命令 $c 已被引用但包不在 package-lists"; }
done
for sc in $CMD_SCRIPTS; do
  grep -rqw -- "$sc" "$SKILLS" || continue
  [[ -f "$BIN/$sc" ]] || { REF_OK=0; bad "脚本 $sc 已被引用但不在 $BIN"; }
done
[[ $REF_OK -eq 1 ]] && ok "正文引用的命令/脚本全部存在（映射表三类目标）"

# 检查 5-4：负例 description 禁词（防误触发）
NEG_OK=1
DR_DESC=$(awk '/^description:/{sub(/^description: */,"");print;exit}' "$SKILLS/data-rescue/SKILL.md")
RG_DESC=$(awk '/^description:/{sub(/^description: */,"");print;exit}' "$SKILLS/reinstall-guardrail/SKILL.md")
[[ "$DR_DESC" == *重装* ]] && { NEG_OK=0; bad "data-rescue description 含「重装」（会误触发数据抢救）"; }
[[ "$RG_DESC" == *坏道* || "$RG_DESC" == *异响* ]] && { NEG_OK=0; bad "reinstall-guardrail description 含「坏道/异响」"; }
[[ $NEG_OK -eq 1 ]] && ok "负例禁词零命中（重装×data-rescue、坏道异响×reinstall-guardrail）"

# ───────────────────────── 第 6 节：maker 产物断言（P-A A5，计划 §2） ─────────────────────────
MAKER="build/maker"

# 检查 6-1：容量两段预检——无硬编码 8GB 门槛；MinBaseGB=5 + 动态复查存在
S61=1
grep -q 'MinBaseGB' "$MAKER/usb-v1.0.ps1" || { S61=0; bad "usb-v1.0.ps1 缺 MinBaseGB 常量"; }
grep -Eq 'MinBaseGB[[:space:]]*=[[:space:]]*5' "$MAKER/usb-v1.0.ps1" || { S61=0; bad "usb-v1.0.ps1 MinBaseGB 应为 5"; }
grep -Eq 'MIN_BASE_GB=5' "$MAKER/usb-v1.0.sh" || { S61=0; bad "usb-v1.0.sh 缺 MIN_BASE_GB=5"; }
grep -n 'MinDiskGB\|MIN_DISK_GB' "$MAKER/usb-v1.0.ps1" "$MAKER/usb-v1.0.sh" | grep -qv '#' && { S61=0; bad "仍残留 MinDiskGB/MIN_DISK_GB 引用"; }
grep -q '容量动态复查' "$MAKER/usb-v1.0.ps1" || { S61=0; bad "usb-v1.0.ps1 缺容量动态复查段"; }
grep -q '容量动态复查' "$MAKER/usb-v1.0.sh" || { S61=0; bad "usb-v1.0.sh 缺容量动态复查段"; }
[[ $S61 -eq 1 ]] && ok "两段容量预检（选盘前 MinBaseGB=5 + 勾选后动态复查）"

# 检查 6-2：usb-v1.0.sh 支持 --agents
grep -q -- '--agents' "$MAKER/usb-v1.0.sh" && ok "usb-v1.0.sh 支持 --agents 参数" || bad "usb-v1.0.sh 缺 --agents 支持"

# 检查 6-3：两制作器均写 agents.json 与 isos.json
S63=1
for f in usb-v1.0.ps1 usb-v1.0.sh; do
  grep -q 'agents.json' "$MAKER/$f" || { S63=0; bad "$f 缺 agents.json 写入"; }
  grep -q 'isos.json' "$MAKER/$f" || { S63=0; bad "$f 缺 isos.json 写入"; }
done
[[ $S63 -eq 1 ]] && ok "两制作器均生成 agents.json / isos.json"

# 检查 6-4：提权重构——bat 无提权块；ps1 中 RunAs 仅在维修模式分支（锚文本序：模式菜单提示行号 < RunAs 行号）
S64=1
for b in repair-on-windows.bat AI-Workstation.bat; do
  grep -qe '-Verb RunAs' -e 'net session' "$MAKER/$b" && { S64=0; bad "$b 仍含提权块（-Verb RunAs / net session）"; }
  grep -q 'repair-on-windows.ps1' "$MAKER/$b" || { S64=0; bad "$b 未调用 repair-on-windows.ps1"; }
done
MENU_LINE=$(grep -n -- '模式菜单' "$MAKER/repair-on-windows.ps1" | head -1 | cut -d: -f1)
RUNAS_LINE=$(grep -n -- '-Verb RunAs' "$MAKER/repair-on-windows.ps1" | head -1 | cut -d: -f1)
[[ -n "$MENU_LINE" && -n "$RUNAS_LINE" && "$MENU_LINE" -lt "$RUNAS_LINE" ]] || { S64=0; bad "ps1 模式菜单锚文本行号($MENU_LINE) 应先于 RunAs($RUNAS_LINE)"; }
[[ $S64 -eq 1 ]] && ok "提权链重构（bat 无提权块；ps1 RunAs 仅在维修模式分支）"

# 检查 6-5：config.toml 模板内容（网关域名正确 + wire_api）
S65=1
for f in usb-v1.0.ps1 usb-v1.0.sh; do
  grep -q 'wire_api = "responses"' "$MAKER/$f" || { S65=0; bad "$f config.toml 模板缺 wire_api"; }
  grep -q 'base_url = "https://tokeneff.com/v1"' "$MAKER/$f" || { S65=0; bad "$f config.toml 模板 base_url 非法"; }
  grep -q 'api\.tokeneff\.com' "$MAKER/$f" && { S65=0; bad "$f 出现不存在的 api.tokeneff.com"; }
done
[[ $S65 -eq 1 ]] && ok "config.toml 模板（wire_api=responses / tokeneff.com/v1 / 无 api 子域）"

# 检查 6-6：AI-Workstation.bat 与 repair-on-windows.bat 逐字节一致且均调 ps1
if cmp -s "$MAKER/AI-Workstation.bat" "$MAKER/repair-on-windows.bat"; then
  ok "AI-Workstation.bat 与 repair-on-windows.bat 内容一致（cmp）"
else
  bad "AI-Workstation.bat 与 repair-on-windows.bat 内容不一致"
fi

# 检查 6-7：ventoy.json 生成段含「安装 Debian 12」别名分支（变量化条件）
S67=1
grep -q '安装 Debian 12' "$MAKER/usb-v1.0.ps1" || { S67=0; bad "usb-v1.0.ps1 ventoy 别名缺 Debian 分支"; }
grep -q '安装 Debian 12' "$MAKER/usb-v1.0.sh" || { S67=0; bad "usb-v1.0.sh ventoy 别名缺 Debian 分支"; }
[[ $S67 -eq 1 ]] && ok "ventoy.json 含「安装 Debian 12」条件别名分支"

# ───────────────────────── 第 7 节：P-B 产物断言（多Agent工作站 P-B：OpenClaw/Pi/Node） ─────────────────────────

# 检查 7-1：manifest 1.1.0 含 node/openclaw/pi 组件（url + sha256 非空，供应链钉值）
S71=1
for comp in node openclaw pi; do
  python3 - "$MAKER/manifest.json" "$comp" <<'PYCHK' || { S71=0; bad "manifest.json 组件 $comp 缺失或未钉 sha256"; }
import json, sys
m = json.load(open(sys.argv[1], encoding='utf-8'))
for c in m['components']:
    if c['name'] == sys.argv[2] and c.get('url') and len(c.get('sha256','')) == 64:
        sys.exit(0)
sys.exit(1)
PYCHK
done
grep -q '"version": "1.3.1"' "$MAKER/manifest.json" || { S71=0; bad "manifest 版本应为 1.3.1"; }
[[ $S71 -eq 1 ]] && ok "manifest 1.3.1：node/openclaw/pi 组件已钉 url+sha256"

# 检查 7-1b：manifest launcher 钉值 = repair-on-windows.ps1 实物（sha256+sizeBytes 双钉）
# ——发布红线：launcher 自更新按此钉值校验下载；钉与实物漂移则线上自更新必失败（2026-12-21 发布前自审曾实捉）
S71B=1
python3 - "$MAKER/manifest.json" "$MAKER/repair-on-windows.ps1" <<'PYCHK' || { S71B=0; bad "manifest launcher 钉值与 repair-on-windows.ps1 实物不符"; }
import json, sys, hashlib
m = json.load(open(sys.argv[1], encoding='utf-8'))
data = open(sys.argv[2], 'rb').read()
l = m['launcher']
if l.get('sha256') == hashlib.sha256(data).hexdigest() and l.get('sizeBytes') == len(data):
    sys.exit(0)
print(f"漂移: 钉(sha={l.get('sha256','')[:16]} size={l.get('sizeBytes')}) vs 实物(sha={hashlib.sha256(data).hexdigest()[:16]} size={len(data)})", file=sys.stderr)
sys.exit(1)
PYCHK
[[ $S71B -eq 1 ]] && ok "manifest launcher 钉值与 repair-on-windows.ps1 实物一致"

echo
echo "=== 离线联网 N1：backports 钉版与 rfkill（设计 §4） ==="
S_N1=1
ARC="live-build-config/config/archives"
grep -q 'bookworm-backports.*non-free-firmware' "$ARC/backports.list.chroot" 2>/dev/null \
  || { S_N1=0; bad "backports.list.chroot 缺 bookworm-backports + non-free-firmware"; }
python3 - "$ARC/backports.pref.chroot" <<'PYCHK' 2>/dev/null || { S_N1=0; bad "backports.pref 钉版越白名单（只许 linux-image*/firmware-*/wireless-regdb）"; }
import re,sys
t=open(sys.argv[1],encoding='utf-8').read()
stanzas=re.findall(r'^Package:\s*(.+)$',t,re.M)
assert stanzas, 'no Package line'
for s in stanzas:
    pkgs=s.split()
    assert all(re.match(r'^(linux-image|firmware-|wireless-regdb)',p) for p in pkgs), pkgs
# 负钉收窄版生效语义（终审 I2）：tesla-535 不得出现在任何 -1 stanza（旧 stanza 残留会把它钉死）
for stanza in t.split('\n\n'):
    if 'Pin-Priority: -1' in stanza:
        assert 'firmware-nvidia-tesla-535-gsp' not in stanza, stanza
assert 'Pin-Priority: 990' in t
PYCHK
grep -q '^rfkill$' live-build-config/config/package-lists/main.list.chroot \
  || { S_N1=0; bad "main.list.chroot 缺 rfkill"; }
grep -q '^libatomic1$' live-build-config/config/package-lists/main.list.chroot \
  || { S_N1=0; bad "main.list.chroot 缺 libatomic1（node 运行时依赖，缺则 hook 构建失败）"; }
[[ $S_N1 -eq 1 ]] && ok "N1 backports 两文件 + rfkill 齐备"

echo
echo "=== 离线联网 N2：net-driver-fix 枚举与三分支（设计 §5.2/§5.3） ==="
FIX="$BIN/net-driver-fix.sh"
# 守卫：jq 在 ISO 包清单内（main.list.chroot），宿主也须具备（建议7）
command -v jq >/dev/null 2>&1 || { echo "✗ 需要 jq 运行本冒烟（ISO 包清单已含）"; exit 1; }
# 守卫：mawk 兼容——展开正则必须能被 mawk 匹配（GC-13；宿主默认 awk 若是 gawk，用 mawk 显式复核）
if command -v mawk >/dev/null 2>&1; then
  [ "$(echo '01:00.0 Network controller [0280]: Intel BE200 [8086:272b] (rev 01)' \
     | mawk 'match($0, /\[[0-9a-f][0-9a-f][0-9a-f][0-9a-f]:[0-9a-f][0-9a-f][0-9a-f][0-9a-f]\]/) { print substr($0,RSTART+1,RLENGTH-2) }')" \
     = "8086:272b" ] || { echo "✗ mawk 兼容守卫失败（枚举正则在 mawk 下失配）"; exit 1; }
fi
MOCK2=$(mktemp -d)
# 夹具 index.json：BE200（min_kernel 6.5 可修）、未来卡（min_kernel 6.99 内核太旧）
mkdir -p "$MOCK2/firmware/iwlwifi" "$MOCK2/log"
cat > "$MOCK2/index.json" <<'EOF'
{"version":"2026-12-21","devices":[
 {"id":"8086:272b","bus":"pci","name":"Intel BE200","module":"iwlwifi","firmware":["iwlwifi/*"],"min_kernel":"6.5"},
 {"id":"8086:9999","bus":"pci","name":"FutureCard","module":"iwlwifi","firmware":["iwlwifi/*"],"min_kernel":"6.99"}
]}
EOF
# 夹具 lspci -nnk：绑定正常卡 + 未绑定 BE200 + 未绑定未来卡 + 未绑定未知卡
cat > "$MOCK2/lspci" <<'EOF'
#!/usr/bin/env bash
cat <<'LSPCI'
00:14.3 Network controller [0280]: Intel AX210 [8086:2725] (rev 1a)
	Kernel driver in use: iwlwifi
01:00.0 Network controller [0280]: Intel BE200 [8086:272b] (rev 01)
02:00.0 Network controller [0280]: FutureCard [8086:9999]
03:00.0 Network controller [0280]: MysteryCard [1de4:0001]
LSPCI
EOF
cat > "$MOCK2/uname" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" = "-r" ] && echo "6.12.95-amd64" || /usr/bin/uname "$@"
EOF
cat > "$MOCK2/sudo" <<'EOF'
#!/usr/bin/env bash
exec "$@"
EOF
chmod +x "$MOCK2/lspci" "$MOCK2/uname" "$MOCK2/sudo"
S_N2=1
OUT=$(PATH="$MOCK2:$PATH" FW_ROOT="$MOCK2/firmware" INDEX_JSON="$MOCK2/index.json" \
      NET_BRINGUP_LOG="$MOCK2/log/net.log" LIB_FIRMWARE="$MOCK2/firmware" \
      bash "$FIX" 2>&1)
# 分支断言：未收录记日志 / 内核太旧中文提示 / 可修的进修复（T3 前为「待修复」桩输出）
printf '%s' "$OUT" | grep -q '未发现待修复\|检测到未驱动网卡' || { S_N2=0; bad "枚举无输出"; }
printf '%s' "$OUT" | grep -q '需更新版本维修系统' || { S_N2=0; bad "内核太旧分支缺中文提示"; }
grep -q '1de4:0001' "$MOCK2/log/net.log" 2>/dev/null || { S_N2=0; bad "未收录 ID 未记日志"; }
# 版本比较锁定 sort -V 语义（字典序 "6.10"<"6.9" 是错的）
bash "$FIX" --ver-le 6.9 6.10 2>/dev/null && \
! bash "$FIX" --ver-le 6.10 6.9 2>/dev/null || { S_N2=0; bad "--ver-le 版本比较语义错"; }
[[ $S_N2 -eq 1 ]] && ok "N2 枚举 + 三分支 + sort -V 版本比较"
rm -rf "$MOCK2"

# S1 用例（设计 §5.3-4）：模块可卸载 → 调用顺序 cp→modprobe -r→modprobe→settle
MOCK3=$(mktemp -d)
mkdir -p "$MOCK3/fw/iwlwifi" "$MOCK3/fw/rtw89" "$MOCK3/fw/ath11k/WCN6855/hw2.1" "$MOCK3/libfw" "$MOCK3/log"
touch "$MOCK3/fw/iwlwifi/iwlwifi-bz-b0-fm-c0-96.ucode"
touch "$MOCK3/fw/rtw89/rtw8852b_fw.bin"
touch "$MOCK3/fw/ath11k/WCN6855/hw2.1/board-2.bin"
cat > "$MOCK3/index.json" <<'EOF'
{"version":"t","devices":[
{"id":"8086:272b","bus":"pci","name":"Intel BE200","module":"iwlwifi","firmware":["iwlwifi/*"],"min_kernel":"6.5"},
{"id":"10ec:b852","bus":"pci","name":"Realtek RTL8852BE","module":"rtw89_8852be","firmware":["rtw89/*"],"min_kernel":"5.17"},
{"id":"17cb:1103","bus":"pci","name":"Qualcomm QCNCM865","module":"ath11k_pci","firmware":["ath11k/*"],"min_kernel":"6.3"}]}
EOF
cat > "$MOCK3/lspci" <<'EOF'
#!/usr/bin/env bash
cat <<'LSPCI'
01:00.0 Network controller [0280]: Intel BE200 [8086:272b] (rev 01)
02:00.0 Network controller [0280]: Realtek RTL8852BE [10ec:b852] (rev 01)
03:00.0 Network controller [0280]: Qualcomm QCNCM865 [17cb:1103] (rev 01)
LSPCI
EOF
cat > "$MOCK3/sudo" <<'EOF'
#!/usr/bin/env bash
echo "sudo $*" >> "$MOCK_LOG"
exec "$@"
EOF
cat > "$MOCK3/modprobe" <<'EOF'
#!/usr/bin/env bash
echo "modprobe $*" >> "$MOCK_LOG"
[ "${MOCK_RMMOD_FAIL:-0}" = 1 ] && [ "$1" = "-r" ] && exit 1
exit 0
EOF
cat > "$MOCK3/udevadm" <<'EOF'
#!/usr/bin/env bash
echo "udevadm $*" >> "$MOCK_LOG"
exit 0
EOF
cat > "$MOCK3/ip" <<'EOF'
#!/usr/bin/env bash
[ "$1 $2" = "link show" ] && echo "2: wlan0: <BROADCAST,UP> state UP"
EOF
cat > "$MOCK3/uname" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" = "-r" ] && echo "6.12.95-amd64" || /usr/bin/uname "$@"
EOF
cat > "$MOCK3/tee" <<'EOF'
#!/usr/bin/env bash
echo "tee $(cat)" >> "$MOCK_LOG"
exec /usr/bin/tee "$@"
EOF
chmod +x "$MOCK3"/{lspci,sudo,modprobe,udevadm,ip,uname,tee}
S_N2B=1
export MOCK_LOG="$MOCK3/log/calls.log"
PATH="$MOCK3:$PATH" FW_ROOT="$MOCK3/fw" INDEX_JSON="$MOCK3/index.json" \
  LIB_FIRMWARE="$MOCK3/libfw" NET_BRINGUP_LOG="$MOCK3/log/net.log" \
  bash "$FIX" >/dev/null 2>&1
# 调用顺序断言：modprobe -r 必须在 modprobe 之前（S1：已加载模块不重 probe）
grep -q 'modprobe -r iwlwifi' "$MOCK_LOG" || { S_N2B=0; bad "缺 modprobe -r"; }
L1=$(grep -n 'modprobe -r iwlwifi' "$MOCK_LOG" | head -1 | cut -d: -f1)
L2=$(grep -n 'modprobe iwlwifi' "$MOCK_LOG" | head -1 | cut -d: -f1)
[ -n "$L1" ] && [ -n "$L2" ] && [ "$L1" -lt "$L2" ] || { S_N2B=0; bad "modprobe -r 顺序错（必须在 modprobe 前）"; }
# 终审 C1：落盘必须保留固件库相对目录结构（内核按 rtw89/xxx、ath11k/WCN6855/hw2.1/xxx 请求）
[ -f "$MOCK3/libfw/iwlwifi/iwlwifi-bz-b0-fm-c0-96.ucode" ] || { S_N2B=0; bad "iwlwifi 落盘未保留目录结构"; }
[ -f "$MOCK3/libfw/rtw89/rtw8852b_fw.bin" ] || { S_N2B=0; bad "rtw89 落盘未保留目录结构（被平铺到顶层）"; }
[ -f "$MOCK3/libfw/ath11k/WCN6855/hw2.1/board-2.bin" ] || { S_N2B=0; bad "ath11k 深层嵌套文件未收录（单层 glob 漏收）"; }
# 卸载失败回退（pci → drivers_probe）
: > "$MOCK_LOG"
MOCK_RMMOD_FAIL=1 PATH="$MOCK3:$PATH" FW_ROOT="$MOCK3/fw" INDEX_JSON="$MOCK3/index.json" \
  LIB_FIRMWARE="$MOCK3/libfw" NET_BRINGUP_LOG="$MOCK3/log/net.log" \
  bash "$FIX" >/dev/null 2>&1
grep -q 'tee 0000:01:00.0' "$MOCK_LOG" || { S_N2B=0; bad "卸载失败回退 drivers_probe 缺 0000: 域前缀（sysfs bus_find_device 需全名）"; }
# G3：已绑定无接口分支——lspci 显示已绑定、ip 无 wlan、dmesg 报固件错误 → 换库内固件重走序列
cat > "$MOCK3/lspci" <<'EOF'
#!/usr/bin/env bash
cat <<'LSPCI'
01:00.0 Network controller [0280]: Intel BE200 [8086:272b] (rev 01)
	Kernel driver in use: iwlwifi
LSPCI
EOF
cat > "$MOCK3/dmesg" <<'EOF'
#!/usr/bin/env bash
echo "[   12.345678] iwlwifi 0000:01:00.0: firmware: failed to load iwlwifi-bz-b0-fm-c0-96.ucode (-2)"
EOF
cat > "$MOCK3/ip" <<'EOF'
#!/usr/bin/env bash
# 无线接口缺失（仅 lo/eth0 DOWN）；第二次调用起出现 wlan0（修复生效）
N=$(cat "$MOCK3/ip-count" 2>/dev/null || echo 0); N=$((N+1)); echo "$N" > "$MOCK3/ip-count"
if [ "$1 $2" = "link show" ]; then
  [ "$N" -ge 2 ] && echo "3: wlan0: <BROADCAST,UP> state UP" || echo "2: eth0: <BROADCAST> state DOWN"
fi
EOF
chmod +x "$MOCK3/dmesg" "$MOCK3/ip"
: > "$MOCK_LOG"; : > "$MOCK3/ip-count"
PATH="$MOCK3:$PATH" FW_ROOT="$MOCK3/fw" INDEX_JSON="$MOCK3/index.json" \
  LIB_FIRMWARE="$MOCK3/libfw" NET_BRINGUP_LOG="$MOCK3/log/net.log" \
  bash "$FIX" >/dev/null 2>&1
grep -q 'modprobe -r iwlwifi' "$MOCK_LOG" || { S_N2B=0; bad "已绑定无接口未触发修复序列"; }
[[ $S_N2B -eq 1 ]] && ok "N2 S1 修复序列：调用顺序 + 卸载失败回退 + dmesg 固件重试"
unset MOCK_LOG
rm -rf "$MOCK3"

echo
echo "=== 离线联网 N3：net-persist 持久化（设计 §5.6） ==="
PER="$BIN/net-persist.sh"
MOCK4=$(mktemp -d)
mkdir -p "$MOCK4/nm" "$MOCK4/store" "$MOCK4/log"
U="11111111-2222-3333-4444-555555555555"
# 夹具 keyfile（[wifi] 段带 mac-address；[connection] 段带 uuid/timestamp）
cat > "$MOCK4/nm/$U.nmconnection" <<EOF
[connection]
id=HomeWifi
uuid=$U
type=wifi
timestamp=1766000000
[wifi]
ssid=HomeWifi
mac-address=AA:BB:CC:DD:EE:FF
mode=infrastructure
[wifi-security]
psk=secret123
[ipv4]
method=auto
EOF
# mock nmcli：show 报告 FILENAME；modify/reload 记录调用
cat > "$MOCK4/nmcli" <<EOF
#!/usr/bin/env bash
echo "nmcli \$*" >> "$MOCK4/log/calls.log"
if [ "\$1 \$2" = "-t -f" ] && [ "\$3" = "UUID,FILENAME" ]; then
    echo "$U:$MOCK4/nm/$U.nmconnection"; exit 0
fi
exit 0
EOF
cat > "$MOCK4/sudo" <<'EOF'
#!/usr/bin/env bash
echo "sudo $*" >> "$MOCK_LOG"
exec "$@"
EOF
cat > "$MOCK4/install" <<'EOF'
#!/usr/bin/env bash
echo "install $*" >> "$MOCK_LOG"   # 只记日志不真实装（非 root 跑 smoke，-o root 会 EPERM 永红——critic 实证）
EOF
chmod +x "$MOCK4"/{nmcli,sudo,install}
S_N3P=1
export MOCK_LOG="$MOCK4/log/calls.log"
PATH="$MOCK4:$PATH" NM_SYS_DIR="$MOCK4/nm" PERSIST_DIR="$MOCK4/store" \
  bash "$PER" save "$U" >/dev/null 2>&1
[ -f "$MOCK4/store/$U.nmconnection" ] || { S_N3P=0; bad "保存未产出 UUID 文件名"; }
! grep -q 'mac-address' "$MOCK4/store/$U.nmconnection" 2>/dev/null || { S_N3P=0; bad "mac-address 未剥离"; }
grep -q 'psk=secret123' "$MOCK4/store/$U.nmconnection" 2>/dev/null || { S_N3P=0; bad "psk 丢失（误删过度）"; }
# LRU：预置 20 条（19 旧 1 无 timestamp），save 后应=20 且无 timestamp 者被淘汰
for i in $(seq 1 19); do
  printf '[connection]\nuuid=u%02d\ntimestamp=%d\n' "$i" "$((1700000000+i))" > "$MOCK4/store/u$i.nmconnection"
done
printf '[connection]\nuuid=nostamp\n' > "$MOCK4/store/nostamp.nmconnection"
PATH="$MOCK4:$PATH" NM_SYS_DIR="$MOCK4/nm" PERSIST_DIR="$MOCK4/store" \
  bash "$PER" save "$U" >/dev/null 2>&1
CNT=$(ls -1 "$MOCK4/store"/*.nmconnection 2>/dev/null | wc -l)
[ "$CNT" -eq 20 ] || { S_N3P=0; bad "LRU 上限未生效（现存 $CNT 条）"; }
[ ! -f "$MOCK4/store/nostamp.nmconnection" ] || { S_N3P=0; bad "缺 timestamp 配置未最先淘汰"; }
# 恢复：install -m 600 + reload
: > "$MOCK_LOG"
PATH="$MOCK4:$PATH" NM_SYS_DIR="$MOCK4/nm" PERSIST_DIR="$MOCK4/store" \
  bash "$PER" restore >/dev/null 2>&1
grep -q 'install -o root -g root -m 600' "$MOCK_LOG" || { S_N3P=0; bad "恢复未用 install -m 600"; }
grep -q 'nmcli connection reload' "$MOCK_LOG" || { S_N3P=0; bad "恢复后未 reload"; }
# install 失败告警分支（终审 M4）：mock install 恒失败 → rc 仍 0（不卡启动）且 stderr 有告警
cat > "$MOCK4/install" <<'EOF2'
#!/usr/bin/env bash
exit 1
EOF2
chmod +x "$MOCK4/install"
OUT_R=$(PATH="$MOCK4:$PATH" NM_SYS_DIR="$MOCK4/nm" PERSIST_DIR="$MOCK4/store" \
  bash "$PER" restore 2>&1); rc_R=$?
[ "$rc_R" = 0 ] || { S_N3P=0; bad "install 失败 restore rc≠0（$rc_R，应不卡启动）：$OUT_R"; }
printf '%s' "$OUT_R" | grep -q '恢复失败' || { S_N3P=0; bad "install 失败无告警：$OUT_R"; }
[[ $S_N3P -eq 1 ]] && ok "N3 持久化：剥离/UUID名/LRU20/install 600/reload"
unset MOCK_LOG
rm -rf "$MOCK4"

echo
echo "=== 离线联网 N3：net-wizard 向导（设计 §6/§7） ==="
WIZ="$BIN/net-wizard.sh"
MOCK5=$(mktemp -d)
mkdir -p "$MOCK5/log"
# mock nmcli：-t 表单分支按 *dev wifi list* / *connection show --active* 区分；
# connect 记录参数并按 SSID 分流（BadPwd=密码错误、WeirdErr=未知文案、PortalNet=连上但 captive）
cat > "$MOCK5/nmcli" <<'EOF'
#!/usr/bin/env bash
if [ "$1" = "-t" ]; then
  case "$*" in
    *"dev wifi list"*)          cat "$MOCK5/nm-scan.txt" 2>/dev/null; exit 0 ;;
    *"connection show --active"*)
      s=$(cat "$MOCK5/last-ssid" 2>/dev/null)
      [ -n "$s" ] && echo "$s:uuid-$s"; exit 0 ;;
  esac
  exit 0
fi
if [ "$1" = "dev" ] && [ "$2" = "wifi" ] && [ "$3" = "rescan" ]; then exit 0; fi
if [ "$1" = "dev" ] && [ "$2" = "wifi" ] && [ "$3" = "connect" ]; then
  echo "connect $*" >> "$WIZ_LOG"
  echo "$4" > "$MOCK5/last-ssid"
  case "$4" in
    BadPwd)    echo "Error: Connection activation failed: (7) Secrets were required, but not provided." >&2; exit 4 ;;
    WeirdErr)  echo "Error: frobnicate zqxjkvb subsystem melted." >&2; exit 4 ;;
    *)         exit 0 ;;
  esac
fi
exit 0
EOF
# mock whiptail：msgbox 直通（不耗答案）；yesno 耗一答 y→0；menu/inputbox/passwordbox 耗一答回显
cat > "$MOCK5/whiptail" <<'EOF'
#!/usr/bin/env bash
echo "W $*" >> "$WIZ_LOG"
case "$*" in *--msgbox*) exit 0 ;; esac
ANS=$(head -n1 "$WIZ_ANSWERS" 2>/dev/null); [ -z "$ANS" ] && exit 1
sed -i 1d "$WIZ_ANSWERS"
[ "$ANS" = "CANCEL" ] && exit 1
case "$*" in
  *--yesno*) [ "$ANS" = "y" ] && exit 0 || exit 1 ;;
esac
echo "$ANS" >&3   # 捕获惯用法 3>&1 1>&2 2>&3 下：fd3 才是捕获管道（写 fd1 会被甩到 stderr，选择恒空——critic 实证）
EOF
# mock 其余：rfkill 无阻塞（G5：防真改宿主无线）/ip 恒有 wlan0/check-network 由 MOCK_NET_RC 控/firefox 记录
cat > "$MOCK5/rfkill" <<'EOF'
#!/usr/bin/env bash
echo "phy0: Wireless LAN"
echo "	Soft blocked: no"
echo "	Hard blocked: no"
EOF
cat > "$MOCK5/ip" <<'EOF'
#!/usr/bin/env bash
[ "$1 $2" = "-brief link" ] && { echo "wlan0 UP aa:bb:cc:dd:ee:ff"; exit 0; }
[ "$1 $2" = "link show" ] && echo "2: wlan0: <BROADCAST,UP> state UP"
EOF
cat > "$MOCK5/check-network.sh" <<'EOF'
#!/usr/bin/env bash
exit "${MOCK_NET_RC:-0}"
EOF
cat > "$MOCK5/net-driver-fix.sh" <<'EOF'
#!/usr/bin/env bash
echo "fix-called" >> "$WIZ_LOG"
EOF
cat > "$MOCK5/net-persist.sh" <<'EOF'
#!/usr/bin/env bash
echo "persist $*" >> "$WIZ_LOG"
EOF
cat > "$MOCK5/firefox-esr" <<'EOF'
#!/usr/bin/env bash
echo "firefox-opened" >> "$WIZ_LOG"
EOF
cat > "$MOCK5/sleep" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat > "$MOCK5/sudo" <<'EOF'
#!/usr/bin/env bash
exec "$@"
EOF
chmod +x "$MOCK5"/*
S_WIZ=1
export WIZ_LOG="$MOCK5/log/wiz.log"
run_wiz() {  # $1=scan内容 $2=answers(空格分隔) $3=MOCK_NET_RC
    printf '%s\n' "$1" > "$MOCK5/nm-scan.txt"
    printf '%s\n' $2 > "$MOCK5/answers"
    : > "$WIZ_LOG"; rm -f "$MOCK5/last-ssid"
    MOCK_NET_RC="$3" PATH="$MOCK5:$PATH" WIZ_ANSWERS="$MOCK5/answers" \
      MOCK5="$MOCK5" SCAN_DWELL=0 WPA_WAIT=2 POLL_IFACE=2 \
      bash "$WIZ" 2>&1
    return $?
}
# 路径A：选 WiFi→选第1项→要密码→连上→记住→rc=0（答案：菜单1/列表1/yesno y/密码/记住 y）
OUT=$(run_wiz "HomeWifi:78:WPA2" "1 1 y pw123 y" 0); rc=$?
[ "$rc" = 0 ] || { S_WIZ=0; bad "连接成功应退出 0（实得 $rc）：$OUT"; }
grep -q 'persist save uuid-HomeWifi' "$WIZ_LOG" || { S_WIZ=0; bad "记住网络未调 net-persist save"; }
# 路径B：密码错误归类（BadPwd）→ 重试菜单选 3 返回 → rc=130，且输出含「密码错误」
OUT=$(run_wiz "BadPwd:78:WPA2" "1 1 y pw 3" 0); rc=$?
[ "$rc" = 130 ] || { S_WIZ=0; bad "取消返回应 130（实得 $rc）"; }
printf '%s' "$OUT" | grep -q '密码错误' || { S_WIZ=0; bad "密码错误归类缺失：$OUT"; }
# 路径B2：未知文案兜底（G6/Review Focus 2）→ 输出「连接失败（」兜底文案
OUT=$(run_wiz "WeirdErr:60:WPA2" "1 1 y pw 3" 0); rc=$?
printf '%s' "$OUT" | grep -q '连接失败（' || { S_WIZ=0; bad "未知文案兜底缺失：$OUT"; }
# 路径C：主菜单选 4 离线 → rc=10（契约设计 §7）
OUT=$(run_wiz "HomeWifi:78:WPA2" "4" 0); rc=$?
[ "$rc" = 10 ] || { S_WIZ=0; bad "离线模式应退出 10（实得 $rc）"; }
# captive portal（G2/设计 §6）：连上但五级诊断 ④ 不通 → 提示网页认证，选 y 打开 firefox
OUT=$(run_wiz "PortalNet:80:WPA2" "1 1 y pw y n" 4); rc=$?
[ "$rc" = 0 ] || { S_WIZ=0; bad "captive 流程应 0（实得 $rc）"; }
for _ in 1 2 3 4 5; do grep -q 'firefox-opened' "$WIZ_LOG" && break; sleep 0.4; done   # firefox 后台启动，等竞态窗口
grep -q 'firefox-opened' "$WIZ_LOG" || { S_WIZ=0; bad "captive 未打开浏览器"; }
# 开放网络：无密码直连（connect 参数不得含 password）
OUT=$(run_wiz "CafeNet:65:--" "1 1 n n" 0); rc=$?
[ "$rc" = 0 ] || { S_WIZ=0; bad "开放网络应 0（实得 $rc）"; }
grep -q 'connect CafeNet' "$WIZ_LOG" && ! grep -q 'connect CafeNet password' "$WIZ_LOG" \
  || { S_WIZ=0; bad "开放网络误带密码"; }
# 隐藏网络：选末项手动输入 SSID
OUT=$(run_wiz "HomeWifi:78:WPA2" "1 2 HiddenNet y pw n" 0); rc=$?
grep -q 'connect HiddenNet' "$WIZ_LOG" || { S_WIZ=0; bad "隐藏网络手动输入未生效：$OUT"; }
[[ $S_WIZ -eq 1 ]] && ok "N3 向导：0/10/130 契约+密码/未知归类+captive+开放+隐藏+持久化"

# 手机共享分支（T6）：mock ip 轮询第 3 次出现 usb0 → NM DHCP → 重跑诊断（MOCK_NET_RC=0）→ rc=0
# msgbox 直通不耗答案 → 答案序列只含主菜单一答
cat > "$MOCK5/ip" <<'EOF'
#!/usr/bin/env bash
[ "$1 $2" = "-brief link" ] || [ "$1 $2" = "link show" ] || exit 0
N=$(cat "$MOCK5/ip-count" 2>/dev/null || echo 0); N=$((N+1)); echo "$N" > "$MOCK5/ip-count"
if [ "$1 $2" = "-brief link" ]; then
  [ "$N" -ge 3 ] && echo "usb0 UP aa:bb:cc:dd:ee:ff" || echo "wlan0 UP aa:bb:cc:dd:ee:ff"
else
  [ "$N" -ge 3 ] && echo "2: usb0: <BROADCAST,UP> state UP" || echo "2: wlan0: <BROADCAST,UP> state UP"
fi
EOF
chmod +x "$MOCK5/ip"
S_WIZ2=1
: > "$MOCK5/ip-count"; : > "$MOCK5/log/wiz.log"
printf '%s\n' "2" > "$MOCK5/answers"
MOCK_NET_RC=0 PATH="$MOCK5:$PATH" WIZ_ANSWERS="$MOCK5/answers" \
  MOCK5="$MOCK5" SCAN_DWELL=0 WPA_WAIT=2 POLL_IFACE=8 WIZ_LOG="$MOCK5/log/wiz.log" \
  bash "$WIZ" >/dev/null 2>&1
rc=$?
[ "$rc" = 0 ] || { S_WIZ2=0; bad "手机共享轮询出网卡后应 0（实得 $rc）"; }
[[ $S_WIZ2 -eq 1 ]] && ok "N3 手机共享：轮询新网卡 → 重跑诊断 → 0"
rm -rf "$MOCK5"

echo
echo "=== 离线联网 N3：welcome.sh 第2步重构（设计 §3/§7） ==="
MOCK6=$(mktemp -d)
mkdir -p "$MOCK6/ventoy/config/system-connections" "$MOCK6/log"
touch "$MOCK6/ventoy/config/system-connections/u1.nmconnection"
echo "tok_dummy" > "$MOCK6/ventoy/config/auth_token"
cat > "$MOCK6/check-network.sh" <<'EOF'
#!/usr/bin/env bash
N=$(cat "$MOCK6/cn-count" 2>/dev/null || echo 0); N=$((N+1)); echo "$N" > "$MOCK6/cn-count"
MODE=$(cat "$MOCK6/cn-mode" 2>/dev/null)
[ "$MODE" = "always-fail-1" ] && exit 1
[ "$N" -ge 2 ] && exit 0
exit 1
EOF
cat > "$MOCK6/net-wizard.sh" <<'EOF'
#!/usr/bin/env bash
echo "wizard-called" >> "$MOCK6/log/calls.log"
exit "$(cat "$MOCK6/wiz-rc" 2>/dev/null || echo 0)"
EOF
cat > "$MOCK6/net-persist.sh" <<'EOF'
#!/usr/bin/env bash
echo "persist-$1" >> "$MOCK6/log/calls.log"
EOF
cat > "$MOCK6/offline-menu.sh" <<'EOF'
#!/usr/bin/env bash
echo "OFFLINE_MARKER"
EOF
cat > "$MOCK6/main-menu.sh" <<'EOF'
#!/usr/bin/env bash
echo "MAINMENU_MARKER"
EOF
cat > "$MOCK6/mount-ventoy-data.sh" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat > "$MOCK6/ip" <<'EOF'
#!/usr/bin/env bash
[ "$1 $2" = "link show" ] && echo "2: wlan0: <BROADCAST,UP> state UP"
EOF
cat > "$MOCK6/curl" <<'EOF'
#!/usr/bin/env bash
echo 200
EOF
cat > "$MOCK6/whiptail" <<'EOF'
#!/usr/bin/env bash
case "$*" in *--msgbox*) exit 0 ;; esac   # msgbox 直通不耗答案（与 MOCK5/MOCK7 一致）
ANS=$(head -n1 "$MOCK6/answers" 2>/dev/null) || exit 1
sed -i 1d "$MOCK6/answers" 2>/dev/null
[ -z "$ANS" ] || [ "$ANS" = "CANCEL" ] && exit 1
echo "$ANS" >&3   # fd3 才是捕获管道（3>&1 1>&2 2>&3 惯用法）
EOF
cat > "$MOCK6/sudo" <<'EOF'
#!/usr/bin/env bash
exec "$@"
EOF
chmod +x "$MOCK6"/{check-network.sh,net-wizard.sh,net-persist.sh,offline-menu.sh,main-menu.sh,mount-ventoy-data.sh,ip,curl,whiptail,sudo}
S_WEL=1
run_welcome() {  # $1=wiz-rc $2=cn-mode $3=answers
    echo "$1" > "$MOCK6/wiz-rc"; echo "$2" > "$MOCK6/cn-mode"
    printf '%s\n' $3 > "$MOCK6/answers"
    : > "$MOCK6/cn-count"; : > "$MOCK6/log/calls.log"
    PATH="$MOCK6:$PATH" VENTOY_MNT="$MOCK6/ventoy" WELCOME_POLL_MAX=2 MOCK6="$MOCK6" \
      bash "$BIN/welcome.sh" 2>&1
}
# 路径A：wizard 修好（rc=0）→ 重跑诊断 → 进主菜单；且 2.0 恢复被调用
OUT=$(run_welcome 0 ok "1")
printf '%s' "$OUT" | grep -q 'MAINMENU_MARKER' || { S_WEL=0; bad "wizard 成功后未进主菜单"; }
grep -q 'persist-restore' "$MOCK6/log/calls.log" || { S_WEL=0; bad "2.0 未调 net-persist restore"; }
# 路径B：wizard rc=10（选离线）→ exec offline-menu
OUT=$(run_welcome 10 always-fail-1 "1")
printf '%s' "$OUT" | grep -q 'OFFLINE_MARKER' || { S_WEL=0; bad "wizard rc=10 未进离线菜单"; }
# 路径C：wizard rc=130（取消）→ 落到三选菜单选 3 → 离线
OUT=$(run_welcome 130 always-fail-1 "3")
printf '%s' "$OUT" | grep -q 'OFFLINE_MARKER' || { S_WEL=0; bad "wizard rc=130 后三选 3 未进离线菜单"; }
# 回连超时路径：ip 恒无 UP → 2.0 轮询超时后照常进诊断（不卡死）
cat > "$MOCK6/ip" <<'EOF'
#!/usr/bin/env bash
[ "$1 $2" = "link show" ] && echo "2: eth0: <BROADCAST> state DOWN"
EOF
OUT=$(run_welcome 0 ok "1")
printf '%s' "$OUT" | grep -q 'MAINMENU_MARKER' || { S_WEL=0; bad "回连超时路径未继续流程"; }
[[ $S_WEL -eq 1 ]] && ok "N3 welcome 集成：2.0 恢复 + ①级自动进向导 + 0/10/130 分派 + 超时路径"
rm -rf "$MOCK6"

echo
echo "=== 离线联网 N3：菜单挂点（设计 §7/§12） ==="
S_MENU=1
grep -q 'net-wizard.sh' "$BIN/offline-menu.sh" || { S_MENU=0; bad "offline-menu 未挂 net-wizard"; }
grep -q 'net-wizard.sh' "$BIN/main-menu.sh" || { S_MENU=0; bad "main-menu 未挂 net-wizard"; }
grep -q '"7"' "$BIN/main-menu.sh" || { S_MENU=0; bad "main-menu 缺第七选项"; }
# 行为：offline-menu 选 5 → wizard rc=0 → exec main-menu
MOCK7=$(mktemp -d); mkdir -p "$MOCK7/log"
cat > "$MOCK7/net-wizard.sh" <<'EOF'
#!/usr/bin/env bash
echo "wiz" >> "$MOCK7/log/calls"
exit 0
EOF
cat > "$MOCK7/check-network.sh" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat > "$MOCK7/main-menu.sh" <<'EOF'
#!/usr/bin/env bash
echo "MAINMENU_MARKER"
EOF
cat > "$MOCK7/whiptail" <<'EOF'
#!/usr/bin/env bash
case "$*" in *--msgbox*) exit 0 ;; esac
ANS=$(head -n1 "$MOCK7/answers" 2>/dev/null) || exit 1
sed -i 1d "$MOCK7/answers" 2>/dev/null
[ -z "$ANS" ] && exit 1
echo "$ANS" >&3   # fd3 才是捕获管道（3>&1 1>&2 2>&3 惯用法）
EOF
chmod +x "$MOCK7"/{net-wizard.sh,check-network.sh,main-menu.sh,whiptail}
echo 5 > "$MOCK7/answers"
OUT=$(PATH="$MOCK7:$PATH" MOCK7="$MOCK7" bash "$BIN/offline-menu.sh" 2>&1)
printf '%s' "$OUT" | grep -q 'MAINMENU_MARKER' || { S_MENU=0; bad "offline-menu 选 5 联网成功后未进主菜单"; }
[[ $S_MENU -eq 1 ]] && ok "N3 菜单挂点：offline/main 均挂 net-wizard + 七选项 + rc=0 回主菜单"
rm -rf "$MOCK7"

echo
echo "=== 离线联网 N2：固件包管线（设计 §5.5） ==="
MFP="build/maker/make-firmware-pack.sh"
MOCK8=$(mktemp -d)
mkdir -p "$MOCK8/fwsrc/iwlwifi" "$MOCK8/fwsrc/rtw89" "$MOCK8/fwsrc/mediatek" "$MOCK8/fwsrc/ath12k" "$MOCK8/out" "$MOCK8/out2"
cat > "$MOCK8/modules.alias" <<'EOF'
alias pci:v00008086d0000272Bsv*sd*bc*sc*i* iwlwifi
alias pci:v00008086d00002725sv00008086sd00000084bc02sc80i00 iwlwifi
alias pci:v000014C3d00007925sv*sd*bc*sc*i* mt7925e
alias pci:v000010ECd0000B852sv*sd*bc*sc*i* rtw89_8852be
alias pci:v000010ECd00008922sv*sd*bc*sc*i* rtw89_8922ae
alias pci:v000017CBd00001103sv*sd*bc*sc*i* ath12k
alias usb:v0E8Dp7961d*dc*dsc*dp*ic*isc*ip*in* mt7921u
alias pci:v* e1000e
alias garbage-line-without-fields
alias pci:v00001111d00002222sv*sd*bc*sc*i* e1000e
EOF
echo "fw-content-a" > "$MOCK8/fwsrc/iwlwifi/iwlwifi-a.ucode"
# linux-firmware 实物结构：iwlwifi-*.ucode 平铺在顶层（无 iwlwifi/ 子目录）
echo "fw-flat" > "$MOCK8/fwsrc/iwlwifi-flat-9.ucode"
echo "fw-content-b" > "$MOCK8/fwsrc/iwlwifi/iwlwifi-real-b.ucode"
ln -s iwlwifi-real-b.ucode "$MOCK8/fwsrc/iwlwifi/iwlwifi-link-b.ucode"
# 深层软链（ath11k/WCN6855/hw2.1 结构复刻：目录下全是软链，包内父目录尚不存在）
mkdir -p "$MOCK8/fwsrc/iwlwifi/deep"
ln -s ../iwlwifi-real-b.ucode "$MOCK8/fwsrc/iwlwifi/deep/link.ucode"
echo "fw-rtw" > "$MOCK8/fwsrc/rtw89/rtw8852b_fw.bin"
echo "fw-mt" > "$MOCK8/fwsrc/mediatek/BT_RAM_CODE_MT7961.bin"
echo "fw-ath" > "$MOCK8/fwsrc/ath12k/QCNCM865-amss.bin"
echo "license-text" > "$MOCK8/fwsrc/LICENCE.iwlwifi_firmware"
S_MFP=1
if ! bash "$MFP" --help >/dev/null 2>&1; then S_MFP=0; bad "make-firmware-pack --help 失败"; fi
bash "$MFP" --modules-alias "$MOCK8/modules.alias" --firmware-src "$MOCK8/fwsrc" \
     --out "$MOCK8/out" --kernel 6.12 >/dev/null 2>&1
rc=$?
[ "$rc" -eq 0 ] || { S_MFP=0; bad "管线运行失败 rc=$rc（夹具覆盖五家族应无警告）"; }
IDX="$MOCK8/out/firmware-pack/index.json"
[ -f "$IDX" ] || { S_MFP=0; bad "未产出 index.json"; }
python3 - "$IDX" <<'PYCHK' || { S_MFP=0; bad "index.json 条目断言失败"; }
import json,sys
m=json.load(open(sys.argv[1]))
ids={d['id']:d for d in m['devices']}
assert '8086:272b' in ids and ids['8086:272b']['min_kernel']=='6.5', ids.keys()
assert ids['8086:272b']['module']=='iwlwifi'
assert '14c3:7925' in ids and ids['14c3:7925']['min_kernel']=='6.7'
assert '10ec:b852' in ids and ids['10ec:b852']['min_kernel']=='5.17'
assert '17cb:1103' in ids and ids['17cb:1103']['module']=='ath12k'
assert '1111:2222' not in ids, '非白名单模块混入'
assert not any('garbage' in str(v) for v in ids.values())
PYCHK
[ -z "$(find "$MOCK8/out/firmware-pack" -type l)" ] || { S_MFP=0; bad "包内残留符号链接"; }
[ -f "$MOCK8/out/firmware-pack/iwlwifi/iwlwifi-link-b.ucode" ] || { S_MFP=0; bad "软链目标内容丢失"; }
[ -f "$MOCK8/out/firmware-pack/iwlwifi/deep/link.ucode" ] || { S_MFP=0; bad "深层软链父目录未建或内容丢失（WCN6855 hw2.1 结构）"; }
[ -f "$MOCK8/out/firmware-pack/iwlwifi/iwlwifi-flat-9.ucode" ] || { S_MFP=0; bad "顶层平铺 iwlwifi-*.ucode 未收录（linux-firmware 实物结构）"; }
ls "$MOCK8/out/firmware-pack"/LICENCE.* >/dev/null 2>&1 || { S_MFP=0; bad "LICENCE 未携带"; }
[ -f "$MOCK8/out/firmware-pack.tar.gz" ] || { S_MFP=0; bad "未产出 tar.gz"; }
[ -f "$MOCK8/out/firmware-pack/SHA256SUMS" ] || { S_MFP=0; bad "未产出 SHA256SUMS"; }
# 缺家族警告：删掉 BE200 行重跑应退出 2 且 stderr 含警告
sed -i '/272B/d' "$MOCK8/modules.alias"
ERR=$(bash "$MFP" --modules-alias "$MOCK8/modules.alias" --firmware-src "$MOCK8/fwsrc" \
      --out "$MOCK8/out2" --kernel 6.12 2>&1 >/dev/null; echo "rc=$?")
printf '%s' "$ERR" | grep -q 'rc=2' || { S_MFP=0; bad "缺 BE200 家族未触发退出 2（实得 $ERR）"; }
printf '%s' "$ERR" | grep -q 'BE200\|重点' || { S_MFP=0; bad "缺家族无中文警告"; }
[[ $S_MFP -eq 1 ]] && ok "N2 固件包管线：alias 解析+软链解引用+LICENCE+重点家族闸门"
rm -rf "$MOCK8"

echo
echo "=== 离线联网 N2：maker 双侧固件包投放（设计 §5.5 降级语义） ==="
S_MK=1
require_each S_MK 'deploy_firmware_pack\|Deploy-FirmwarePack' '缺投放函数' usb-v1.0.sh usb-v1.0.ps1
require_each S_MK '不影响制作' '缺降级语义（失败应告警不阻断）' usb-v1.0.sh usb-v1.0.ps1
# fw_ask 勾选提问已接线（防照抄落地跳过提问）
require_each S_MK 'fw_ask' '缺固件库勾选提问（fw_ask）' usb-v1.0.sh usb-v1.0.ps1
# S2 行为级：把 sh 函数体摘出来在 mock 环境真跑一遍——下载失败路径必须 rc=0 且只 warn（变量名错会 unbound 崩）
MOCK9=$(mktemp -d)
sed -n '/^deploy_firmware_pack()/,/^}/p' "$MAKER/usb-v1.0.sh" > "$MOCK9/fn.sh"
[ -s "$MOCK9/fn.sh" ] || { S_MK=0; bad "sh 侧未找到 deploy_firmware_pack 函数体"; }
cat > "$MOCK9/run.sh" <<RUNEOF
#!/usr/bin/env bash
set -uo pipefail
MANIFEST_JSON='{"firmwarePack":{"url":"https://x/firmware-pack.tar.gz","sha256":"dead","sizeBytes":1}}'
CACHE="$MOCK9/cache"; MNT="$MOCK9/mnt"
json_get_toplevel() { case "\$2" in url) printf https://x/firmware-pack.tar.gz;; sha256) printf dead;; esac; }
fetch_verified() { echo "FETCH-FAIL-CALLED"; return 1; }
msg() { case "\$1" in fw_*) printf '%s' "\$1-msg";; *) printf '%s' "\$1";; esac; }
c_ok() { echo "OK \$*"; }
c_warn() { echo "WARN \$*"; }
mkdir -p "\$CACHE" "\$MNT"
. "$MOCK9/fn.sh"
deploy_firmware_pack
RUNEOF
OUT9=$(bash "$MOCK9/run.sh" 2>&1); rc9=$?
[ "$rc9" = 0 ] || { S_MK=0; bad "sh 投放函数下载失败路径 rc≠0（$rc9）——疑似 unbound 变量：$OUT9"; }
printf '%s' "$OUT9" | grep -q 'WARN' || { S_MK=0; bad "下载失败未告警：$OUT9"; }
rm -rf "$MOCK9"
# S2b 行为级（审计 I2）：拷贝中途失败必须 rc=0 只告警——set -e 下裸 cp 会杀整个制作器
MOCK9B=$(mktemp -d)
sed -n '/^deploy_firmware_pack()/,/^}/p' "$MAKER/usb-v1.0.sh" > "$MOCK9B/fn.sh"
mkdir -p "$MOCK9B/src/firmware-pack"; echo A > "$MOCK9B/src/firmware-pack/a.bin"; echo B > "$MOCK9B/src/firmware-pack/b.bin"
tar -czf "$MOCK9B/pkg.tar.gz" -C "$MOCK9B/src" firmware-pack
cat > "$MOCK9B/run.sh" <<RUNEOF
#!/usr/bin/env bash
set -euo pipefail
MANIFEST_JSON='{"firmwarePack":{"url":"https://x/p.tar.gz","sha256":"dead","sizeBytes":1}}'
CACHE="$MOCK9B/cache"; MNT="$MOCK9B/mnt"
mkdir -p "\$CACHE" "\$MNT"
json_get_toplevel() { case "\$2" in url) printf https://x/p.tar.gz;; sha256) printf dead;; esac; }
fetch_verified() { cp "$MOCK9B/pkg.tar.gz" "\$CACHE/firmware-pack.tar.gz"; }   # 下载成功（真 tar.gz）
msg() { case "\$1" in fw_*) printf '%s' "\$1-msg";; *) printf '%s' "\$1";; esac; }
cp() { case "\${2:-}" in *b.bin*) return 1;; *) command cp "\$@";; esac; }      # 只让 b.bin 失败（真调用 cp src dst）
c_ok() { echo "OK \$*"; }
c_warn() { echo "WARN \$*"; }
. "$MOCK9B/fn.sh"
deploy_firmware_pack
echo "SURVIVED-COPY-FAILURE"
RUNEOF
OUT9B=$(bash "$MOCK9B/run.sh" 2>&1); rc9B=$?
[ "$rc9B" = 0 ] || { S_MK=0; bad "sh 投放函数拷贝失败路径 rc≠0（$rc9B）——set -e 裸 cp 杀脚本：$OUT9B"; }
printf '%s' "$OUT9B" | grep -q 'WARN' || { S_MK=0; bad "拷贝失败未告警：$OUT9B"; }
printf '%s' "$OUT9B" | grep -q 'SURVIVED-COPY-FAILURE' || { S_MK=0; bad "拷贝失败后未返回（SURVIVED 缺失）：$OUT9B"; }
rm -rf "$MOCK9B"
# S2c 行为级（审计 I3）：旧 manifest（无 firmwarePack 键 / 空对象）必须走 fw_skip_old，
# 不得对空 URL 发起 fetch（旧行为：jq 空输出 rc=0 → url="" → curl 3 次重试卡 6 秒+吓人告警）
MOCK9C=$(mktemp -d)
sed -n '/^deploy_firmware_pack()/,/^}/p' "$MAKER/usb-v1.0.sh" > "$MOCK9C/fn.sh"
for FIX in '{"other":1}' '{"firmwarePack":{}}'; do
  cat > "$MOCK9C/run.sh" <<RUNEOF
#!/usr/bin/env bash
set -uo pipefail
MANIFEST_JSON='$FIX'
CACHE="$MOCK9C/cache"; MNT="$MOCK9C/mnt"
fetch_verified() { echo "FETCH-MUST-NOT-RUN"; return 1; }
json_get() { :; }                                   # jq 缺失主机也须降级（不得依赖 jq 存在）
json_get_toplevel() { :; }
msg() { case "\$1" in fw_*) printf '%s' "\$1-msg";; *) printf '%s' "\$1";; esac; }
c_ok() { echo "OK \$*"; }
c_warn() { echo "WARN \$*"; }
mkdir -p "\$CACHE" "\$MNT"
. "$MOCK9C/fn.sh"
deploy_firmware_pack
RUNEOF
  OUT9C=$(bash "$MOCK9C/run.sh" 2>&1)
  printf '%s' "$OUT9C" | grep -q 'FETCH-MUST-NOT-RUN' && { S_MK=0; bad "旧 manifest($FIX) 仍发起下载（空 URL 未降级）：$OUT9C"; }
  printf '%s' "$OUT9C" | grep -q 'OK' || { S_MK=0; bad "旧 manifest($FIX) 未输出 fw_skip_old 降级消息：$OUT9C"; }
done
rm -rf "$MOCK9C"
# S2d 结构级（审计 C1/I1，ps1 侧无 PowerShell 运行时故用结构断言）：
#   ①死模式必须绝迹：Get-FileVerifiedViaBits 是 void 函数（成功不返回、失败 throw），
#     `if (-not (Get-FileVerifiedViaBits …))` 恒真 → 成功也走失败分支，Windows 端功能整体无效
#   ②Deploy-FirmwarePack 全函数体须 try/catch 包裹（EAP=Stop 下任何失败不得杀制作器）
#   ③解包前须 haveTar 守卫（兄弟调用点 :1550 惯例；缺 tar.exe 的 Win10<1803 直接 throw）
PS1TXT=$(cat "$MAKER/usb-v1.0.ps1")
printf '%s' "$PS1TXT" | grep -q 'if (-not (Get-FileVerifiedViaBits' && { S_MK=0; bad "ps1 C1 死模式：Get-FileVerifiedViaBits（void）被当布尔用——成功也走失败分支"; }
PS1FN=$(printf '%s' "$PS1TXT" | awk '/^function Deploy-FirmwarePack/,/^}/')
[ -n "$PS1FN" ] || { S_MK=0; bad "ps1 侧未找到 Deploy-FirmwarePack 函数体"; }
printf '%s' "$PS1FN" | grep -q 'try {' || { S_MK=0; bad "ps1 I1：Deploy-FirmwarePack 无 try/catch——EAP=Stop 下失败杀整个制作器"; }
printf '%s' "$PS1FN" | grep -qE '\$haveTar' || { S_MK=0; bad "ps1 I1：Deploy-FirmwarePack 缺 haveTar 守卫——缺 tar.exe 的老 Win10 会 throw"; }
# manifest 顶层键约定：含 firmwarePack 时 url/sha256/sizeBytes 非空（T12 填实物；缺键=旧版不红）
python3 - "$MAKER/manifest.json" <<'PYCHK' || { S_MK=0; bad "manifest.firmwarePack 钉值不全"; }
import json,sys
m=json.load(open(sys.argv[1],encoding='utf-8'))
e=m.get('firmwarePack')
if e:
    assert e.get('url') and len(e.get('sha256',''))==64 and e.get('sizeBytes'), e
    assert not any(a.get('name')=='firmware-pack' for a in m.get('assets',[])), 'firmware-pack 误入 assets（S6 红线 GC-15）'
sys.exit(0)
PYCHK
[[ $S_MK -eq 1 ]] && ok "N2 maker 双侧投放：函数齐备+行为级降级验证+firmwarePack 约定"

# 检查 7-2：两制作器含 OpenClaw/Pi 勾选 + Node 运行时处理 + 预装包下载段
S72=1
for f in usb-v1.0.ps1 usb-v1.0.sh; do
  grep -q 'OpenClaw' "$MAKER/$f" || { S72=0; bad "$f 缺 OpenClaw 勾选"; }
  grep -q 'pi-coding-agent' "$MAKER/$f" || { S72=0; bad "$f 缺 Pi 入口"; }
  grep -q 'bin\\node\\node.exe\|bin/node/node.exe' "$MAKER/$f" || { S72=0; bad "$f 缺 Node 运行时落盘"; }
done
grep -q -- '--agents claude,codex,openclaw,pi,node,linux' "$MAKER/usb-v1.0.sh" || { S72=0; bad "usb-v1.0.sh --agents 用法未列 openclaw/pi/node"; }
[[ $S72 -eq 1 ]] && ok "两制作器：OpenClaw/Pi 勾选 + Node 运行时 + --agents 扩展"

# 检查 7-3：启动器 0.5.6 含 OpenClaw/Pi 入口（agents.json 驱动显隐 + node 直启）
S73=1
grep -q "ScriptVersion   = '0.6.0'" "$MAKER/repair-on-windows.ps1" || { S73=0; bad "启动器版本应为 0.6.0"; }
grep -q 'Start-NodeAgentSession' "$MAKER/repair-on-windows.ps1" || { S73=0; bad "启动器缺 Start-NodeAgentSession"; }
grep -q 'openclaw.mjs' "$MAKER/repair-on-windows.ps1" || { S73=0; bad "启动器缺 OpenClaw 入口路径"; }
grep -q 'OPENCLAW_STATE_DIR' "$MAKER/repair-on-windows.ps1" || { S73=0; bad "启动器缺 OpenClaw 状态目录重定向"; }
grep -q 'npm_config_cache' "$MAKER/repair-on-windows.ps1" || { S73=0; bad "启动器缺 npm 缓存重定向（零残留）"; }
grep -q 'api\.tokeneff\.com' "$MAKER/repair-on-windows.ps1" "$MAKER/usb-v1.0.ps1" "$MAKER/usb-v1.0.sh" && { S73=0; bad "出现不存在的 api.tokeneff.com"; }
[[ $S73 -eq 1 ]] && ok "启动器 0.6.0：OpenClaw/Pi 入口 + Node 直启 + 零残留 env"

# 检查 7-4：制作器版本 1.7.5（四处全改：ps1 头注释+常量、sh 头注释+常量）
S74=1
# 不用 ^ 锚定：ps1 必须带 UTF-8 BOM（PS 5.1 zh-CN 无 BOM 按 GBK 解析必炸，e888564 教训），BOM 在行首
grep -q "usb-v1.0.ps1 版本: 1.9.0" "$MAKER/usb-v1.0.ps1" || { S74=0; bad "ps1 头注释版本应为 1.9.0"; }
grep -q "ScriptVersion   = '1.9.0'" "$MAKER/usb-v1.0.ps1" || { S74=0; bad "ps1 常量版本应为 1.9.0"; }
grep -q "^# usb-v1.0.sh 版本: 1.9.0" "$MAKER/usb-v1.0.sh" || { S74=0; bad "sh 头注释版本应为 1.9.0"; }
grep -q 'SCRIPT_VERSION="1.9.0"' "$MAKER/usb-v1.0.sh" || { S74=0; bad "sh 常量版本应为 1.9.0"; }
# 首页页头版本章必须与 sh 常量一致（派生钉：改版本忘改首页会在这里报错）
__iv=$(grep -oE 'SCRIPT_VERSION="[0-9.]+"' "$MAKER/usb-v1.0.sh" | head -n1 | grep -oE '[0-9.]+')
grep -q "制作器 v${__iv}" "$MAKER/index.html" || { S74=0; bad "首页页头未标注「制作器 v${__iv}」"; }
# 1.7.3：双侧 ps1 文件本体 BOM 存在性断言（无 BOM = PS5.1 GBK 解析必炸）+ ventoy.json 无 BOM 写入
for __p in usb-v1.0.ps1 repair-on-windows.ps1; do
  [ "$(head -c 3 "$MAKER/$__p" | od -An -tx1 | tr -d ' \n')" = "efbbbf" ] || { S74=0; bad "$__p 缺 UTF-8 BOM"; }
done
grep -q 'WriteAllText.*ventoy.json' "$MAKER/usb-v1.0.ps1" || { S74=0; bad "ps1 ventoy.json 未走无 BOM WriteAllText"; }
grep -qE '^[[:space:]]*Set-Content.*ventoy\.json' "$MAKER/usb-v1.0.ps1" && { S74=0; bad "ps1 ventoy.json 仍是 Set-Content（PS5.1 必带 BOM）"; }
# 1.7.0 升级提速锚：①Ventoy 版本标记跳刷 ②盘中同名镜像 sha 一致跳重写（双侧对齐）
grep -q 'dest_same_as_release' "$MAKER/usb-v1.0.sh" || { S74=0; bad "sh 缺 ISO 跳拷（dest_same_as_release）"; }
grep -q 'VENTOY_SKIP' "$MAKER/usb-v1.0.sh" || { S74=0; bad "sh 缺 Ventoy 跳刷（VENTOY_SKIP）"; }
grep -q 'ventoy_version' "$MAKER/usb-v1.0.sh" || { S74=0; bad "sh 缺 ventoy_version 标记写入"; }
grep -q 'Test-DestSameAsRelease' "$MAKER/usb-v1.0.ps1" || { S74=0; bad "ps1 缺 ISO 跳拷（Test-DestSameAsRelease）"; }
grep -q '\$ventoySkip' "$MAKER/usb-v1.0.ps1" || { S74=0; bad "ps1 缺 Ventoy 跳刷（ventoySkip）"; }
grep -q "ventoy_version" "$MAKER/usb-v1.0.ps1" || { S74=0; bad "ps1 缺 ventoy_version 标记写入"; }
# 1.3.5 遗留：codex 拷后改名 codex.exe（robocopy 保留源文件名，不改名最终校验 bin\codex.exe 必炸）
grep -q "Copy-FileWithProgress \$codexSrc (Join-Path \$Script:UsbRoot 'bin') 'codex.exe'" "$MAKER/usb-v1.0.ps1" \
  || { S74=0; bad "ps1 codex 落盘未改名 codex.exe"; }
# 1.7.2 双侧对称投放锚：ps1 必须写 maker_version、投放 repair-on-linux.sh（此前仅 sh 侧有，Windows 盘缺）
grep -q "UsbRoot 'maker_version'" "$MAKER/usb-v1.0.ps1" || { S74=0; bad "ps1 缺 maker_version 写入（Windows 盘激活上报无归因）"; }
grep -q "repair-on-linux.sh'" "$MAKER/usb-v1.0.ps1" || { S74=0; bad "ps1 入口循环缺 repair-on-linux.sh 投放（Windows 盘在 Linux 机无在线维修入口）"; }
# 三振/降级语义锚：降级分支（确定性失败）保留 Write-Warn + installedFinal = $false，不得被三振 Die 吞掉
grep -q 'Write-Warn "OpenClaw 落盘失败' "$MAKER/usb-v1.0.ps1" || { S74=0; bad "ps1 OpenClaw 降级分支（Write-Warn）缺失"; }
grep -q 'openclawInstalledFinal = \$false' "$MAKER/usb-v1.0.ps1" || { S74=0; bad "ps1 installedFinal = \$false 降级语义缺失"; }
[[ $S74 -eq 1 ]] && ok "两制作器版本 1.7.5（四处）+ BOM 断言 + ventoy.json 无 BOM 写入 + 双侧对称投放锚（maker_version/repair-on-linux）+ 升级提速锚 + codex 改名 + 降级语义锚"

# 检查 7-4a：便携运行时同版本跳拷（1.7.1 四件套 + 1.7.4 补漏 Node/OpenClaw/Pi；
# bin/*.ver 标记双侧互认 + ver_skip 四分支单测。每标记须 ≥2 处锚（跳过判定+落标写入），
# 只写一半的半残实现会被打回）
S74A=1
grep -q 'ver_skip()' "$MAKER/usb-v1.0.sh" || { S74A=0; bad "sh 缺 ver_skip()"; }
grep -q 'ver_mark()' "$MAKER/usb-v1.0.sh" || { S74A=0; bad "sh 缺 ver_mark()"; }
for __m in claude-win claude-linux portablegit codex node openclaw pi; do
  __c=$(grep -c "bin/$__m.ver" "$MAKER/usb-v1.0.sh")
  [ "$__c" -ge 2 ] || { S74A=0; bad "sh bin/$__m.ver 锚不足2处（跳过+落标）：实际 $__c"; }
done
grep -q 'Test-RuntimeVerSkip' "$MAKER/usb-v1.0.ps1" || { S74A=0; bad "ps1 缺 Test-RuntimeVerSkip"; }
grep -q 'Write-RuntimeVerMarker' "$MAKER/usb-v1.0.ps1" || { S74A=0; bad "ps1 缺 Write-RuntimeVerMarker"; }
for __m in claude-win portablegit codex node openclaw pi; do
  __c=$(grep -c 'bin\\'"$__m"'.ver' "$MAKER/usb-v1.0.ps1")
  [ "$__c" -ge 2 ] || { S74A=0; bad "ps1 bin\\$__m.ver 锚不足2处（跳过+落标）：实际 $__c"; }
done
__vt=$(mktemp -d); mkdir -p "$__vt/bin"
sed -n '/^ver_skip()/,/^}/p' "$MAKER/usb-v1.0.sh" > "$__vt/fn.sh"
. "$__vt/fn.sh"
MNT="$__vt" UPGRADE_MODE=0 ver_skip bin/x.ver 1.0 bin/x && { S74A=0; bad "ver_skip：非升级模式不应跳"; }
printf '1.0\n' > "$__vt/bin/x.ver"; : > "$__vt/bin/x"
MNT="$__vt" UPGRADE_MODE=1 ver_skip bin/x.ver 1.0 bin/x || { S74A=0; bad "ver_skip：版本一致+抽查在应跳"; }
MNT="$__vt" UPGRADE_MODE=1 ver_skip bin/x.ver 2.0 bin/x && { S74A=0; bad "ver_skip：版本不一致不应跳"; }
rm -f "$__vt/bin/x"
MNT="$__vt" UPGRADE_MODE=1 ver_skip bin/x.ver 1.0 bin/x && { S74A=0; bad "ver_skip：抽查文件缺失不应跳"; }
rm -rf "$__vt"
[[ $S74A -eq 1 ]] && ok "便携运行时跳拷（bin/*.ver 双侧 7+6 标记锚各≥2处 + ver_skip 四分支单测；1.7.4 补 Node/OpenClaw/Pi）"

# 检查 7-4b：环境自审（1.5.0 / 启动器 0.3.0）——贴错命令/装错场景自动纠偏三端齐备
S74B=1
grep -q 'SCRIPT_VERSION="0.3.0"' "$MAKER/repair-on-linux.sh" || { S74B=0; bad "启动器版本未升 0.3.0"; }
grep -q 'AI_REPAIR_AUDIT_ROOTS' "$MAKER/repair-on-linux.sh" || { S74B=0; bad "启动器缺环境自审（可测注入点）"; }
grep -q 'usb-v1.0.sh | sudo bash' "$MAKER/repair-on-linux.sh" || { S74B=0; bad "启动器自审未指路制作命令"; }
grep -q 'AI_REPAIR_LIVE_MARKER' "$MAKER/usb-v1.0.sh" || { S74B=0; bad "制作器 sh 缺 Live 环境拦截"; }
grep -q 'AI 维修 Live 系统' "$MAKER/usb-v1.0.sh" || { S74B=0; bad "制作器 sh 缺 Live 拦截文案"; }
require_each S74B '检测到已制作的本项目U盘' "缺成品U盘在场确认" usb-v1.0.sh usb-v1.0.ps1
grep -q 'repair-on-windows.bat' "$MAKER/usb-v1.0.ps1" || { S74B=0; bad "ps1 自审未指路修电脑入口"; }
# curl|bash 吞脚本行（1.7.3 补漏）：① 提示型 read 任意 flag 组合（旧正则只抓 -rp/-rsp，
# 漏 read -p / read -sp / read -r -p）；② 无输入来源的裸 read（同行无 < 重定向、无 | 管道、
# 非 while 循环头——循环头来源常写在 done 行——非 builtin read；整行注释豁免）
if grep -qE '(^|[^a-zA-Z])read( +-[a-zA-Z]+)* +-p ' "$MAKER/usb-v1.0.sh" "$MAKER/repair-on-linux.sh"; then
  S74B=0; bad "仍有提示型 read（curl|bash 会吞脚本行）"
fi
__sus=""
for __f in "$MAKER/usb-v1.0.sh" "$MAKER/repair-on-linux.sh"; do
  while IFS=: read -r __ln __rest; do
    case "$__rest" in
      *builtin\ read*|*'<'*|*'|'*|*while\ *read*) continue ;;
    esac
    __sus="$__sus
  $__f:$__ln: $__rest"
  done < <(grep -nE '(^|[^_a-zA-Z])read( |$)' "$__f" | grep -vE '^[0-9]+:[[:space:]]*#' || true)
done
if [ -n "$__sus" ]; then S74B=0; bad "存在无输入来源的裸 read：$__sus"; fi
require_each S74B 'AI_REPAIR_ASK_STDIN' "ask() 缺测试回落开关" usb-v1.0.sh repair-on-linux.sh
[[ $S74B -eq 1 ]] && ok "三端环境自审 + ask() tty 绑定（curl|bash 免吞行）"

# 检查 7-4c：升级直达（1.6.0）——检测到成品U盘三选一默认「无损升级」，升级模式跳过制盘问答
S74C=1
grep -q '直接回车 = 1 无损升级' "$MAKER/usb-v1.0.sh" || { S74C=0; bad "sh 缺三选一菜单（默认无损升级）"; }
grep -q '请选择（直接回车 = 1 无损升级）' "$MAKER/usb-v1.0.ps1" || { S74C=0; bad "ps1 缺三选一菜单（默认无损升级）"; }
grep -q 'UPGRADE_MODE=1' "$MAKER/usb-v1.0.sh" || { S74C=0; bad "sh 缺 UPGRADE_MODE 置位"; }
grep -q '\$upgradeMode = \$true' "$MAKER/usb-v1.0.ps1" || { S74C=0; bad "ps1 缺 upgradeMode 置位"; }
# 升级模式选盘：按检测到的数据分区定位物理盘，不再人工选择
grep -q 'findmnt -no SOURCE' "$MAKER/usb-v1.0.sh" || { S74C=0; bad "sh 缺升级目标定位（findmnt）"; }
grep -q 'Get-Partition -DriveLetter' "$MAKER/usb-v1.0.ps1" || { S74C=0; bad "ps1 缺升级目标定位（Get-Partition）"; }
# 升级确认：绿色无损横幅替换红色毁盘 YES
require_each S74C '回车开始升级' "缺升级模式绿色确认（回车开始升级）" usb-v1.0.sh usb-v1.0.ps1
# 勾选沿用盘上现状（升级不重问组件勾选）
require_each S74C '升级沿用盘上勾选' "缺「升级沿用盘上勾选」分流" usb-v1.0.sh usb-v1.0.ps1
# settings.conf 存在即保留（现场配置不覆盖）
grep -q '保留现有 config/settings.conf' "$MAKER/usb-v1.0.sh" || { S74C=0; bad "sh 缺 settings.conf 保留守卫"; }
grep -q '保留现有 config.settings.conf' "$MAKER/usb-v1.0.ps1" || { S74C=0; bad "ps1 缺 settings.conf 保留守卫"; }
# 升级清理旧版 Live ISO（避免盘上堆积 1.4GB 旧包）
require_each S74C 'AI-Repair-Live-v\*.iso' "缺旧版 Live ISO 清理" usb-v1.0.sh usb-v1.0.ps1
# 升级完成横幅
require_each S74C '无损升级完成' "缺「无损升级完成」横幅" usb-v1.0.sh usb-v1.0.ps1
# 出错可退出指路（选项 3 修电脑指路保留）
require_each S74C '我其实是想修电脑' "三选一缺「退出修电脑」指路项" usb-v1.0.sh usb-v1.0.ps1
[[ $S74C -eq 1 ]] && ok "升级直达：三选一默认无损升级 + 选盘/勾选/确认分流 + settings.conf 守卫 + 旧 ISO 清理"

# 检查 7-5：解压进度心跳 + exFAT 容错（1.3.2）
S75=1
grep -q 'Expand-WithProgress' "$MAKER/usb-v1.0.ps1" || { S75=0; bad "usb-v1.0.ps1 缺 Expand-WithProgress"; }
grep -q 'Write-Progress' "$MAKER/usb-v1.0.ps1" || { S75=0; bad "usb-v1.0.ps1 缺 Write-Progress"; }
grep -q 'extract_progress' "$MAKER/usb-v1.0.sh" || { S75=0; bad "usb-v1.0.sh 缺 extract_progress"; }
[ "$(grep -c 'Expand-Archive -Path' "$MAKER/usb-v1.0.ps1")" -le 1 ] || { S75=0; bad "ps1 仍有无进度 Expand-Archive 直调残留（仅允许 helper 回退分支 1 处）"; }
# 1.3.4：脚本头全局 SilentlyContinue 会压制 Write-Progress → helper 内必须临时恢复并还原
grep -q "\$ProgressPreference = 'Continue'" "$MAKER/usb-v1.0.ps1" || { S75=0; bad "ps1 Expand-WithProgress 未恢复 ProgressPreference（进度条被全局静默压制）"; }
grep -q '\$ProgressPreference = \$prevProgress' "$MAKER/usb-v1.0.ps1" || { S75=0; bad "ps1 Expand-WithProgress 未还原 ProgressPreference（会拖慢后续 BITS 下载）"; }
[[ $S75 -eq 1 ]] && ok "两制作器：解压进度心跳 + 容错（tar.exe/Write-Progress、du 轮询、入口判定）"

# 检查 7-6：掉盘鲁棒性 1.3.9（缓存保留 / 两段式 / 恢复 / 对账 / 原子写 / 文案）
S76=1
# 拷贝旗标：ps1 无 /Z 无 /MT:（掉盘方案 v1.2 负载整形——K1b 实测并发写放大 flaky
# flash 掉盘（disk 51），单线程顺序拷对劣质闪存最友好；提速不得走并发写盘路线）
grep -q '/MT:' "$MAKER/usb-v1.0.ps1" && { S76=0; bad "ps1 仍有 robocopy /MT:"; }
grep -q 'robocopy.*/Z[^a-zA-Z]' "$MAKER/usb-v1.0.ps1" && { S76=0; bad "ps1 出现 robocopy /Z"; }
# ps1 掉盘判定：robocopy 退出码 ≥8 + Test-Path 盘符检测 + 恢复函数 + 三振 Die
grep -q '\-ge 8' "$MAKER/usb-v1.0.ps1" || { S76=0; bad "ps1 缺 robocopy ≥8 失败判定"; }
grep -q 'function Wait-UsbReturn' "$MAKER/usb-v1.0.ps1" || { S76=0; bad "ps1 缺 Wait-UsbReturn 恢复函数"; }
grep -q 'function Invoke-UsbCopy' "$MAKER/usb-v1.0.ps1" || { S76=0; bad "ps1 缺 Invoke-UsbCopy 三振包装器"; }
grep -q '连续失败 3 次\|连续失败 \${fail} 次' "$MAKER/usb-v1.0.ps1" || { S76=0; bad "ps1 三振 Die 文案缺失"; }
# 拷贝段进度：Copy-TreeWithRecovery 内 Write-Progress 轮询 + 完成只认退出码
grep -q 'function Copy-TreeWithRecovery' "$MAKER/usb-v1.0.ps1" || { S76=0; bad "ps1 缺 Copy-TreeWithRecovery"; }
awk '/function Copy-TreeWithRecovery/,/^}/' "$MAKER/usb-v1.0.ps1" | grep -q 'Write-Progress' \
  || { S76=0; bad "Copy-TreeWithRecovery 缺 Write-Progress 轮询（10k 文件拷贝会被当假死）"; }
# 对账 + 原子写
grep -q 'function Assert-TreeSynced' "$MAKER/usb-v1.0.ps1" || { S76=0; bad "ps1 缺 Assert-TreeSynced 三对账"; }
grep -q "agents.json.tmp" "$MAKER/usb-v1.0.ps1" || { S76=0; bad "ps1 agents.json 未原子写"; }
# nonce：写盘动作在 Ventoy 段之后（行号序；常量定义行不算）
NP1=$(grep -n 'Write-Ok .Ventoy 引导层写入完成' "$MAKER/usb-v1.0.ps1" | head -1 | cut -d: -f1)
NP2=$(grep -n 'WriteAllText((Join-Path $Script:UsbRoot $Script:NonceFile)' "$MAKER/usb-v1.0.ps1" | head -1 | cut -d: -f1)
[ -n "$NP1" ] && [ -n "$NP2" ] && [ "$NP2" -gt "$NP1" ] || { S76=0; bad "ps1 nonce 写入时机不在 Ventoy 段之后"; }
# ps1 收尾文案（此步最慢请勿拔盘 / 杀软扫描等待）
grep -q '请勿拔盘' "$MAKER/usb-v1.0.ps1" || { S76=0; bad "ps1 缺「请勿拔盘」文案"; }
grep -q '杀毒软件扫描' "$MAKER/usb-v1.0.ps1" || { S76=0; bad "ps1 缺杀软扫描等待文案"; }

# sh 侧：CACHE 固定路径 + trap 不清缓存 + 全部下载段 dest 含 $CACHE + mountpoint 判定 + rsync 旗标 + 原子写
grep -q 'CACHE="${HOME}/.cache/ai-repair-usb-maker"' "$MAKER/usb-v1.0.sh" || { S76=0; bad "sh CACHE 未固定到 ~/.cache"; }
grep "trap .*EXIT" "$MAKER/usb-v1.0.sh" | grep -q '\$CACHE' && { S76=0; bad "sh trap 泄漏引用 \$CACHE（缓存会被误删）"; }
# 下载段 dest 均指 $CACHE：§6 主循环 + 6.5/6.6/6.7/6.8 的 fetch_retry/cache_hit 目标
for pat in 'dest="${CACHE}/${fname}"' 'portable-bin/TempClaude.exe' 'portable-bin/TempPortableGit.zip' \
           '"${CACHE}/codex-download.exe"' '"${CACHE}/${DEBIAN_NAME}"' '"${CACHE}/${NODE_FNAME}"' \
           '"${CACHE}/${OC_FNAME}"' '"${CACHE}/${PI_FNAME}"'; do
  grep -q -- "$pat" "$MAKER/usb-v1.0.sh" || { S76=0; bad "sh 下载段 dest 未指向缓存: $pat"; }
done
grep -q 'cache_hit ' "$MAKER/usb-v1.0.sh" || { S76=0; bad "sh 缺 cache_hit 缓存命中检查"; }
# 掉盘判定：mountpoint（而非 [ -d "$MNT" ]）+ umount -l 兜底 + nonce 重定位 + 三振
grep -q 'mountpoint -q "$MNT"' "$MAKER/usb-v1.0.sh" || { S76=0; bad "sh 缺 mountpoint 挂载态检测"; }
grep -q '\[ -d "\$MNT" \]' "$MAKER/usb-v1.0.sh" && { S76=0; bad "sh 仍有 [ -d \"\$MNT\" ] 掉盘判定（恒真，检测不到掉盘）"; }
grep -q 'umount -l "$MNT"' "$MAKER/usb-v1.0.sh" || { S76=0; bad "sh 缺 umount -l lazy 兜底"; }
grep -q '连续失败' "$MAKER/usb-v1.0.sh" || { S76=0; bad "sh 三振 Die 文案缺失"; }
# rsync 旗标串（含 -rt --partial --inplace，无 --no-times）
grep -q -- '-rt --partial --inplace --no-perms --no-owner' "$MAKER/usb-v1.0.sh" || { S76=0; bad "sh rsync 旗标串缺失"; }
grep -q -- '--no-times' "$MAKER/usb-v1.0.sh" && { S76=0; bad "sh rsync 带 --no-times（对账用 mtime，禁止）"; }
# sh 三对账 + 原子写 + nonce
grep -q 'assert_tree_synced' "$MAKER/usb-v1.0.sh" || { S76=0; bad "sh 缺三对账函数"; }
grep -q 'agents.json.tmp' "$MAKER/usb-v1.0.sh" || { S76=0; bad "sh agents.json 未原子写"; }
grep -q '\.ai-repair-maker-session' "$MAKER/usb-v1.0.sh" || { S76=0; bad "sh 缺 nonce 标识文件"; }
[[ $S76 -eq 1 ]] && ok "1.3.7 掉盘鲁棒性：缓存保留+两段式+恢复+对账+原子写（双侧）"

# 检查 7-7：install-automount.sh 1.0.1（ROOT 测试钩子执行级覆盖——生成物可查、mount-only 可证）
S77=1
AM="$MAKER/install-automount.sh"
if [ ! -f "$AM" ]; then
  S77=0; bad "install-automount.sh 缺失"
else
  grep -q '仅自动挂载，不执行盘上任何脚本' "$AM" || { S77=0; bad "automount 缺 mount-only 契约声明"; }
  grep -q 'v1.0.1' "$AM" || { S77=0; bad "automount 版本未升 1.0.1"; }
  if ROOT="$MOCK/amroot" bash "$AM" >/dev/null 2>&1; then
    GEN="$MOCK/amroot/usr/local/sbin/ai-usb-automount"
    [ -f "$GEN" ] || { S77=0; bad "automount 生成物 ai-usb-automount 缺失"; }
    [ -f "$MOCK/amroot/etc/udev/rules.d/99-ai-usb-automount.rules" ] || { S77=0; bad "automount udev 规则缺失"; }
    grep -q 'ExecStart=/usr/local/sbin/ai-usb-automount' "$MOCK/amroot/etc/systemd/system/ai-usb-automount.service" \
      || { S77=0; bad "automount 服务未指向固定路径（禁止指向盘上）"; }
    if [ -f "$GEN" ]; then
      sh -n "$GEN" || { S77=0; bad "automount 生成脚本语法错误"; }
      grep -q 'umask=022' "$GEN" || { S77=0; bad "automount 挂载缺 umask=022"; }
      grep -q 'umask=000' "$GEN" && { S77=0; bad "automount 仍用 umask=000（世界可写回潮）"; }
      grep -q 'nosuid' "$GEN" || { S77=0; bad "automount 缺 nosuid"; }
      grep -q 'nodev' "$GEN" || { S77=0; bad "automount 缺 nodev"; }
      # mount-only 实证：生成脚本内不得出现任何从盘上执行代码的模式
      if grep -qE '(^|[^A-Za-z.])(bash|sh|dash|source|exec)[[:space:]]|^[[:space:]]*\.[[:space:]]' "$GEN"; then
        S77=0; bad "automount 生成脚本出现解释器/exec/source 调用（破坏 mount-only 契约）"
      fi
    fi
  else
    S77=0; bad "automount ROOT 测试钩子执行失败"
  fi
fi
[[ $S77 -eq 1 ]] && ok "install-automount 1.0.1：umask=022 + nosuid/nodev + mount-only 执行级实证"

echo "=== 冒烟测试 6/8：1.7.3 pipefail 执行级回归（抽真实代码行在 set -euo pipefail 下运行） ==="
# 用例① SESSION_NONCE：旧写法 tr<urandom|head 半路退 → SIGPIPE 141 → errexit 必死；新写法有界输入
NONCE_LINE=$(grep -m1 'SESSION_NONCE="$(head -c 4096' "$MAKER/usb-v1.0.sh" || true)
if [ -z "$NONCE_LINE" ]; then
  bad "pipefail① 未找到 SESSION_NONCE 新写法（旧 SIGPIPE 写法回归？）"
else
  { echo 'set -euo pipefail'
    echo 'i=0; while [ "$i" -lt 20 ]; do'
    printf '%s\n' "$NONCE_LINE"
    echo '  [ "${#SESSION_NONCE}" -eq 32 ] || exit 1'
    echo '  i=$((i+1))'
    echo 'done'
  } > "$MOCK/pf-nonce.sh"
  if bash "$MOCK/pf-nonce.sh" >/dev/null 2>&1; then
    ok "pipefail① SESSION_NONCE 有界输入 20 轮全过"
  else
    bad "pipefail① SESSION_NONCE 行在 pipefail 下仍会打死脚本"
  fi
fi
if grep -qF "tr -dc 'a-f0-9' < /dev/urandom | head" "$MAKER/usb-v1.0.sh"; then
  bad "pipefail① 静态：旧 SIGPIPE 写法死灰复燃"
else
  ok "pipefail① 静态：旧 SIGPIPE 写法已根除"
fi
# 用例② umount 卸载循环：零挂载（grep 退 1）与 umount 必失败两态都不得打死脚本
UM_LINE=$(grep -m 1 -F 'while read -r mp; do umount "$mp" || true; done || true' "$MAKER/usb-v1.0.sh" || true)
if [ -z "$UM_LINE" ]; then
  bad "pipefail② 未找到 umount 兜底行"
else
  { echo 'set -euo pipefail'
    echo 'TARGET_DEV=/dev/nope'
    echo 'lsblk() { :; }'
    printf '%s\n' "$UM_LINE"
    echo 'lsblk() { echo /mnt/busy; }'
    echo 'umount() { return 1; }'
    printf '%s\n' "$UM_LINE"
    echo 'exit 0'
  } > "$MOCK/pf-umount.sh"
  if bash "$MOCK/pf-umount.sh" >/dev/null 2>&1; then
    ok "pipefail② umount 行：零挂载 + umount 必失败两态均存活"
  else
    bad "pipefail② umount 行在 pipefail 下仍会打死脚本"
  fi
fi
# 用例③ 进度 PCT 解析：无日志 / 有进度 / 无百分比三态，均不得被打死且取值正确
PCT_LINE=$(grep -m 1 -F 'PCT=$(grep -o' "$MAKER/usb-v1.0.sh" || true)
if [ -z "$PCT_LINE" ]; then
  bad "pipefail③ 未找到 PCT 进度解析行"
else
  cat > "$MOCK/pf-pct.sh" <<PFEOF
set -euo pipefail
WORKDIR="$MOCK/pfwd"
mkdir -p "\$WORKDIR"
$PCT_LINE
[ "\$PCT" = "0" ] || { echo "空日志 PCT=\$PCT" >&2; exit 1; }
printf '12%%\n45%%\n' > "\$WORKDIR/ventoy-cli.log"
$PCT_LINE
[ "\$PCT" = "45" ] || { echo "双行 PCT=\$PCT" >&2; exit 1; }
printf 'starting...\n' > "\$WORKDIR/ventoy-cli.log"
$PCT_LINE
[ "\$PCT" = "0" ] || { echo "无百分比 PCT=\$PCT" >&2; exit 1; }
PFEOF
  if bash "$MOCK/pf-pct.sh" >/dev/null 2>&1; then
    ok "pipefail③ PCT 解析：三态均存活且取值正确"
  else
    bad "pipefail③ PCT 行在 pipefail 下仍会打死脚本（或取值错）"
  fi
fi

# 检查 7-8：1.7.5 审计修复锚（防误清守卫双侧同文案、fetch_verified 自愈封装、
# CLAUDE_OK 挂盘上复核、CODEX_CURRENT 终验门控、同盘 ai-part 暂存双侧）
S78=1
require_each S78 '不是本项目成品U盘（可能只是拷入了入口脚本）' "缺防误清守卫文案" usb-v1.0.sh usb-v1.0.ps1
grep -q 'fetch_verified()' "$MAKER/usb-v1.0.sh" || { S78=0; bad "sh 缺 fetch_verified()"; }
grep -q 'sha_check_soft()' "$MAKER/usb-v1.0.sh" || { S78=0; bad "sh 缺 sha_check_soft()"; }
__c=$(grep -c 'fetch_verified ' "$MAKER/usb-v1.0.sh")
[ "$__c" -ge 8 ] || { S78=0; bad "sh fetch_verified 调用点不足8：实际 $__c"; }
grep -q 'CLAUDE_OK' "$MAKER/usb-v1.0.sh" || { S78=0; bad "sh 缺 CLAUDE_OK 盘上复核标志"; }
grep -q 'CODEX_CURRENT' "$MAKER/usb-v1.0.sh" || { S78=0; bad "sh 缺 CODEX_CURRENT 终验门控"; }
grep -q 'ai-part' "$MAKER/usb-v1.0.sh" || { S78=0; bad "sh 缺同盘 ai-part 暂存"; }
grep -q 'ai-part' "$MAKER/usb-v1.0.ps1" || { S78=0; bad "ps1 缺同盘 ai-part 暂存"; }
[[ $S78 -eq 1 ]] && ok "1.7.5 审计修复（防误清守卫双侧 + fetch_verified×8 自愈 + CLAUDE_OK/CODEX_CURRENT + ai-part 暂存双侧）"

echo
echo "=== UI 扫描：未入表中文字面量探测（宿主脚本）==="
# 口径（实施期定稿）：用户可见宽度由 lib-render-check（表值渲染 ≤76）兜底；
# 本扫描器职责=「未入表中文字面量探测」——非注释、非消息表段的代码行出现 CJK 即败
# （意味着有用户可见中文绕过消息表）。纯 ASCII 长代码行不是宽度问题（不打印），不拦。
# 豁免：注释行 / REM / 赋值行（如 READONLY_PROMPT）。白名单只加不暗改，新增豁免随 commit 说明。
ui_width_scan() {
  local f="$1" ln=0 bad=0 line trimmed intbl=0
  while IFS= read -r line; do
    ln=$((ln+1))
    [ "$ln" -eq 1 ] && line="${line#$(printf '\xef\xbb\xbf')}"   # UTF-8 BOM（ps1 必须有）不是内容
    case "$line" in
      *'>>> 消息表 >>>'*) intbl=1; continue ;;
      *'<<< 消息表 <<<'*) intbl=0; continue ;;
    esac
    [ "$intbl" = 1 ] && continue
    trimmed="${line#"${line%%[![:space:]]*}"}"
    case "$trimmed" in '#'*|\ REM\ *|*[A-Z_]*=*) continue ;; esac
    trimmed="${trimmed%% #*}"   # 剥行尾注释（本仓风格：空格+#；宁漏报不误报）
    if printf '%s' "$trimmed" | LC_ALL=C grep -qP '[\x80-\xFF]'; then
      echo "    ✗ $f:$ln 未入表的中文/非ASCII: ${line:0:40}…"; bad=1
    fi
  done < "$f"
  return $bad
}
# RED 证明：含未入表中文的夹具必须被咬住（防扫描器静默失效）
WF="$(mktemp)"; printf 'echo ok\nprintf "这条中文没有进消息表"\n' > "$WF"
if ui_width_scan "$WF" >/dev/null 2>&1; then bad "UI 扫描器夹具未咬住（失效）"; else ok "UI 扫描器夹具验证"; fi
rm -f "$WF"
ui_width_scan "$MAKER/repair-on-linux.sh" && ok "repair-on-linux.sh 无未入表中文" || bad "repair-on-linux.sh 有未入表中文"
# 注：ps1 不挂零 CJK 闸门——Windows 控制台经编码自举可渲染中文，en 降级非必需；
#     ps1 侧闸门 = BOM + UI 块 + 键对齐 + 表值宽度（见 ps1 UI 静态断言节）
# 调用方渲染检查：表值含 \n 的键，调用方不得用 printf '%s' 包裹（\n 不解释，会字面输出——0.3.0 回归实证）
python3 - "$MAKER/repair-on-linux.sh" <<'EOF' && ok "含换行表键调用方渲染正确" || bad "含换行表键被 printf '%s' 误包"
import re,sys
t=open(sys.argv[1],encoding='utf-8').read()
tbl=re.search(r'# >>> 消息表 >>>\n(.*?)# <<< 消息表 <<<',t,re.S).group(1)
nlkeys=set(re.findall(r"^\s{2}([a-z_0-9]+)\) printf '%s' '[^']*\\n",tbl,re.M))
hits=[k for k in nlkeys if ("printf '%s' \"$(msg "+k+")\"") in t]
if hits: print('误包键:',hits)
sys.exit(1 if hits else 0)
EOF

echo
echo "=== ps1 UI 静态断言（本机无 pwsh：BOM/自举块/键对齐，交互渲染留真机）==="
for f in repair-on-windows.ps1 usb-v1.0.ps1; do
  [ "$(head -c3 "$MAKER/$f" | od -An -tx1 | tr -d ' ')" = "efbbbf" ] && ok "$f BOM" || bad "$f 缺 BOM"
  grep -q '>>> UI-BLOCK-PS1 v1 >>>' "$MAKER/$f" && ok "$f UI 块" || bad "$f 缺 UI-BLOCK-PS1"
  grep -q 'chcp 65001' "$MAKER/$f" && ok "$f 编码自举" || bad "$f 缺编码自举"
  if python3 - "$MAKER/$f" <<'EOF'
import re,sys
t=open(sys.argv[1],encoding='utf-8-sig').read()
def block(lang):
    m=re.search(lang+r"\s*=\s*@\{((?:[^{}]|\{[^{}]*\})*)\}",t)
    return m.group(1) if m else ''
def pairs(lang): return dict(re.findall(r"'([a-z_0-9]+)'\s*=\s*'(.*?)'\s*$",block(lang),re.M))
zk,ek=pairs('zh'),pairs('en')
if not(zk and set(zk)==set(ek)): sys.exit(1)
def w(s): return sum(2 if 0x2E80<=ord(c)<=0x9FFF or 0x3000<=ord(c)<=0x303F or 0xFF00<=ord(c)<=0xFFEF else 1 for c in s)
bad=[k for k,v in ek.items() if any(ord(c)>127 for c in v) or w(v)>76]
bad+=[k for k,v in zk.items() if w(v)>76]
if bad: print('超宽/非ASCII键:',bad); sys.exit(1)
EOF
  then ok "$f zh/en 键对齐+宽度"; else bad "$f zh/en 键不齐或超宽"; fi
done

echo
echo "=== UI 块跨文件一致（宿主脚本共享层逐字节同步）==="
extract_blk() { sed -n '/>>> UI-BLOCK-SH v1 >>>/,/<<< UI-BLOCK-SH <<</p' "$MAKER/$1"; }
for pair in "repair-on-linux.sh usb-v1.0.sh" "repair-on-linux.sh install-claude-mac.sh" "repair-on-linux.sh install-automount.sh"; do
  set -- $pair
  diff <(extract_blk "$1") <(extract_blk "$2") >/dev/null && ok "sh 块一致: $1=$2" || bad "sh 块不一致: $1 vs $2"
done
for f in usb-v1.0.sh install-claude-mac.sh install-automount.sh; do
  bash tests/lib-render-check.sh "$MAKER/$f" >/dev/null 2>&1 && ok "$f 渲染无告警" || bad "$f 渲染告警/缺表"
done
extract_pblk() { sed -n '/>>> UI-BLOCK-PS1 v1 >>>/,/<<< UI-BLOCK-PS1 <<</p' "$MAKER/$1"; }
diff <(extract_pblk repair-on-windows.ps1) <(extract_pblk usb-v1.0.ps1) >/dev/null \
  && ok "ps1 块一致: repair=usb" || bad "ps1 块不一致: repair-on-windows.ps1 vs usb-v1.0.ps1"
# 小 ps1：仅 BOM + 编码自举（无消息表义务）
for f in make-debian-installer.ps1 build-mac-dualboot.ps1; do
  [ "$(head -c3 "$MAKER/$f" | od -An -tx1 | tr -d ' ')" = "efbbbf" ] && ok "$f BOM" || bad "$f 缺 BOM"
  grep -q 'chcp 65001' "$MAKER/$f" && ok "$f 编码自举" || bad "$f 缺编码自举"
done

echo
echo "=== 结果：通过 $PASS 项 / 失败 $FAIL 项 ==="
[[ $FAIL -eq 0 ]] || exit 1
