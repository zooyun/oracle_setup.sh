#!/usr/bin/env bash
# Run only on a disposable Ubuntu VM. This demonstrates Docker's UFW bypass.
set -Eeuo pipefail
docker pull nginx:alpine
ip netns add oracle-client
ip link add orcl-host type veth peer name orcl-peer
ip link set orcl-peer netns oracle-client
ip addr add 198.18.42.1/24 dev orcl-host
ip link set orcl-host up
ip netns exec oracle-client ip link set lo up
ip netns exec oracle-client ip addr add 198.18.42.2/24 dev orcl-peer
ip netns exec oracle-client ip link set orcl-peer up
ufw default deny incoming
ufw --force enable
docker run -d --name oracle-baseline -p 18888:80 nginx:alpine
for n in $(seq 1 15); do
    if ip netns exec oracle-client curl --noproxy '*' -fsS --connect-timeout 1 http://198.18.42.1:18888/ >/dev/null; then
        echo 'Docker published port reached despite UFW default deny.'
        exit 0
    fi
    sleep 1
done
echo 'Baseline did not reproduce the expected Docker/UFW bypass.' >&2
exit 1

