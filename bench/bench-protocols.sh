#!/usr/bin/env bash
# Stands up one tunnel encapsulation at a time between two hosts, measures
# loss and throughput, then tears it down completely before moving to the
# next — so results can't be contaminated by a leftover interface or route
# from the previous method, and the host is never left in a half-built state
# if the script is interrupted.
#
# Run identically on both ends; one side must be told which is the
# initiator (opens the stateful pinhole first) via INITIATOR=1.
#
# Usage: LOCAL_IP=... REMOTE_IP=... INITIATOR=1 ./bench-protocols.sh
set -uo pipefail

LOCAL_IP="${LOCAL_IP:?set LOCAL_IP}"
REMOTE_IP="${REMOTE_IP:?set REMOTE_IP}"
INITIATOR="${INITIATOR:-0}"
METHODS="${METHODS:-gre ipip sit vxlan gre-fou}"

teardown() {
    ip link del bench0 2>/dev/null
    ip fou del port 5555 2>/dev/null
    true
}
trap teardown EXIT

setup_gre() {
    ip tunnel add bench0 mode gre local "$LOCAL_IP" remote "$REMOTE_IP" ttl 255
}
setup_ipip() {
    ip tunnel add bench0 mode ipip local "$LOCAL_IP" remote "$REMOTE_IP" ttl 255
}
setup_sit() {
    ip tunnel add bench0 mode sit local "$LOCAL_IP" remote "$REMOTE_IP" ttl 255
}
setup_vxlan() {
    ip link add bench0 type vxlan id 42 remote "$REMOTE_IP" local "$LOCAL_IP" dstport 4789
}
setup_gre_fou() {
    modprobe fou
    ip fou add port 5555 ipproto 47
    ip tunnel add bench0 mode gre local "$LOCAL_IP" remote "$REMOTE_IP" ttl 255 \
        encap fou encap-sport 5555 encap-dport 5555
}

run_one() {
    local method="$1"
    echo "=== $method ==="
    "setup_${method//-/_}" || { echo "$method: setup failed"; return; }
    ip addr add 10.99.250.1/30 dev bench0 2>/dev/null || ip addr add 10.99.250.2/30 dev bench0
    ip link set bench0 mtu 1400 up

    # The non-initiator waits briefly so the initiator's first packet opens
    # any stateful firewall pinhole before both sides start pinging.
    [ "$INITIATOR" = 1 ] && sleep 1

    peer=10.99.250.2
    [ "$INITIATOR" = 1 ] || peer=10.99.250.1

    loss=$(ping -c 10 -W 2 -q "$peer" 2>/dev/null | grep -oE '[0-9.]+% packet loss' || echo "no reply")
    echo "  loss: $loss"

    if [ "$INITIATOR" = 1 ] && command -v iperf3 &>/dev/null; then
        echo "  throughput (needs 'iperf3 -s' running on the far end's bench0):"
        iperf3 -c "$peer" -t 5 -J 2>/dev/null | \
            grep -o '"bits_per_second":[0-9.]*' | tail -1 || echo "  iperf3 failed"
    fi

    ip link del bench0 2>/dev/null
    ip fou del port 5555 2>/dev/null
    sleep 1
}

for m in $METHODS; do
    run_one "$m"
done

echo "done — no test interfaces left behind"
