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

say()  { printf '\n==> %s\n' "$1"; }
ok()   { printf '[OK] %s\n' "$1"; }
die()  { printf '[失败] %s\n' "$1"; exit 1; }

[ "$(id -u)" = 0 ] && die '请用普通用户运行（需要 sudo 时脚本会自己提权）。'
command -v curl >/dev/null || die '缺少 curl，请先: sudo apt update && sudo apt install -y curl'
command -v sudo >/dev/null || die '缺少 sudo。'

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
    printf '\n是否现在配置 tokeneff 网关密钥？(y/N) '
    read -r ans
    [ "$ans" = y ] || { printf '跳过网关配置。之后可手工 export ANTHROPIC_BASE_URL / ANTHROPIC_AUTH_TOKEN。\n'; exit 0; }
    printf '粘贴你的 tokeneff 密钥: '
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
printf '新开一个终端（或执行 source ~/.bashrc），然后运行:\n  claude\n'
