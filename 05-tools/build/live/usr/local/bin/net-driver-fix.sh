#!/usr/bin/env bash
# net-driver-fix.sh —— 未驱动无线网卡离线修复（设计 §5.3）
#
# 用途：枚举无驱动绑定的网卡（PCI 经 lspci -nnk / USB 经 lsusb），查数据分区
#       固件库 index.json，命中且内核够新则走修复序列（拷固件→modprobe 重载）。
# 退出码：恒 0（尽力而为工具；结果由调用方重扫接口判定，降级语义）。
#   --help        用法
#   --ver-le A B  版本比较（A≤B 退出 0，否则 1；sort -V 语义，设计 §5.2 写死）
# 测试口 env：FW_ROOT / INDEX_JSON / LIB_FIRMWARE / NET_BRINGUP_LOG
set -uo pipefail

FW_ROOT="${FW_ROOT:-/mnt/ventoy/firmware}"
INDEX_JSON="${INDEX_JSON:-$FW_ROOT/index.json}"
LIB_FIRMWARE="${LIB_FIRMWARE:-/lib/firmware}"
LOG="${NET_BRINGUP_LOG:-/mnt/ventoy/config/logs/net-bringup.log}"

show_help() {
    cat <<'EOF'
用法: net-driver-fix.sh [--auto] [--ver-le A B]
扫描未驱动网卡并尝试用 U盘 固件库离线修复；全程中文，结果写 net-bringup.log。
无参数即全流程；退出码恒 0（尽力而为，成败由调用方重扫接口判定）。
EOF
}

# 版本比较：A ≤ B（sort -V 语义；字典序把 "6.10" 排在 "6.9" 前，必错——设计 §5.2）
ver_le() { [ "$1" = "$2" ] || [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n1)" = "$1" ]; }

log() {  # 日志目录不存在则静默跳过（降级语义 GC-10）
    local d; d=$(dirname "$LOG")
    [ -d "$d" ] && printf '%s %s\n' "$(date '+%F %T')" "$*" >> "$LOG" || true
    echo "    $*"
}

kernel_ver() { uname -r | sed 's/^\([0-9]*\.[0-9]*\.[0-9]*\).*/\1/'; }

# 枚举未绑定驱动的网络类 PCI 设备（-nnk 才有 Kernel driver in use）：输出 "vid:pid dbdf 型号"
# GC-13 mawk 红线：{4} 区间量词禁用，全部展开（mawk 恒 NO-MATCH，smoke 宿主 gawk 会假绿）
list_unbound_pci() {
    lspci -nnk 2>/dev/null | awk '
        /^[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]\.[0-9]/ {
            if (isnet && !bound && vidpid != "") print vidpid, dbdf, name
            dbdf=$1; isnet=0; bound=0; vidpid=""
            name=$0; sub(/^[^ ]+ /, "", name)          # 去掉首列 dbdf（日志观感）
            if ($0 ~ /\[02[0-9a-f][0-9a-f]\]:/) isnet=1
            if (match($0, /\[[0-9a-f][0-9a-f][0-9a-f][0-9a-f]:[0-9a-f][0-9a-f][0-9a-f][0-9a-f]\]/))
                vidpid=substr($0, RSTART+1, RLENGTH-2)
        }
        /Kernel driver in use/ { bound=1 }
        END { if (isnet && !bound && vidpid != "") print vidpid, dbdf, name }
    '
}

# 枚举 index.json 中在场且无驱动绑定的 USB 网卡：输出 "vid:pid - 模块名"
list_unbound_usb() {
    [ -f "$INDEX_JSON" ] || return 0
    command -v lsusb >/dev/null 2>&1 || return 0
    local id mod
    jq -r '.devices[] | select(.bus=="usb") | .id + " " + .module' "$INDEX_JSON" 2>/dev/null \
    | while read -r id mod; do
        lsusb -d "$id" >/dev/null 2>&1 || continue
        lsusb -t 2>/dev/null | grep -q "Driver=$mod" && continue
        printf '%s - %s\n' "$id" "$mod"
    done
}

# 查 index.json：输出 "module|固件glob(空格分隔)|min_kernel|型号"；未命中/无库退出 1
lookup_index() {
    [ -f "$INDEX_JSON" ] || return 1
    jq -er --arg id "$1" \
        '[.devices[] | select(.id==$id)][0] | [.module, (.firmware|join(" ")), .min_kernel, .name] | join("|")' \
        "$INDEX_JSON" 2>/dev/null
}

repair_device() { :; }   # T3 实现本体（先留桩，T2 只验枚举与分支）

# 单个设备分派：三分支（可修 / 内核太旧 / 未收录记日志）
dispatch_one() {  # $1=vid:pid $2=dbdf(或-) $3=型号 $4=bus
    local id="$1" dbdf="$2" name="$3" bus="$4"
    log "检测到未驱动网卡: $id $name"
    local rec mod globs mink rname
    if ! rec=$(lookup_index "$id"); then
        log "固件库未收录: $id $name（走兜底链）"
        return 0
    fi
    mod=$(printf '%s' "$rec" | cut -d'|' -f1)
    globs=$(printf '%s' "$rec" | cut -d'|' -f2)
    mink=$(printf '%s' "$rec" | cut -d'|' -f3)
    rname=$(printf '%s' "$rec" | cut -d'|' -f4)
    if ! ver_le "$mink" "$(kernel_ver)"; then
        echo "    此网卡（$rname）需更新版本维修系统（要求内核 ≥$mink，当前 $(kernel_ver)）。"
        log "内核过旧不可修: $id 需 $mink 当前 $(kernel_ver)"
        return 0
    fi
    [ "$dbdf" = "-" ] && dbdf=""
    repair_device "$bus" "$dbdf" "$mod" "$globs"
}

main() {
    echo "    正在检查网卡驱动状态…"
    local any=0 id dbdf name
    while read -r id dbdf name; do
        [ -n "$id" ] || continue
        any=1
        dispatch_one "$id" "$dbdf" "$name" pci
    done < <(list_unbound_pci)
    while read -r id dbdf name; do
        [ -n "$id" ] || continue
        any=1
        dispatch_one "$id" "$dbdf" "$name" usb
    done < <(list_unbound_usb)
    [ "$any" -eq 0 ] && echo "    未发现待修复的网卡。"
    return 0
}

case "${1:-}" in
    --help|-h) show_help; exit 0 ;;
    --ver-le) ver_le "$2" "$3" ;;
    *) main; exit 0 ;;
esac
