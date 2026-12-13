#!/bin/sh
# ts_ipv6_guard.sh —— 旁路由上 tailscaled 的 IPv6 直连自愈看门狗
#
# 用途：让 tailscaled 在「运营商 IPv6 前缀变化 / 路由器重启 / RA 掉线」之后
#       自动恢复 IPv6 直连，回落 DERP 时自动拉回。
#
# 部署：
#   cp ts_ipv6_guard.sh /usr/bin/ts_ipv6_guard.sh && chmod 755 /usr/bin/ts_ipv6_guard.sh
#   crontab -e  →  */5 * * * * /usr/bin/ts_ipv6_guard.sh #tailscale-ipv6-guard
#
# 设计要点（都是踩过的坑）：
#   1. 网关地址**从路由表动态取**，不硬编码 —— 换路由器/换网段就失效
#   2. restart 有节流（默认 30 分钟内最多 1 次）—— 避免网络真不通时每 5 分钟折腾一次
#   3. 只做「恢复」，不做「改动配置」—— 配置错误不在这里修
#   4. 全程只写日志，不改用户可见状态

IFACE="${IFACE:-br-lan}"
LOG="${LOG:-/root/ts_ipv6_guard.log}"
GWSTATE="${GWSTATE:-/etc/tailscale-v6gw.state}"
THROTTLE_SEC="${THROTTLE_SEC:-1800}"
THROTTLE_FILE="${THROTTLE_FILE:-/tmp/ts_guard_last_restart}"

stamp() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG"; }

# ─── 1. accept_ra 必须为 2（旁路由：接受 RA 且允许转发）──────────────
cur=$(cat "/proc/sys/net/ipv6/conf/$IFACE/accept_ra" 2>/dev/null)
if [ "$cur" != "2" ]; then
    sysctl -w "net.ipv6.conf.$IFACE.accept_ra=2" >/dev/null 2>&1
    stamp "FIX  accept_ra $cur -> 2"
fi

# ─── 2. 取上游 IPv6 网关（动态，带缓存）───────────────────────────
GW=$(ip -6 route show default proto ra 2>/dev/null | awk '/^default via/ {print $3; exit}')
[ -z "$GW" ] && GW=$(ip -6 route show default 2>/dev/null | awk '/^default via/ {print $3; exit}')
if [ -n "$GW" ]; then
    echo "$GW" > "$GWSTATE" 2>/dev/null
else
    [ -f "$GWSTATE" ] && GW=$(cat "$GWSTATE" 2>/dev/null)
fi

# ─── 3. IPv6 默认路由兜底（metric 2048，让 RA 路由优先）─────────────
if ! ip -6 route show default 2>/dev/null | grep -q "default via"; then
    if [ -n "$GW" ]; then
        ip -6 route add default via "$GW" dev "$IFACE" metric 2048 2>/dev/null \
            && stamp "FIX  added static v6 default via $GW" \
            || stamp "FAIL add v6 default via $GW"
    else
        stamp "WARN no v6 gateway known, cannot add default route"
    fi
fi

# ─── 3.5 清理旧前缀残留地址 ──────────────────────────────────────
# 运营商 PPPoE 重播会换 PD，旧前缀的 SLAAC 地址不会自己消失。系统会继续拿旧
# 地址当源地址发包，于是「有 240e 地址却出不去网」—— 2026-12-12 早上正是如此。
#
# 判据：同一接口出现多个不同的 /64 前缀时，保留 preferred_lft 最大的那个（RA
#       新发的），删掉其余。只有一个前缀时什么都不做。
#
# 注意：`ip -6 addr show` 把 valid_lft/preferred_lft 印在下一行，逐行 awk 拿
#       不到。所以先把整段压成一行，再按 "inet6 " 切成一条条记录。
clean_stale_v6() {
    tmp=$(ip -6 addr show dev "$IFACE" 2>/dev/null | tr '\n' ' ' | sed 's/inet6 /\n/g' \
        | grep 'scope global' \
        | awk '{
            addr = ""; plft = ""
            for (i = 1; i <= NF; i++) {
                if (addr == "" && $i ~ /^240e:[0-9a-f:]*\//) addr = $i
                if ($i == "preferred_lft") { plft = $(i + 1); sub(/sec.*$/, "", plft) }
            }
            if (addr != "" && plft != "") print plft " " addr
        }')
    [ -z "$tmp" ] && return 0

    n=0; best=-1; keep_pfx=""
    while read -r lft a; do
        [ -z "$a" ] && continue
        n=$((n + 1))
        pfx=$(echo "$a" | cut -d/ -f1 | cut -d: -f1-4)
        if [ "$lft" -gt "$best" ] 2>/dev/null; then
            best=$lft; keep_pfx=$pfx
        fi
    done <<EOFLIST
$tmp
EOFLIST

    [ "$n" -lt 2 ] && return 0
    [ -z "$keep_pfx" ] && return 0

    while read -r lft a; do
        [ -z "$a" ] && continue
        pfx=$(echo "$a" | cut -d/ -f1 | cut -d: -f1-4)
        if [ "$pfx" != "$keep_pfx" ]; then
            ip -6 addr del "$a" dev "$IFACE" 2>/dev/null \
                && stamp "FIX  removed stale v6 $a (kept prefix $keep_pfx)" \
                || stamp "FAIL remove stale v6 $a"
        fi
    done <<EOFLIST
$tmp
EOFLIST
}
clean_stale_v6

# ─── 4. 检查全局 IPv6（排除 ULA fd00::/8 与 link-local）────────────
has_global=0
if ip -6 addr show dev "$IFACE" 2>/dev/null \
    | awk '/scope global/ && $2 !~ /^fd/ {f=1} END {exit (f?0:1)}'; then
    has_global=1
else
    stamp "WARN no global v6 on $IFACE (RA not received?)"
fi

# ─── 5. 检查 tailscaled 是否公告了全局 IPv6 ────────────────────────
has_ts_v6=0
if /usr/bin/tailscale status --json 2>/dev/null | grep -qE '\[2[0-9a-f]{3}:'; then
    has_ts_v6=1
else
    stamp "WARN tailscaled announces no global v6"
fi

# ─── 6. 需要时重启（带节流）──────────────────────────────────────
# 自测：SELFTEST=1 强制模拟「有全局地址但 tailscaled 没公告」（只打日志，不真重启）
[ "${SELFTEST:-0}" = "1" ] && { has_global=1; has_ts_v6=0; }

if [ "$has_global" = "1" ] && [ "$has_ts_v6" = "0" ]; then
    last=0
    [ -f "$THROTTLE_FILE" ] && last=$(cat "$THROTTLE_FILE" 2>/dev/null)
    last=${last:-0}
    now=$(date +%s)
    if [ $((now - last)) -ge "$THROTTLE_SEC" ]; then
        stamp "ACT  restarting tailscaled (no global v6 announced)"
        echo "$now" > "$THROTTLE_FILE"
        [ "${SELFTEST:-0}" = "1" ] || /etc/init.d/tailscale restart >/dev/null 2>&1
    else
        stamp "SKIP restart throttled ($((now - last))s ago)"
    fi
fi

exit 0
