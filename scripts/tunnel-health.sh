#!/usr/bin/env bash
# Probes both tunnel paths and moves the service route to whichever one is
# healthy. Both encapsulations are stateless — the interface stays UP even
# when the far end is gone, so nothing withdraws the route on its own.
# This is the thing that makes withdrawal actually happen.
set -uo pipefail
source /etc/tunnel.conf

STATE_DIR=/var/lib/tunnel-failover
mkdir -p "$STATE_DIR"
GRE_FAILS_FILE="$STATE_DIR/gre_fails"
IPIP_FAILS_FILE="$STATE_DIR/ipip_fails"
ACTIVE_FILE="$STATE_DIR/active"

gre_remote() { [ "$ROLE" = a ] && echo "${GRE_NET%.*/*}.2" || echo "${GRE_NET%.*/*}.1"; }
ipip_remote() { [ "$ROLE" = a ] && echo "${IPIP_NET%.*/*}.2" || echo "${IPIP_NET%.*/*}.1"; }
svc_remote() { [ "$ROLE" = a ] && echo "${SVC_NET%.*/*}.2" || echo "${SVC_NET%.*/*}.1"; }

probe() {
    ping -c 2 -W 2 -I "$1" "$2" &>/dev/null
}

read_count() { [ -f "$1" ] && cat "$1" || echo 0; }

gre_ok=0
ipip_ok=0
probe "$GRE_IFACE" "$(gre_remote)" && gre_ok=1
probe "$IPIP_IFACE" "$(ipip_remote)" && ipip_ok=1

gre_fails=$(read_count "$GRE_FAILS_FILE")
ipip_fails=$(read_count "$IPIP_FAILS_FILE")

if [ "$gre_ok" = 1 ]; then gre_fails=0; else gre_fails=$((gre_fails + 1)); fi
if [ "$ipip_ok" = 1 ]; then ipip_fails=0; else ipip_fails=$((ipip_fails + 1)); fi
echo "$gre_fails" > "$GRE_FAILS_FILE"
echo "$ipip_fails" > "$IPIP_FAILS_FILE"

gre_healthy=$([ "$gre_fails" -lt "$PROBE_FAIL_THRESHOLD" ] && echo 1 || echo 0)
ipip_healthy=$([ "$ipip_fails" -lt "$PROBE_FAIL_THRESHOLD" ] && echo 1 || echo 0)

current=$(cat "$ACTIVE_FILE" 2>/dev/null || echo none)
desired=none

# GRE preferred when healthy (marginally lower overhead); IPIP as fallback.
if [ "$gre_healthy" = 1 ]; then
    desired=gre
elif [ "$ipip_healthy" = 1 ]; then
    desired=ipip
fi

if [ "$desired" != "$current" ]; then
    ip route del "$(svc_remote)/32" dev tun-svc 2>/dev/null
    case "$desired" in
        gre)  ip route replace "$(svc_remote)/32" dev "$GRE_IFACE" ;;
        ipip) ip route replace "$(svc_remote)/32" dev "$IPIP_IFACE" ;;
        none) : ;;
    esac
    logger -t tunnel-health "route change: $current -> $desired (gre_fails=$gre_fails ipip_fails=$ipip_fails)"
    echo "$desired" > "$ACTIVE_FILE"
fi

if [ "$desired" = none ]; then
    logger -t tunnel-health "BOTH tunnels down (gre_fails=$gre_fails ipip_fails=$ipip_fails)"
fi
