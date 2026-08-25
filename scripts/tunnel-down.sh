#!/usr/bin/env bash
# Reverses tunnel-up.sh. Safe to run even if some pieces were never created.
set -uo pipefail
source /etc/tunnel.conf

for iface in "$GRE_IFACE" "$IPIP_IFACE"; do
    iptables -t mangle -D FORWARD -o "$iface" -p tcp --tcp-flags SYN,RST SYN \
        -j TCPMSS --clamp-mss-to-pmtu 2>/dev/null
done

for iface in "$GRE_IFACE" "$IPIP_IFACE" "$SVC_IFACE"; do
    ip link set "$iface" down 2>/dev/null
    ip link del "$iface" 2>/dev/null
done

echo "tunnels removed"
