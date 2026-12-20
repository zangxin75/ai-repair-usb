#!/bin/sh
# install-claude-mac.sh 版本: 0.1  (Mac 装机后一键安装 Claude Code · tokeneff 网关)
# 创建日期: 2026-10-17 / 版本 0.1 / 状态: 实验脚本 / 作者: Claude Code + kt
#
# 用法: sh install-claude-mac.sh [tokeneff密钥]
#   密钥也可省略，脚本会提示输入；留空则只装软件不写网关配置。
set -e

NODE_VER=v26.13.0
NODE_TAR=node-v26.13.0-linux-x64.tar.xz
TUNA=https://mirrors.tuna.tsinghua.edu.cn/nodejs-release
NPM_MIRROR=https://registry.npmmirror.com

# >>> UI-BLOCK-SH v1 >>>
# 宿主端 UI 适配层（跨脚本逐字节一致，smoke 断言；改块必同步所有宿主脚本）
# 兼容：bash 3.2+ / POSIX sh（禁关联数组、禁 $'…'）
if [ -z "${AI_REPAIR_LANG:-}" ]; then
  case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in
    *[Uu][Tt][Ff]*8*) AI_REPAIR_LANG=zh ;;
    *) if ls /lib/ld-musl-* >/dev/null 2>&1; then
         AI_REPAIR_LANG=zh    # musl 无 locale 命令，终端恒 UTF-8
       elif locale -a 2>/dev/null | grep -qiE '^C\.UTF-?8$'; then
         LC_ALL=C.UTF-8; export LC_ALL; AI_REPAIR_LANG=zh
       elif locale -a 2>/dev/null | grep -qiE '^UTF-8$'; then
         LC_ALL=UTF-8; export LC_ALL; AI_REPAIR_LANG=zh    # macOS/BSD 裸名
       else AI_REPAIR_LANG=en; fi ;;
  esac
fi
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ] && [ "$(tput colors 2>/dev/null || echo 0)" -ge 8 ] 2>/dev/null; then
  C_RED="$(printf '\033[31m')"; C_GREEN="$(printf '\033[32m')"
  C_YELLOW="$(printf '\033[33m')"; C_CYAN="$(printf '\033[36m')"; C_OFF="$(printf '\033[0m')"
else
  C_RED=''; C_GREEN=''; C_YELLOW=''; C_CYAN=''; C_OFF=''
fi
step() { printf '\n%s==> %s%s\n' "$C_CYAN" "$1" "$C_OFF"; }
ok()   { printf '    %s[OK] %s%s\n' "$C_GREEN" "$1" "$C_OFF"; }
warn() { printf '    %s[%s] %s%s\n' "$C_YELLOW" "$(msg lbl_warn)" "$1" "$C_OFF"; }
fail() { printf '\n%s[%s] %s%s\n' "$C_RED" "$(msg lbl_fail)" "$1" "$C_OFF"; }
msg() { if [ "$AI_REPAIR_LANG" = en ]; then _msg_en "$1"; else _msg_zh "$1"; fi; }
# <<< UI-BLOCK-SH <<<
# >>> 消息表 >>>
# 契约同 repair-on-linux.sh
_msg_zh() { case "$1" in
  lbl_warn) printf '%s' '警告' ;;
  lbl_fail) printf '%s' '失败' ;;
  err_not_root) printf '%s' '请用普通用户运行（需要 sudo 时脚本会自己提权）。' ;;
  err_no_curl) printf '%s' '缺少 curl，请先安装（Debian/Ubuntu: sudo apt install -y curl）。' ;;
  err_no_sudo) printf '%s' '缺少 sudo。' ;;
  ask_gateway) printf '%s' '是否现在配置 tokeneff 网关密钥？(y/N) ' ;;
  tip_skip_gw) printf '%s' '跳过网关配置。之后可手工 export ANTHROPIC_BASE_URL / ANTHROPIC_AUTH_TOKEN。' ;;
  ask_token) printf '%s' '粘贴你的 tokeneff 密钥: ' ;;
  tip_done1) printf '%s' '新开一个终端（或执行 source ~/.bashrc），然后运行:' ;;
  *) printf '%s' "$1" ;;
esac; }
_msg_en() { case "$1" in
  lbl_warn) printf '%s' 'WARN' ;;
  lbl_fail) printf '%s' 'FAIL' ;;
  err_not_root) printf '%s' 'Run as a normal user (the script sudo itself when needed).' ;;
  err_no_curl) printf '%s' 'curl missing; install it first.' ;;
  err_no_sudo) printf '%s' 'sudo missing.' ;;
  ask_gateway) printf '%s' 'Configure the tokeneff gateway key now? (y/N) ' ;;
  tip_skip_gw) printf '%s' 'Skipped. You can export ANTHROPIC_BASE_URL / ANTHROPIC_AUTH_TOKEN later.' ;;
  ask_token) printf '%s' 'Paste your tokeneff key: ' ;;
  tip_done1) printf '%s' 'Open a new terminal (or source ~/.bashrc), then run:' ;;
  *) printf '%s' "$1" ;;
esac; }
# <<< 消息表 <<<
say()  { step "$@"; }
die()  { printf '%s[%s] %s%s\n' "$C_RED" "$(msg lbl_fail)" "$1" "$C_OFF"; exit 1; }

[ "$(id -u)" = 0 ] && die "$(msg err_not_root)"
command -v curl >/dev/null || die "$(msg err_no_curl)"
command -v sudo >/dev/null || die "$(msg err_no_sudo)"

TOKEN="$1"

# ---------------- 1. Node.js（已装且版本够新则跳过） ----------------
say '检查 Node.js ...'
if command -v node >/dev/null 2>&1 && [ "$(node -v | cut -c2-3)" -ge 18 ]; then
    ok "已装 $(node -v)，跳过"
else
    say "下载并安装 Node.js $NODE_VER（清华镜像）..."
    cd /tmp
    curl -fLO "$TUNA/$NODE_VER/$NODE_TAR"
    sudo tar -xJf "$NODE_TAR" -C /usr/local --strip-components=1
    rm -f "$NODE_TAR"
    ok "Node $(node -v) 安装完成"
fi

# ---------------- 2. Claude Code（npmmirror 镜像） ----------------
say '安装 Claude Code ...'
if command -v claude >/dev/null 2>&1; then
    ok "已装 $(claude --version 2>/dev/null || echo claude)，跳过"
else
    sudo npm install -g @anthropic-ai/claude-code --registry="$NPM_MIRROR"
    ok "Claude Code $(claude --version 2>/dev/null) 安装完成"
fi

# ---------------- 3. tokeneff 网关配置（写入 ~/.bashrc） ----------------
if [ -z "$TOKEN" ]; then
    printf '\n%s' "$(msg ask_gateway)"
    read -r ans
    [ "$ans" = y ] || { printf '%s\n' "$(msg tip_skip_gw)"; exit 0; }
    printf '%s' "$(msg ask_token)"
    read -r TOKEN
fi

grep -q 'ANTHROPIC_BASE_URL' "$HOME/.bashrc" 2>/dev/null || {
    printf '\n# tokeneff 网关（Claude Code）\nexport ANTHROPIC_BASE_URL=https://tokeneff.com\nexport ANTHROPIC_AUTH_TOKEN=%s\n' "$TOKEN" >> "$HOME/.bashrc"
    ok '网关配置已写入 ~/.bashrc'
}

# ---------------- 4. 连通性探针（HTTP 4xx 算通过：可达需鉴权） ----------------
say '网关连通性探测 ...'
code=$(curl -s -o /dev/null -w '%{http_code}' -X POST https://tokeneff.com/v1/messages --max-time 15 || echo 000)
case "$code" in
    4*) ok "网关可达（HTTP $code，需鉴权=正常）";;
    *)  printf '[警告] 网关返回 HTTP %s（5xx/超时才需要处理，可稍后重试）\n' "$code";;
esac

printf '\n================ 完成 ================\n'
printf '%s\n  claude\n' "$(msg tip_done1)"
