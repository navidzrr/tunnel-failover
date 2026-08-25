#!/usr/bin/env bash
# Brings up both tunnel interfaces plus the stable service address.
# Idempotent: safe to re-run, existing interfaces are left alone.
set -euo pipefail
source /etc/tunnel.conf

gre_local() { [ "$ROLE" = a ] && echo "${GRE_NET%.*/*}.1" || echo "${GRE_NET%.*/*}.2"; }
gre_remote() { [ "$ROLE" = a ] && echo "${GRE_NET%.*/*}.2" || echo "${GRE_NET%.*/*}.1"; }
ipip_local() { [ "$ROLE" = a ] && echo "${IPIP_NET%.*/*}.1" || echo "${IPIP_NET%.*/*}.2"; }
ipip_remote() { [ "$ROLE" = a ] && echo "${IPIP_NET%.*/*}.2" || echo "${IPIP_NET%.*/*}.1"; }
svc_local() { [ "$ROLE" = a ] && echo "${SVC_NET%.*/*}.1" || echo "${SVC_NET%.*/*}.2"; }

if ! ip link show "$GRE_IFACE" &>/dev/null; then
    ip tunnel add "$GRE_IFACE" mode gre local "$LOCAL_PUBLIC_IP" remote "$REMOTE_PUBLIC_IP" ttl 255
    ip addr add "$(gre_local)/30" peer "$(gre_remote)/30" dev "$GRE_IFACE"
    ip link set "$GRE_IFACE" mtu "$GRE_MTU" up
fi

if ! ip link show "$IPIP_IFACE" &>/dev/null; then
    ip tunnel add "$IPIP_IFACE" mode ipip local "$LOCAL_PUBLIC_IP" remote "$REMOTE_PUBLIC_IP" ttl 255
    ip addr add "$(ipip_local)/30" peer "$(ipip_remote)/30" dev "$IPIP_IFACE"
    ip link set "$IPIP_IFACE" mtu "$IPIP_MTU" up
fi

if ! ip link show "$SVC_IFACE" &>/dev/null; then
    ip link add "$SVC_IFACE" type dummy
    ip addr add "$(svc_local)/32" dev "$SVC_IFACE"
    ip link set "$SVC_IFACE" up
fi

# MSS clamp on both tunnels, both directions — forwarded TCP shouldn't
# blackhole on a path that silently drops ICMP "fragmentation needed".
for iface in "$GRE_IFACE" "$IPIP_IFACE"; do
    iptables -t mangle -C FORWARD -o "$iface" -p tcp --tcp-flags SYN,RST SYN \
        -j TCPMSS --clamp-mss-to-pmtu 2>/dev/null || \
    iptables -t mangle -A FORWARD -o "$iface" -p tcp --tcp-flags SYN,RST SYN \
        -j TCPMSS --clamp-mss-to-pmtu
done

echo "tunnels up: $GRE_IFACE, $IPIP_IFACE, $SVC_IFACE"
