#!/usr/bin/env bash
# net-wizard.sh —— 中文网络配置向导（设计 §6；替代 nmtui 的用户面）
#
# 用途：rfkill/驱动自检 → 四分支菜单（WiFi/手机共享/网线重试/离线）。
#       入口：welcome ①级失败自动进入；offline-menu/main-menu 亦可进入。
# 退出码（设计 §7 契约）：
#   0   联网成功（调用方重跑 check-network.sh 确认）
#   10  用户选「进入离线模式」（调用方一律 exec offline-menu.sh）
#   130 用户取消/返回上级（Esc 任何一层都是 130，不死循环）
# 测试口 env：SCAN_DWELL / WPA_WAIT / POLL_IFACE
set -uo pipefail

SCAN_DWELL="${SCAN_DWELL:-8}"    # 扫描后判「新网卡出现」的等待秒数
WPA_WAIT="${WPA_WAIT:-25}"       # 连接超时秒数
POLL_IFACE="${POLL_IFACE:-60}"   # 手机共享轮询上限秒

show_help() {
    cat <<'EOF'
用法: net-wizard.sh
中文网络配置向导：连 WiFi / 手机 USB 共享 / 网线重试 / 离线模式。
退出码：0=联网成功 10=选择离线模式 130=取消返回。
EOF
}

wiz() { whiptail --title "网络配置向导" "$@"; }

# 自检0：飞行模式/无线开关（设计 §6）
check_rfkill() {
    command -v rfkill >/dev/null 2>&1 || return 0
    if rfkill list 2>/dev/null | grep -qi 'Soft blocked: yes'; then
        wiz --msgbox "检测到无线被禁用（飞行模式/Fn 无线开关）。\n已为您一键解除，请确保物理无线开关也已打开。" 10 60 || true
        sudo rfkill unblock all 2>/dev/null || true
        sleep 2
    fi
    if rfkill list 2>/dev/null | grep -qi 'Hard blocked: yes'; then
        wiz --msgbox "无线被硬件开关关闭。\n请检查机身的无线物理开关或 Fn+F无线组合键后重试。" 10 60 || true
    fi
}

# 自检1：有未驱动网卡先自动修（设计 §3：修复成功用户无感）
check_driver() {
    command -v net-driver-fix.sh >/dev/null 2>&1 || return 0
    echo "    正在检查网卡驱动…"
    net-driver-fix.sh || true
}

iface_list() {
    ip -brief link show 2>/dev/null | awk '{printf "  %s (%s)\n", $1, $2}' || true
}

# 连接失败中文归类（设计 §6：密码错误/信号弱/超时/需网页登录）
fail_reason() {  # $1=nmcli stderr 文本，stdout=中文一行 + 下一步建议
    case "$1" in
        *[Ss]ecrets*|*password*|*PSK*)
            echo "密码错误：请确认大小写后重试。" ;;
        *timeout*|*Timeout*)
            echo "连接超时：信号可能较弱，请靠近路由器后重试。" ;;
        *"not found"*|*No*network*)
            echo "未找到该网络：可能已关闭或超出范围，请重新扫描。" ;;
        *)
            echo "连接失败（$(echo "$1" | head -c 60)）。" ;;
    esac
}

# ---------- WiFi 分支 ----------
wifi_connect_one() {  # $1=SSID $2=密码（空=开放网络），stdout 不用；返回 0 成功
    local ssid="$1" pw="$2" err
    # timeout 包裹：坏路由/弱信号下 nmcli 自身超时可达 90s+，向导会假死（终审 M1）
    if [ -n "$pw" ]; then
        err=$(timeout "$WPA_WAIT" nmcli dev wifi connect "$ssid" password "$pw" 2>&1 >/dev/null) || {
            echo "    $(fail_reason "$err")"
            return 1
        }
    else
        err=$(timeout "$WPA_WAIT" nmcli dev wifi connect "$ssid" 2>&1 >/dev/null) || {
            echo "    $(fail_reason "$err")"
            return 1
        }
    fi
    return 0
}

wifi_branch() {
    while true; do
        echo "    正在扫描附近的 WiFi…"
        nmcli dev wifi rescan 2>/dev/null || true
        sleep "$SCAN_DWELL"
        local lines=() n=0 line
        # -t 冒号格式：SSID:SIGNAL:SECURITY（SSID 内转义 \: 还原；≤10 条）
        while IFS= read -r line; do
            [ -z "$line" ] && continue
            n=$((n+1)); [ "$n" -gt 10 ] && break
            lines+=("$n" "$line")
        # -t 冒号格式下 SSID 含冒号会被转义（\:），从左切分会错位（终审 M2）——
        # 占位符护住转义冒号后从右取 SIGNAL/SECURITY 末两列，SSID=剩余头部
        done < <(nmcli -t -f SSID,SIGNAL,SECURITY dev wifi list 2>/dev/null | \
                 awk -F: 'NF>=3 {s=$0; gsub(/\\:/,"\x01",s); n=split(s,a,":"); sec=a[n]; sig=a[n-1]; ssid=s; sub(/:[^:]*:[^:]*$/,"",ssid); gsub(/\x01/,":",ssid); printf "%s [%s%%] %s\n", ssid, sig, sec}')
        if [ "$n" -eq 0 ]; then
            wiz --msgbox "未扫描到 WiFi。\n可尝试：靠近路由器 / 检查路由器是否开启 / 改用手机共享网络。" 10 62 || true
            return 130
        fi
        lines+=("$((n+1))" "手动输入隐藏网络")
        local sel
        sel=$(wiz --menu "选择要连接的 WiFi（数字为信号强度参考）：" 20 70 10 \
            "${lines[@]}" 3>&1 1>&2 2>&3) || return 130
        local ssid pw
        if [ "$sel" = "$((n+1))" ]; then
            ssid=$(wiz --inputbox "请输入隐藏网络的名称（SSID）：" 9 60 3>&1 1>&2 2>&3) || return 130
        else
            ssid=$(printf '%s' "${lines[$((sel*2-1))]}" | sed 's/ \[[0-9]*%\].*//')
        fi
        [ -z "$ssid" ] && return 130
        if wiz --yesno "「$ssid」是否需要密码？" 8 50; then
            pw=$(wiz --passwordbox "请输入「$ssid」的 WiFi 密码：" 9 60 3>&1 1>&2 2>&3) || return 130
        else
            pw=""
        fi
        echo "    正在连接 $ssid…"
        if wifi_connect_one "$ssid" "$pw"; then
            echo "    已连接到 $ssid。"
            # captive portal 检测（G2/设计 §6：①~③ 通但 ④ 不通=需网页认证，一键开浏览器）
            local cn_rc=0
            check-network.sh --quiet 2>/dev/null || cn_rc=$?
            if [ "$cn_rc" -eq 4 ]; then
                if wiz --yesno "该网络需要网页认证（如酒店/校园网）。\n现在打开浏览器完成认证？" 10 60; then
                    firefox-esr >/dev/null 2>&1 &
                fi
            elif [ "$cn_rc" -ne 0 ]; then
                echo "    已关联 WiFi，但网络检查第 $cn_rc 级未通过（可稍后在主菜单重试）。"
            fi
            if wiz --yesno "记住此网络？（下次插本U盘自动连接）" 8 56; then
                local uuid
                uuid=$(nmcli -t -f NAME,UUID connection show --active 2>/dev/null \
                       | awk -F: -v s="$ssid" '$1==s {print $2; exit}')
                [ -n "$uuid" ] && net-persist.sh save "$uuid" || true
            fi
            return 0
        fi
        # 失败后：重试/换网/返回（循环替代递归；每层取消都冒泡 130，不死循环）
        local act
        act=$(wiz --menu "连接未成功，请选择：" 12 60 3 \
            "1" "重试（重新输入密码）" "2" "换一个网络" "3" "返回主菜单" \
            3>&1 1>&2 2>&3) || return 130
        case "$act" in
            1|2) continue ;;
            *)   return 130 ;;
        esac
    done
}

# ---------- 主菜单 ----------
# 手机 USB 共享（设计 §6-[2]）：分步引导 → 轮询新网卡出现 → NM 自动 DHCP → 重跑五级诊断
usb_tether_branch() {
    wiz --msgbox "安卓手机：
1. 用数据线连接手机与电脑
2. 手机上打开「设置 → 个人热点 → USB 网络共享」" 10 62 || return 130
    wiz --msgbox "苹果手机：
1. 打开「个人热点」
2. 用数据线连接，在手机上点「信任」" 10 62 || return 130
    wiz --msgbox "完成后按回车，开始等待网络就绪（最长 ${POLL_IFACE} 秒）。" 8 60 || return 130
    # 轮询等新网卡出现（usb0/usb1/enx… 常见命名；ip -brief 输出格式：名字 状态 MAC 旗标）
    local i
    for ((i=0; i<POLL_IFACE; i+=2)); do
        if ip -brief link show 2>/dev/null | grep -E '^(usb[0-9]|enx|wwan)[^ ]*[[:space:]]+UP[[:space:]]' >/dev/null; then
            echo "    已检测到手机共享网卡，等待获取地址…"
            sleep 3   # NM 自动 DHCP
            if check-network.sh --quiet 2>/dev/null; then
                wiz --msgbox "手机共享网络已就绪！" 7 44 || true
                return 0
            fi
            rerun_check
            return $?
        fi
        echo "    等待手机共享网络出现…($i/${POLL_IFACE}s)"
        sleep 2
    done
    wiz --msgbox "未检测到手机共享网卡。\n请确认：数据线插稳 / 手机已开 USB 网络共享 / 手机未锁屏休眠。\n（部分电脑 BIOS 禁用 USB 网络，可换安卓机或插网线。）" 13 62 || true
    menu_main
}
menu_main() {
    echo "    当前网络接口："
    iface_list
    local c
    c=$(wiz --menu "请选择联网方式：" 16 64 4 \
        "1" "连接 WiFi（扫描附近无线网络）" \
        "2" "手机 USB 共享网络（现场无 WiFi 兜底）" \
        "3" "我已插好网线 / USB 网卡 → 重新检测" \
        "4" "进入离线模式（本地工具可用）" \
        3>&1 1>&2 2>&3) || return 130
    case "$c" in
        1) wifi_branch ;;
        2) usb_tether_branch ;;
        3) rerun_check ;;
        4) return 10 ;;
    esac
}

rerun_check() {
    if check-network.sh --quiet 2>/dev/null; then
        wiz --msgbox "网络已连通！" 7 40 || true
        return 0
    fi
    wiz --msgbox "仍未检测到网络连接。\n请检查网线/USB 网卡插好后重试，或选择其他方式。" 9 60 || true
    menu_main
}

main() {
    check_rfkill
    check_driver
    menu_main
    local rc=$?
    exit "$rc"
}

case "${1:-}" in
    --help|-h) show_help; exit 0 ;;
    *)         main ;;
esac
