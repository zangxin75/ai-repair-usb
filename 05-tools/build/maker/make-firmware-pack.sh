#!/usr/bin/env bash
# make-firmware-pack.sh —— 离线固件库生成管线（设计 §5.5，构建机侧联网运行）
#
# 用途：解析目标内核 modules.alias → 生成 device(VID:PID)→module 映射；
#       厂商目录整体收录（软链解引用为实文件，exFAT 红线）+ 携带 LICENCE.*；
#       产出 firmware-pack/ + firmware-pack.tar.gz + SHA256SUMS。
# 用法: make-firmware-pack.sh --modules-alias <path> --firmware-src <dir> --out <dir> --kernel <ver>
# 退出码：0=成功且重点家族齐；1=用法/运行错误；2=成功但重点家族缺记录（人工核对闸门）
set -euo pipefail

VENDOR_DIRS="iwlwifi mediatek rtw88 rtw89 ath11k ath12k brcm"
# 白名单模块族（无线；有线 e1000e 等明确排除——设计 §2 非目标）
MODULE_RE='^(iwlwifi|iwlmvm|mt79[0-9]+[a-z]*|rtw8[0-9]_[a-z0-9]+|ath1[12]k([_-][a-z0-9]+)?|brcmfmac|brcmsmac|mt76[0-9a-z_]*)$'

# 内置重点设备表（ID|型号|min_kernel，源自设计 §1.2；实产时对照真实 alias 复核）
DEVICE_TABLE='
8086:272b|Intel BE200 (WiFi 7)|6.5
8086:272c|Intel BE202 (WiFi 7)|6.5
14c3:7925|MediaTek MT7925 (WiFi 7)|6.7
14c3:7927|MediaTek MT7927 (WiFi 7)|6.11
10ec:b852|Realtek RTL8852BE|5.17
10ec:8922|Realtek RTL8922AE (WiFi 7)|6.10
17cb:1103|Qualcomm QCNCM865 (ath12k)|6.3
8086:2725|Intel AX210|5.10
8086:2726|Intel AX211|5.14
14c3:0616|MediaTek MT7922|5.16
'
FAMILIES="8086:272b 14c3:7925 10ec:8922 17cb:1103"   # BE200/MT7925/RTL8922AE/ath12k 各 ≥1 条

show_help() { sed -n '2,9p' "$0"; }

ALIAS=""; SRC=""; OUT=""; KVER=""
while [ $# -gt 0 ]; do
    case "$1" in
        --modules-alias) ALIAS="$2"; shift 2 ;;
        --firmware-src)  SRC="$2";   shift 2 ;;
        --out)           OUT="$2";   shift 2 ;;
        --kernel)        KVER="$2";  shift 2 ;;
        --help|-h)       show_help; exit 0 ;;
        *) echo "未知参数: $1" >&2; exit 1 ;;
    esac
done
[ -n "$ALIAS" ] && [ -n "$SRC" ] && [ -n "$OUT" ] && [ -n "$KVER" ] \
    || { show_help >&2; exit 1; }
[ -f "$ALIAS" ] || { echo "modules.alias 不存在: $ALIAS" >&2; exit 1; }

PKG="$OUT/firmware-pack"
rm -rf "$PKG"; mkdir -p "$PKG"

# ---------- 1) 解析 modules.alias（pci:v00008086d00002725… → 8086:2725；usb:v0E8Dp7961…） ----------
parse_alias() {
    {
        sed -n 's/^alias pci:v\([0-9A-Fa-f]\{8\}\)d\([0-9A-Fa-f]\{8\}\)[^ ]*[[:space:]]\+\([A-Za-z0-9_-]\+\)$/pci \1 \2 \3/p' "$ALIAS"
        sed -n 's/^alias usb:v\([0-9A-Fa-f]\{4\}\)p\([0-9A-Fa-f]\{4\}\)[^ ]*[[:space:]]\+\([A-Za-z0-9_-]\+\)$/usb \1 \2 \3/p' "$ALIAS"
    } | while read -r bus v d m; do
        printf '%s' "$m" | grep -Eq "$MODULE_RE" || continue
        vid=$(printf '%s' "$v" | sed 's/^0\{4\}//' | tr 'A-F' 'a-f')
        did=$(printf '%s' "$d" | sed 's/^0\{4\}//' | tr 'A-F' 'a-f')
        [ -n "$vid" ] && [ -n "$did" ] || continue
        printf '%s %s:%s %s\n' "$bus" "$vid" "$did" "$m"
    done | sort -u -k2,2
}

# ---------- 2) 厂商目录整体收录（软链解引用为实文件） ----------
for d in $VENDOR_DIRS; do
    [ -d "$SRC/$d" ] || continue
    mkdir -p "$PKG/$d"
    (cd "$SRC/$d" && find . -type f -exec cp --parents {} "$PKG/$d/" \;)
    (cd "$SRC/$d" && find . -type l | while read -r l; do
        tgt=$(readlink -f "$l") || continue
        [ -f "$tgt" ] || continue
        mkdir -p "$PKG/$d/$(dirname "$l")"   # 深层软链（ath11k/hw2.1 结构）父目录可能尚未由 find -type f 创建
        cp -L "$tgt" "$PKG/$d/$l"
    done)
done
# iwlwifi 实物结构：iwlwifi-*.ucode 平铺在 linux-firmware 顶层（无子目录），单独收录
if ls "$SRC"/iwlwifi-*.ucode >/dev/null 2>&1; then
    mkdir -p "$PKG/iwlwifi"
    cp -L "$SRC"/iwlwifi-*.ucode "$PKG/iwlwifi/" 2>/dev/null
fi
# LICENCE 携带（再分发合规，设计 §5.5-3）
find "$SRC" -maxdepth 1 -type f \( -iname 'LICENCE*' -o -iname 'LICENSE*' \) \
    -exec cp {} "$PKG/" \; 2>/dev/null || true
# 包内零软链断言（exFAT 红线）
[ -z "$(find "$PKG" -type l)" ] || { echo "错误：包内残留符号链接" >&2; exit 1; }

# ---------- 3) index.json（目录级 glob 兜底，设计 §5.2；两次遍历：先 TSV 再 jq 聚合） ----------
MAP_TMP=$(mktemp); trap 'rm -f "$MAP_TMP"' EXIT
parse_alias > "$MAP_TMP"
{
    printf '{\n  "version": "%s",\n  "devices": [\n' "$(date +%F)"
    first=1
    while read -r bus id mod; do
        [ -n "$id" ] || continue
        row=$(printf '%s\n' "$DEVICE_TABLE" | grep -F "$id|" | head -n1 || true)   # pipefail 防 grep 无匹配杀死脚本（critic 实证）
        if [ -n "$row" ]; then
            name=$(printf '%s' "$row" | cut -d'|' -f2)
            mink=$(printf '%s' "$row" | cut -d'|' -f3)
        else
            name="$mod"
            mink="$KVER"
        fi
        case "$mod" in
            iwlwifi|iwlmvm) dir=iwlwifi ;;
            mt79*|mt76*)    dir=mediatek ;;
            rtw88*)         dir=rtw88 ;;
            rtw89*)         dir=rtw89 ;;
            ath11k*)        dir=ath11k ;;
            ath12k*)        dir=ath12k ;;
            brcm*)          dir=brcm ;;
            *)              continue ;;   # 白名单外模块不出条目
        esac
        [ -d "$PKG/$dir" ] || continue    # 固件目录不存在的不出条目（避免死索引）
        [ "$first" -eq 0 ] && printf ',\n'
        first=0
        jq -cn --arg id "$id" --arg bus "$bus" --arg name "$name" \
               --arg mod "$mod" --arg fw "$dir/*" --arg mink "$mink" \
            '{id:$id,bus:$bus,name:$name,module:$mod,firmware:[$fw],min_kernel:$mink}' \
            | sed 's/^/    /'
    done < "$MAP_TMP"
    printf '\n  ]\n}\n'
} > "$PKG/index.json"

# ---------- 4) 重点家族核对闸门（设计 §5.5-4） ----------
miss=0
for fam in $FAMILIES; do
    grep -q "\"$fam\"" "$PKG/index.json" || { echo "警告：重点家族 $fam 无 index 记录，请人工核对" >&2; miss=1; }
done

# ---------- 5) SHA256SUMS + tar.gz ----------
(cd "$PKG" && find . -type f ! -name SHA256SUMS -exec sha256sum {} + | sort -k2 > SHA256SUMS)
tar -czf "$OUT/firmware-pack.tar.gz" -C "$OUT" firmware-pack
echo "产物：$OUT/firmware-pack（$(du -sh "$PKG" | cut -f1)）+ firmware-pack.tar.gz"
[ "$miss" -eq 0 ] || exit 2
