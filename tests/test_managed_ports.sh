#!/usr/bin/env bash
# Disposable Ubuntu CI VM only: modifies network, UFW and Docker service.
set -Eeuo pipefail
docker pull nginx:alpine
docker pull python:3.12-alpine
install -m 0755 tests/docker_guard.sh /usr/local/sbin/oracle-docker-guard
install -m 0755 tests/port_manager.sh /usr/local/sbin/oracle-port-manager
install -d -m 0755 /run/sshd
mkdir -p /etc/systemd/system/docker.service.d
cat > /etc/systemd/system/docker.service.d/oracle-guard.conf <<'EOF'
[Unit]
After=ufw.service
[Service]
ExecStartPre=/usr/local/sbin/oracle-docker-guard apply
ExecStartPost=/usr/local/sbin/oracle-docker-guard apply
EOF
systemctl daemon-reload
ip netns add oracle-client
ip link add orcl-host type veth peer name orcl-peer
ip link set orcl-peer netns oracle-client
ip addr add 198.18.42.1/24 dev orcl-host
ip -6 addr add fd42:42::1/64 dev orcl-host nodad
ip link set orcl-host up
ip netns exec oracle-client ip link set lo up
ip netns exec oracle-client ip addr add 198.18.42.2/24 dev orcl-peer
ip netns exec oracle-client ip -6 addr add fd42:42::2/64 dev orcl-peer nodad
ip netns exec oracle-client ip link set orcl-peer up
ip netns add oracle-target
ip link add orcl-out type veth peer name orcl-dst
ip link set orcl-dst netns oracle-target
ip addr add 198.18.43.1/24 dev orcl-out
ip -6 addr add fd42:43::1/64 dev orcl-out nodad
ip link set orcl-out up
ip netns exec oracle-target ip link set lo up
ip netns exec oracle-target ip addr add 198.18.43.2/24 dev orcl-dst
ip netns exec oracle-target ip -6 addr add fd42:43::2/64 dev orcl-dst nodad
ip netns exec oracle-target ip link set orcl-dst up
ip netns exec oracle-target ip route add default via 198.18.43.1
ip netns exec oracle-target ip -6 route add default via fd42:43::1
sysctl -w net.ipv4.ip_forward=1 net.ipv6.conf.all.forwarding=1
ufw default deny incoming
ufw allow 22/tcp
ufw --force enable
docker network create --ipv6 --subnet fd89:27::/64 oracle-test
oracle-docker-guard apply
ip netns exec oracle-target python3 -m http.server --bind 198.18.43.2 18080 >/tmp/forward4.log 2>&1 &
ip netns exec oracle-target python3 -m http.server --bind fd42:43::2 18080 >/tmp/forward6.log 2>&1 &
iptables -t nat -A PREROUTING -i orcl-host -p tcp --dport 18900 -j DNAT --to-destination 198.18.43.2:18080
ip6tables -t nat -A PREROUTING -i orcl-host -p tcp --dport 18900 -j DNAT --to-destination '[fd42:43::2]:18080'
iptables -I DOCKER-USER 2 -i orcl-host -o orcl-out -j ACCEPT
ip6tables -I DOCKER-USER 2 -i orcl-host -o orcl-out -j ACCEPT
iptables -I FORWARD 2 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
ip6tables -I FORWARD 2 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
docker run -d --restart always --name oracle-guard-test --network oracle-test -p 18888:80 nginx:alpine
docker run -d --restart always --name oracle-guard-udp --network oracle-test -p 18889:80/udp python:3.12-alpine python -u -c 'import socket; s=socket.socket(socket.AF_INET6,socket.SOCK_DGRAM); s.setsockopt(socket.IPPROTO_IPV6,socket.IPV6_V6ONLY,0); s.bind(("::",80)); exec("while True:\n data,addr=s.recvfrom(100); s.sendto(data,addr)")'
probe4() { ip netns exec oracle-client curl --noproxy '*' -fsS --connect-timeout 2 --max-time 3 http://198.18.42.1:18888/ >/dev/null 2>&1; }
probe6() { ip netns exec oracle-client curl --noproxy '*' -g -fsS --connect-timeout 2 --max-time 3 'http://[fd42:42::1]:18888/' >/dev/null 2>&1; }
probeudp() { ip netns exec oracle-client /usr/bin/python3 -c 'import socket,sys; s=socket.socket(socket.AF_INET6 if ":" in sys.argv[1] else socket.AF_INET,socket.SOCK_DGRAM); s.settimeout(2); s.sendto(b"ok",(sys.argv[1],18889)); assert s.recv(10)==b"ok"' "$1" >/dev/null 2>&1; }
probe_other() {
    ip netns exec oracle-client curl --noproxy '*' -fsS --max-time 3 http://198.18.42.1:18900/ >/dev/null
    ip netns exec oracle-client curl --noproxy '*' -g -fsS --max-time 3 'http://[fd42:42::1]:18900/' >/dev/null
}
for n in $(seq 1 20); do
    if probe_other; then break; fi
    sleep 1
done
probe_other
if probe4 || probe6 || probeudp 198.18.42.1 || probeudp fd42:42::1; then echo 'FAIL: unlisted port reachable' >&2; exit 1; fi
iptables -nvxL ORACLE_DOCKER_GUARD
ip6tables -nvxL ORACLE_DOCKER_GUARD
oracle-port-manager open tcp 18888
oracle-port-manager open udp 18889
for n in $(seq 1 20); do
    if probe4 && probe6 && probeudp 198.18.42.1 && probeudp fd42:42::1; then break; fi
    sleep 1
done
probe4 && probe6 && probeudp 198.18.42.1 && probeudp fd42:42::1
ufw reload
probe4 && probe6 && probeudp 198.18.42.1 && probeudp fd42:42::1
# Simulate missing volatile firewall chains before the service starts.
for family in iptables ip6tables; do
    "$family" -D FORWARD -j ORACLE_DOCKER_GUARD
    "$family" -D DOCKER-USER -j ORACLE_DOCKER_GUARD
    "$family" -F ORACLE_DOCKER_GUARD
    "$family" -X ORACLE_DOCKER_GUARD
done
systemctl restart docker
for n in $(seq 1 30); do
    if probe4 && probe6 && probeudp 198.18.42.1 && probeudp fd42:42::1; then break; fi
    sleep 1
done
probe4 && probe6 && probeudp 198.18.42.1 && probeudp fd42:42::1
oracle-port-manager close tcp 18888
oracle-port-manager close udp 18889
if probe4 || probe6 || probeudp 198.18.42.1 || probeudp fd42:42::1; then echo 'FAIL: removed port reachable' >&2; exit 1; fi
probe_other
echo 'IPv4/IPv6 TCP/UDP guard, removal, and Docker service restart passed.'

