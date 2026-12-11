#!/usr/bin/env bash
# Run only after rebooting the isolated Ubuntu test VM.
set -Eeuo pipefail
for n in $(seq 1 90); do
    systemctl is-active --quiet docker && break
    sleep 5
done
if ! systemctl is-active --quiet docker; then
    systemctl status docker --no-pager || true
    journalctl -u docker --no-pager -n 100 || true
    exit 1
fi
systemctl is-enabled --quiet ufw
ip netns add reboot-client
ip link add reboot-host type veth peer name reboot-peer
ip link set reboot-peer netns reboot-client
ip addr add 198.18.42.1/24 dev reboot-host
ip -6 addr add fd42:42::1/64 dev reboot-host nodad
ip link set reboot-host up
ip netns exec reboot-client ip link set lo up
ip netns exec reboot-client ip addr add 198.18.42.2/24 dev reboot-peer
ip netns exec reboot-client ip -6 addr add fd42:42::2/64 dev reboot-peer nodad
ip netns exec reboot-client ip link set reboot-peer up
probe4() { ip netns exec reboot-client curl --noproxy '*' -fsS --connect-timeout 2 --max-time 3 http://198.18.42.1:18888/ >/dev/null 2>&1; }
probe6() { ip netns exec reboot-client curl --noproxy '*' -g -fsS --connect-timeout 2 --max-time 3 'http://[fd42:42::1]:18888/' >/dev/null 2>&1; }
probeudp() { ip netns exec reboot-client /usr/bin/python3 -c 'import socket,sys; s=socket.socket(socket.AF_INET6 if ":" in sys.argv[1] else socket.AF_INET,socket.SOCK_DGRAM); s.settimeout(2); s.sendto(b"ok",(sys.argv[1],18889)); assert s.recv(10)==b"ok"' "$1" >/dev/null 2>&1; }
for n in $(seq 1 60); do
    if probe4 && probe6 && probeudp 198.18.42.1 && probeudp fd42:42::1; then break; fi
    sleep 2
done
probe4 && probe6 && probeudp 198.18.42.1 && probeudp fd42:42::1
oracle-docker-guard remove tcp 18888
oracle-docker-guard remove udp 18889
ufw delete allow 18888/tcp
ufw delete allow 18889/udp
if probe4 || probe6 || probeudp 198.18.42.1 || probeudp fd42:42::1; then
    echo 'FAIL: a removed port is reachable after reboot' >&2
    exit 1
fi
echo 'IPv4/IPv6 TCP/UDP policy survived an actual Ubuntu reboot.'

