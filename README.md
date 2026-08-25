# tunnel-failover

A site-to-site tunnel between two Linux hosts that stays up even when one
encapsulation protocol stops passing traffic — because on some network
paths, that happens, unpredictably, for minutes to hours at a time,
independent of anything wrong with either host.

```
HOST A                                              HOST B
  ├── gre1   (IP proto 47)  ◄──────────────────►      ├── gre1
  ├── ipip1  (IP proto 4)   ◄──────────────────►      ├── ipip1
  └── tun-svc (dummy, stable service IP)               └── tun-svc
         ▲
         route flips here, automatically, every 30s
```

Services bind to `tun-svc`'s address, never to a tunnel interface directly.
A health timer probes both paths and repoints the route to whichever one
is currently healthy — so a failover is one route replacement, invisible
to anything running on top.

## Why two tunnels instead of one better one

The instinct is to find the "right" protocol and stop. That doesn't hold
up under measurement on a path with content- and protocol-sensitive
filtering. A systematic sweep — [`bench/bench-protocols.sh`](bench/bench-protocols.sh) —
brought up each encapsulation in turn, measured it, and tore it down
completely before the next, so no leftover state could contaminate the
next result:

| Method | Protocol | Loss | Throughput |
|---|---|---|---|
| GRE | IP proto 47 | 0% | ~320 Mbit/s both directions |
| IPIP | IP proto 4 | 0% | ~320 Mbit/s both directions |
| SIT/6to4 | IP proto 41 | 26–31% | ~1 Mbit/s down, ~195 Mbit/s up |
| VXLAN | UDP/4789 | 100% | — |
| GRE-over-FOU | UDP, any port | 100% | — |

GRE and IPIP were statistically tied when healthy — take GRE unless you
specifically need IPv4-only unicast, since GRE also carries IPv6,
multicast, and tunnel keys.

**The finding that mattered more than the ranking:** re-running the exact
same GRE test against the exact same path, an hour apart, went from 100%
loss to 0% loss and back to 100% loss — each result confirmed with a
packet capture on both ends, not inferred from a ping summary. Two
protocols that are filtered independently and fail at different times
beats one "best" protocol, because the thing you actually need is for at
least one path to be up at any given moment, and a single tunnel — however
well chosen — can't give you that.

## The gotcha that ruins most UDP-encapsulated tunnels

Wrapping GRE in FOU (GRE-over-UDP, for paths that drop raw protocol 47) is
a well-known technique, but two failure modes show up before you get to
"does it work":

1. **Symmetric source/destination ports get dropped as a heuristic.**
   Most tunnel setups default `encap-sport == encap-dport`, matching what
   WireGuard, IPsec, and most VPNs do by default — which makes it exactly
   the pattern some paths filter for. Fixed with asymmetric ports, mirrored
   consistently so the flow is still one 5-tuple.
2. **Content, not port, gets inspected.** Identical 5-tuple, identical
   packet size — a payload starting with a GRE header (`00 00 08 00...`)
   was dropped every time; the identical bytes with the first 4 replaced
   by random data passed 5/5. That's content-based filtering, not a port
   rule, and no amount of port juggling fixes it. (If this is your
   situation, the actual fix is an obfuscated transport — WireGuard with a
   randomized handshake variant, or a protocol like Hysteria2 that treats
   looking-like-nothing as a design goal — not another flavor of GRE.)

## Files

- **`scripts/tunnel-up.sh`** / **`tunnel-down.sh`** — idempotent bring-up
  and full teardown of both tunnels plus the service dummy interface, with
  MSS clamping applied so forwarded TCP doesn't blackhole on a path that
  silently drops "fragmentation needed" ICMP messages.
- **`scripts/tunnel-health.sh`** — probes both tunnel peers, tracks
  consecutive failures per path, and only fails over after
  `PROBE_FAIL_THRESHOLD` consecutive misses — a single dropped ping
  shouldn't flap the route.
- **`systemd/`** — `tunnel.service` (bring-up, reboot-persistent) plus a
  `tunnel-health.timer` running the probe every 30s.
- **`bench/bench-protocols.sh`** — the comparison harness above. Run the
  same script on both hosts, one with `INITIATOR=1`, to cycle through
  methods with guaranteed cleanup between each.
- **`tunnel.conf.example`** — the only file that differs per host; copy to
  `/etc/tunnel.conf` on each side.

## Why GRE/IPIP stay stateless, and why that needs a watchdog

Neither GRE nor IPIP has a handshake — the interface reports `UP` whether
or not the far end exists, and a dead peer never triggers anything on its
own. That's exactly why `tunnel-health.sh` exists: without an active probe
loop, a dead path fails *silently*, with the interface still claiming to
be fine and traffic just disappearing into it.

## Deploy

```bash
# On both hosts:
cp tunnel.conf.example /etc/tunnel.conf   # fill in ROLE, IPs — mirror image on the two sides
install -m 755 scripts/*.sh /usr/local/sbin/
cp systemd/* /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now tunnel.service tunnel-health.timer
```

Check current state:

```bash
cat /var/lib/tunnel-failover/active
journalctl -t tunnel-health -n 20
```
