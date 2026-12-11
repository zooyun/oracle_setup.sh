#!/usr/bin/env bash
# Experimental: guards default Docker bridge names only. Custom bridge names,
# macvlan/ipvlan and direct routing are not yet protected. DO NOT DEPLOY.
set -Eeuo pipefail
chain=ORACLE_DOCKER_GUARD
state=/etc/oracle-setup/docker-ports
[[ ${EUID} -eq 0 ]] || { echo 'root required' >&2; exit 1; }
mkdir -p /etc/oracle-setup
touch "$state"
chmod 600 "$state"
exec 9>/run/oracle-docker-guard.lock
flock -x 9

apply_family() {
    local ipt=$1 restore=$2 rules
    "$ipt" -w -N "$chain" 2>/dev/null || true
    rules=$(mktemp)
    {
        echo '*filter'
        printf ':%s - [0:0]\n' "$chain"
        printf -- '-F %s\n' "$chain"
        printf -- '-A %s -m conntrack --ctstate RELATED,ESTABLISHED -j RETURN\n' "$chain"
        while read -r proto port; do
            [[ $proto =~ ^(tcp|udp)$ && $port =~ ^[1-9][0-9]{0,4}$ ]] || continue
            (( 10#$port <= 65535 )) || continue
            printf -- '-A %s -p %s -m conntrack --ctstate DNAT --ctorigdstport %s -j RETURN\n' "$chain" "$proto" "$port"
        done < "$state"
        printf -- '-A %s -o docker0 -m conntrack --ctstate DNAT -j DROP\n' "$chain"
        printf -- '-A %s -o br-+ -m conntrack --ctstate DNAT -j DROP\n' "$chain"
        printf -- '-A %s -j RETURN\n' "$chain"
        echo COMMIT
    } > "$rules"
    "$restore" -w --noflush < "$rules"
    rm -f "$rules"
    "$ipt" -w -N DOCKER-USER 2>/dev/null || true
    "$ipt" -w -C DOCKER-USER -j "$chain" 2>/dev/null || "$ipt" -w -I DOCKER-USER 1 -j "$chain"
    "$ipt" -w -C FORWARD -j "$chain" 2>/dev/null || "$ipt" -w -I FORWARD 1 -j "$chain"
}

case ${1:-} in
    apply) ;;
    add|remove)
        [[ ${2:-} =~ ^(tcp|udp)$ && ${3:-} =~ ^[1-9][0-9]{0,4}$ ]] || exit 2
        (( 10#$3 <= 65535 )) || exit 2
        tmp=$(mktemp)
        awk -v p="$2" -v n="$3" '!($1 == p && $2 == n)' "$state" > "$tmp"
        if [[ $1 == add ]]; then printf '%s %s\n' "$2" "$3" >> "$tmp"; fi
        cat "$tmp" > "$state"
        rm -f "$tmp"
        ;;
    *) echo 'usage: docker_guard.sh apply|add tcp|udp PORT|remove tcp|udp PORT' >&2; exit 2 ;;
esac
apply_family iptables iptables-restore
apply_family ip6tables ip6tables-restore

