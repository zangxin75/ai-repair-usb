#!/usr/bin/env bash
# net-persist.sh —— WiFi 连接配置持久化（设计 §5.6）
#
# 用途：WiFi 密码跨启动持久化。保存时剥离机器绑定字段（跨客户机静默失灵根源），
#       文件名=连接 UUID（同名 SSID 不互覆）；恢复时 install -m 600 补权限
#       （NM 拒载非 600 keyfile；exFAT 无权限位，拷回时补——auth_token 同款模式）。
# 子命令：
#   save <UUID>   保存指定连接（剥离 [wifi]/[ethernet] 段 mac-address → LRU 20 淘汰）
#   restore       恢复全部已存配置并 nmcli connection reload（失败告警不卡启动）
#   purge         手动触发 LRU 淘汰
#   --help        用法
# 测试口 env：NM_SYS_DIR / PERSIST_DIR / PERSIST_LRU_MAX
# 安全：PSK 明文，与 auth_token 同威胁模型（U盘遗失即作废凭证并改 WiFi 密码）
set -uo pipefail

NM_DIR="${NM_SYS_DIR:-/etc/NetworkManager/system-connections}"
STORE="${PERSIST_DIR:-/mnt/ventoy/config/system-connections}"
LRU_MAX="${PERSIST_LRU_MAX:-20}"

show_help() {
    cat <<'EOF'
用法: net-persist.sh save <连接UUID> | restore | purge
WiFi 密码跨启动持久化（保存到U盘数据分区，换机/重启自动回连）。
EOF
}

# 剥离机器绑定字段：仅删 [wifi]/[ethernet] 段内 mac-address 系行（其他段一律保留）
strip_machine_fields() {  # $1=输入文件，stdout=剥离后内容
    sudo awk '
        /^\[/ { sec=$0 }
        (sec=="[wifi]" || sec=="[ethernet]") && \
            $0 ~ /^[[:space:]]*(mac-address|cloned-mac-address)[[:space:]]*=/ { next }
        { print }
    ' "$1"
}

# LRU 淘汰：超过上限按 [connection] timestamp（缺=0）最旧先删；同戳按文件名序（顺序确定）
cmd_purge() {
    [ -d "$STORE" ] || return 0
    local n victim ts f
    n=$(ls -1 "$STORE"/*.nmconnection 2>/dev/null | wc -l)
    while [ "$n" -gt "$LRU_MAX" ]; do
        victim=$(for f in "$STORE"/*.nmconnection; do
            ts=$(sed -n 's/^timestamp=//p' "$f" | head -n1)
            printf '%s %s\n' "${ts:-0}" "$f"
        done | sort -n -k1,1 -k2,2 | head -n1 | cut -d' ' -f2-)
        rm -f "$victim"
        n=$((n-1))
    done
}

cmd_save() {  # $1=连接 UUID
    local uuid="$1" src
    # 先剥离 NM 内存中的接口绑定（设计 §5.6），再按 FILENAME 找 keyfile
    sudo nmcli connection modify "$uuid" connection.interface-name "" 2>/dev/null || true
    src=$(nmcli -t -f UUID,FILENAME connection show 2>/dev/null \
          | awk -F: -v u="$uuid" '$1==u {print $2; exit}')
    if [ -z "$src" ] || [ ! -f "$src" ]; then
        echo "    未找到该连接的配置文件，跳过保存（不影响本次联网）。"
        return 1
    fi
    mkdir -p "$STORE"
    strip_machine_fields "$src" | sudo tee "$STORE/$uuid.nmconnection.tmp" >/dev/null \
        && sudo mv "$STORE/$uuid.nmconnection.tmp" "$STORE/$uuid.nmconnection" || {
        echo "    WiFi 配置保存失败（U盘写异常），不影响本次联网。"
        rm -f "$STORE/$uuid.nmconnection.tmp" 2>/dev/null || true
        return 1
    }
    chmod 600 "$STORE/$uuid.nmconnection" 2>/dev/null || true   # exFAT 无权限位，尽力而为
    cmd_purge
    echo "    已记住此网络（下次插本U盘自动连接）。"
}

cmd_restore() {
    [ -d "$STORE" ] || return 0
    ls "$STORE"/*.nmconnection >/dev/null 2>&1 || return 0
    local f n=0 fail=0
    for f in "$STORE"/*.nmconnection; do
        [ -e "$f" ] || continue
        if sudo install -o root -g root -m 600 "$f" "$NM_DIR/$(basename "$f")"; then
            n=$((n+1))
        else
            fail=$((fail+1))
        fi
    done
    [ "$fail" -gt 0 ] && echo "    警告：$fail 条 WiFi 配置恢复失败（U盘异常？），已跳过。" >&2
    if [ "$n" -gt 0 ]; then
        sudo nmcli connection reload
        echo "    已恢复 $n 条已保存的 WiFi 配置，正在自动连接…"
    fi
    return 0
}

case "${1:-}" in
    --help|-h) show_help; exit 0 ;;
    save)    [ -n "${2:-}" ] || { echo "缺 UUID 参数" >&2; exit 64; }; cmd_save "$2" ;;
    restore) cmd_restore ;;
    purge)   cmd_purge ;;
    *)       show_help; exit 64 ;;
esac
