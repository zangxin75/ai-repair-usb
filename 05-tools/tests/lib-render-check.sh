#!/usr/bin/env bash
# lib-render-check.sh <script>：两表全部键无参渲染，
# stderr 非空 / 渲染宽 >76 显示列（CJK 计 2）即败。
# 注意：仅由带 GNU grep 守卫的冒烟调用；单独直跑请先确认 GNU grep（ugrep 会使键抽取静默失配）
set -u
f="$1"; d="$(mktemp -d)"; trap 'rm -rf "$d"' EXIT
tmp="$d/blk"; run="$d/run"
sed -n '/>>> UI-BLOCK-SH v1 >>>/,/<<< UI-BLOCK-SH <<</p' "$f" > "$tmp"
sed -n '/# >>> 消息表 >>>/,/# <<< 消息表 <<</p' "$f" >> "$tmp"
keys="$(awk '/^_msg_zh/{f=1;next}/^_msg_en/{f=0}f' "$tmp" | grep -oE '^[[:space:]]+[a-z_0-9]+\)' | tr -d ' )' | sort -u)"
[ -n "$keys" ] || { echo "  ✗ 未抽到任何消息键"; exit 1; }
err=0
for L in zh en; do
  for k in $keys; do
    printf 'AI_REPAIR_LANG=%s\n. "%s"\nprintf "$(msg "%s")"\n' "$L" "$tmp" "$k" > "$run"
    out="$(bash "$run" 2>"$d/err")"
    [ -s "$d/err" ] && { echo "  ✗ 渲染告警 [$L/$k]: $(cat "$d/err")"; err=1; }
    maxw=0
    while IFS= read -r line; do
      b=$(printf '%s' "$line" | wc -c); c=$(printf '%s' "$line" | LC_ALL=C.UTF-8 wc -m)
      w=$(( c + (b - c) / 2 )); [ "$w" -gt "$maxw" ] && maxw=$w
    done <<EOF2
$out
EOF2
    [ "$maxw" -gt 76 ] && { echo "  ✗ 渲染超宽 [$L/$k]: ${maxw} 显示列"; err=1; }
  done
done
exit $err
