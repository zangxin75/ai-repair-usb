#!/usr/bin/env bash
# welcome.sh V2 —— AI 电脑维修 U盘 启动总编排脚本
#
# 用途：Live 系统自动登录后由 xfce4-terminal 自动调用，完成启动五步编排：
#   第1步 挂载 Ventoy 数据分区（mount-ventoy-data.sh → /mnt/ventoy）
#   第2步 网络引导（设计 §3：2.0 恢复已存 WiFi 回连 → 五级诊断 → ①级失败自动进
#        中文向导 net-wizard.sh；130/②⑤级回落三选，10 一律进离线）
#   第3步 凭证：读 /mnt/ventoy/config/auth_token，无则引导输入并写回（权限 600）
#   第4步 中文使用说明（结论先行，每屏 ≤7 行）
#   第5步 主菜单（main-menu.sh；离线模式传 --offline）
#   另：解包 update-claude.sh 下载的 claude-code 更新包到可写层优先加载，失败静默回退内置版
#
# 调用方：xfce4-terminal 自启动项（Live 系统自动登录后）
# 依赖命令：whiptail mount-ventoy-data.sh check-network.sh net-wizard.sh net-persist.sh main-menu.sh offline-menu.sh
set -euo pipefail

VENTOY_MNT="${VENTOY_MNT:-/mnt/ventoy}"   # 测试口（smoke 指夹具）
CONFIG_DIR="$VENTOY_MNT/config"
TOKEN_FILE="$CONFIG_DIR/auth_token"
UPDATE_PKG="$CONFIG_DIR/claude-code-latest.tar.gz"
RUNTIME_CLAUDE="/opt/claude-code-runtime"

show_help() {
    cat <<'EOF'
用法: welcome.sh
启动总编排：挂载数据分区 → 网络诊断 → 凭证配置 → 使用说明 → 主菜单。
无参数，由 Live 系统自启动调用。
EOF
}
[[ "${1:-}" == "--help" ]] && { show_help; exit 0; }

say() { echo; echo "==> $*"; }

# ---------- 第1步：挂载 Ventoy 数据分区 ----------
say "第1步/共5步：挂载 U盘 数据分区"
if ! mount-ventoy-data.sh; then
    whiptail --title "挂载失败" --msgbox \
        "未能挂载 U盘 数据分区（/mnt/ventoy）。\n配置、镜像和凭证都在该分区上。\n将进入离线模式（部分功能不可用）。" \
        12 60
    OFFLINE=1
else
    OFFLINE=0
fi

# ---------- 解包 claude-code 更新包（失败静默回退 ISO 内置版） ----------
if [[ $OFFLINE -eq 0 && -f "$UPDATE_PKG" ]]; then
    sudo mkdir -p "$RUNTIME_CLAUDE" 2>/dev/null || true
    if sudo tar -xzf "$UPDATE_PKG" -C "$RUNTIME_CLAUDE" 2>/dev/null \
       && [[ -x "$RUNTIME_CLAUDE/bin/claude" ]]; then
        export PATH="$RUNTIME_CLAUDE/bin:$PATH"
        echo "    已加载 U盘 内的新版 AI 助手。"
    else
        echo "    更新包不可用，使用系统内置版本。" >&2
        sudo rm -rf "$RUNTIME_CLAUDE" 2>/dev/null || true
    fi
fi

# ---------- 第2步【重构】网络引导（设计 §3） ----------
OFFLINE_NET=0
say "第2步/共5步：检查网络与 AI 网关"

# 2.0 恢复已存 WiFi 配置并轮询回连（≤30s；WiFi 关联需 5-15s，不等则五级诊断必误判）
if [[ $OFFLINE -eq 0 && -d "$CONFIG_DIR/system-connections" ]] \
   && ls "$CONFIG_DIR/system-connections"/*.nmconnection >/dev/null 2>&1; then
    echo "    正在恢复已保存的 WiFi 配置…"
    net-persist.sh restore || true
    for _ in $(seq 1 "${WELCOME_POLL_MAX:-30}"); do
        ip link show 2>/dev/null | grep -q "state UP" && break
        sleep 1
    done
fi

while true; do
    if check-network.sh; then
        echo "    网络与 AI 网关连接正常。"
        break
    else
        net_rc=$?
    fi
    # ①级失败（无已连接网卡，含有网卡未连接）→ 自动进中文向导（设计 §3 关键决策）；
    # 自动重入限两轮（向导报成功但诊断仍失败时防止无界重入，之后交还用户三选）
    if [[ $net_rc -eq 1 && ${AUTO_WIZ_ROUNDS:-0} -lt 2 ]]; then
        AUTO_WIZ_ROUNDS=$(( ${AUTO_WIZ_ROUNDS:-0} + 1 ))
        wiz_rc=0; net-wizard.sh || wiz_rc=$?
        case "$wiz_rc" in
            0)  continue ;;                    # 向导联网成功 → 重跑五级诊断确认
            10) OFFLINE_NET=1; break ;;        # 通用规则：10 一律进离线菜单
            *)  ;;                             # 130 取消 → 落到三选菜单
        esac
    fi
    # ②~⑤级失败（及 130 取消回落）：三选菜单保留，「重新配网」从 nmtui 换 net-wizard
    CHOICE=$(whiptail --title "网络检查未通过" --menu \
        "网络或 AI 网关未连通。请选择下一步：" 15 60 3 \
        "1" "重试（重新检测）" \
        "2" "重新配网（WiFi/手机共享/网线）" \
        "3" "进入离线模式（本地工具可用）" \
        3>&1 1>&2 2>&3) || { OFFLINE_NET=1; break; }
    case "$CHOICE" in
        1) continue ;;
        2) wiz_rc=0; net-wizard.sh || wiz_rc=$?
           [[ $wiz_rc -eq 10 ]] && { OFFLINE_NET=1; break; }
           continue ;;
        3) OFFLINE_NET=1; break ;;
    esac
done

if [[ $OFFLINE_NET -eq 1 ]]; then
    exec offline-menu.sh
fi

# ---------- 第3步：凭证 ----------
say "第3步/共5步：检查 AI 服务凭证"
TOKEN=""
if [[ -f "$TOKEN_FILE" ]]; then
    TOKEN=$(tr -d '[:space:]' < "$TOKEN_FILE" || true)
fi
if [[ -z "$TOKEN" ]]; then
    whiptail --title "首次配置" --msgbox \
        "这是首次使用，需要配置 AI 服务凭证（token）。\n凭证由 tokeneff.com 服务方签发，请向服务方获取。\n将保存在 U盘 的 config/auth_token（仅本机可读）。\n注意：凭证明文存于 U盘，U盘遗失请立即作废该凭证。" \
        15 64
    while true; do
        TOKEN=$(whiptail --title "输入凭证" --inputbox \
            "请粘贴您的 AI 服务凭证（token）：" 10 60 3>&1 1>&2 2>&3) || {
            whiptail --title "无法继续" --msgbox "未配置凭证，AI 功能不可用，将进入离线模式。" 10 60
            exec offline-menu.sh
        }
        TOKEN=$(echo "$TOKEN" | tr -d '[:space:]')
        [[ -n "$TOKEN" ]] && break
        whiptail --title "凭证为空" --msgbox "凭证不能为空，请重新输入。" 8 50
    done
    mkdir -p "$CONFIG_DIR"
    umask 077
    printf '%s\n' "$TOKEN" > "$TOKEN_FILE"
    chmod 600 "$TOKEN_FILE" || true   # exFAT 不支持权限位，尽力而为
    echo "    凭证已保存到 U盘 config/auth_token。"
fi

# 显式 export 网关环境变量（不依赖 profile.d 时序 —— 设计 §2.2.1-C）
export ANTHROPIC_BASE_URL="https://tokeneff.com"
export ANTHROPIC_AUTH_TOKEN="$TOKEN"
# 清掉宿主机/旧会话残留的模型选择，钉死套餐内模型（2026-11-04 实证：
# 客户机 ANTHROPIC_MODEL=deepseek-v4-flash 残留 → 撞套餐白名单 → 402 被支付墙
# 包装成「请支付¥5」误导文案；auto 路由命中 key 白名单外模型 → 403 被误分类为
# 「sign in」。claude-sonnet-5 经 MODEL_MAP → glm-5.2，在两层白名单内。）
unset ANTHROPIC_MODEL ANTHROPIC_SMALL_FAST_MODEL ANTHROPIC_DEFAULT_MODEL
export ANTHROPIC_MODEL="claude-sonnet-5"
export ANTHROPIC_SMALL_FAST_MODEL="claude-sonnet-5"

# ---------- 带凭证模型探测（区分「模型受限」vs「欠费」vs「key 白名单」） ----------
# 用钉死的套餐内模型发一个最小请求，启动时就把问题暴露成中文提示，
# 避免客户在 Claude Code 里看到英文 402/403 误以为要付钱或重新登录。
PROBE_BODY=$(mktemp)
PROBE_CODE=$(curl -sS -o "$PROBE_BODY" -w '%{http_code}' --max-time 15 \
    -X POST "$ANTHROPIC_BASE_URL/v1/messages" \
    -H "Authorization: Bearer $ANTHROPIC_AUTH_TOKEN" \
    -H "anthropic-version: 2023-06-01" \
    -H "content-type: application/json" \
    -d '{"model":"claude-sonnet-5","max_tokens":1,"messages":[{"role":"user","content":"hi"}]}' \
    2>/dev/null || echo "000")
case "$PROBE_CODE" in
    200)
        echo "    AI 服务凭证验证通过。"
        ;;
    402)
        if grep -q '"reason"[[:space:]]*:[[:space:]]*"model_restricted"' "$PROBE_BODY" 2>/dev/null; then
            whiptail --title "模型配置需更新" --msgbox \
                "AI 服务返回：模型未授权（不是欠费）。\n\n服务方正同步套餐白名单，请稍后重试。\n若持续出现，请联系服务方刷新您的密钥。" \
                12 62
        else
            whiptail --title "额度提醒" --msgbox \
                "AI 服务返回：额度不足。\n请登录 tokeneff.com 充值，或联系服务方。" \
                10 60
        fi
        ;;
    403)
        whiptail --title "密钥权限待同步" --msgbox \
            "AI 服务返回：密钥无权访问所选模型。\n这不是登录问题，请勿重新登录。\n请联系服务方刷新密钥的模型白名单。" \
            12 62
        ;;
    401)
        whiptail --title "凭证失效" --msgbox \
            "AI 服务凭证已失效或被作废。\n请删除 U盘 config/auth_token 后重新配置，或联系服务方换发。" \
            10 60
        ;;
    *)
        echo "    （模型探测未通过：HTTP ${PROBE_CODE:-超时}；不影响进入主菜单，稍后可重试）"
        ;;
esac
rm -f "$PROBE_BODY"

# ---------- 第4步：使用说明 ----------
say "第4步/共5步：使用说明"
whiptail --title "AI 电脑维修助手" --msgbox \
"欢迎使用！请记住三件事：
1. 全程用中文对话，看不懂就问。
2. 格式化、删分区等危险操作前，一定先让您确认。
3. 本机硬盘里的重要文件，动手前先备份。
按回车进入主菜单。" 14 60

# ---------- 第5步：主菜单 ----------
say "第5步/共5步：进入主菜单"
exec main-menu.sh
