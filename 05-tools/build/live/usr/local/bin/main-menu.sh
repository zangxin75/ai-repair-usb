#!/usr/bin/env bash
# main-menu.sh —— whiptail 中文主菜单（设计 §2.6.1 七选项，§12 修订：增网络设置）
#
# 用途：展示六项主菜单；选 1-5 时以初始 prompt 启动 claude 接管固化流程，
#       选 6 时 exec claude 自由对话。
#       --offline 离线模式：隐藏依赖 AI 的项（3/4/6 替换为本地工具入口，
#       1/2 保留但标注本地可用部分说明）。
#
# 调用方：welcome.sh（第5步）
# 依赖命令：whiptail claude
set -euo pipefail

TASKS_DIR="/usr/local/share/tasks"
OFFLINE=0
for arg in "$@"; do
    case "$arg" in
        --offline) OFFLINE=1 ;;
        --help|-h)
            cat <<'EOF'
用法: main-menu.sh [--offline]
whiptail 中文主菜单，七选项；选 1-5 以任务文本启动 claude，选 6 自由对话，选 7 网络设置。
--offline  离线模式：仅保留不依赖 AI 的本地工具入口。
EOF
            exit 0 ;;
        *) echo "未知参数: $arg" >&2; exit 64 ;;
    esac
done

task_prompt() { cat "$TASKS_DIR/$1"; }

if [[ $OFFLINE -eq 1 ]]; then
    exec offline-menu.sh
fi

while true; do
    CHOICE=$(whiptail --title "AI 电脑维修助手" --menu \
        "请选一个任务（↑↓ 选择，回车确认）：" 20 62 7 \
        "1" "电脑体检（自动全面检测，推荐新手）" \
        "2" "重装系统（自动推荐最优方案）" \
        "3" "忘记开机密码" \
        "4" "备份/抢救文件" \
        "5" "硬件检测（硬盘/内存/温度）" \
        "6" "自由对话（直接说出您的问题）" \
        "7" "网络设置（连接/更换 WiFi，手机共享）" \
        3>&1 1>&2 2>&3) || exit 0

    case "$CHOICE" in
        1) exec claude "$(task_prompt tijian.txt)" ;;
        2) exec claude "$(task_prompt reinstall.txt)" ;;
        3) exec claude "$(task_prompt password.txt)" ;;
        4) exec claude "$(task_prompt backup.txt)" ;;
        5) exec claude "$(task_prompt hardware.txt)" ;;
        6) exec claude ;;
        7) wiz_rc=0; net-wizard.sh || wiz_rc=$?
           [[ $wiz_rc -eq 10 ]] && exec offline-menu.sh   # 通用规则：10 一律进离线菜单
           # 0=向导报成功 → 重跑五级诊断确认（对齐 welcome/offline-menu 契约，终审 M7）；130=回菜单
           if [[ $wiz_rc -eq 0 ]]; then
               if check-network.sh >/dev/null 2>&1; then
                   whiptail --msgbox "网络已连通。" 8 50 || true
               else
                   whiptail --msgbox "向导已完成，但网络检查未通过。\n可回主菜单用「7 网络设置」重试。" 10 58 || true
               fi
           fi
           ;;
    esac
done
