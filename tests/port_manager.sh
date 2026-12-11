#!/usr/bin/env bash
# Experimental integration test candidate. NOT FOR DEPLOYMENT.
set -Eeuo pipefail
export LC_ALL=C
[[ $EUID -eq 0 ]] || { echo 'root required' >&2; exit 1; }
[[ ${1:-} =~ ^(open|close)$ && ${2:-} =~ ^(tcp|udp)$ && ${3:-} =~ ^[1-9][0-9]{0,4}$ ]] || exit 2
(( 10#$3 <= 65535 )) || exit 2
action=$1 proto=$2 port=$3
marker="oracle-setup-${proto}-${port}"
command -v ufw >/dev/null
command -v oracle-docker-guard >/dev/null
ufw status | grep -q '^Status: active$' || { echo 'UFW inactive' >&2; exit 1; }
grep -Eq '^IPV6=yes$' /etc/default/ufw || { echo 'UFW IPv6 disabled' >&2; exit 1; }
for tool in iptables ip6tables; do
    "$tool" -w -C DOCKER-USER -j ORACLE_DOCKER_GUARD || { echo 'Docker guard missing' >&2; exit 1; }
done
if [[ $action == close && $proto == tcp ]]; then
    if ! ssh_config=$(sshd -T); then
        echo 'Unable to inspect SSH configuration; refusing to close any TCP port' >&2; exit 1
    fi
    if awk '$1 == "port" {print $2}' <<< "$ssh_config" | grep -Fxq "$port"; then
        echo 'Refusing to close an SSH configuration port' >&2; exit 1
    fi
    if [[ -n ${SSH_CONNECTION:-} ]]; then
        read -r _ _ _ current_port <<< "$SSH_CONNECTION"
        [[ $port != "$current_port" ]] || { echo 'Refusing to close the current SSH port' >&2; exit 1; }
    fi
fi
exec 8>/run/oracle-port-manager.lock
flock -x 8
# Refuse to touch UFW if the guard cannot be applied.
if ! oracle-docker-guard apply; then
    echo 'Docker guard failed; UFW was not changed.' >&2
    exit 1
fi
remove_managed_ufw_rules() {
    local line number
    while :; do
        line=$(ufw status numbered | grep -F "# $marker" | tail -n 1 || true)
        [[ -n $line ]] || break
        number=$(sed -n 's/^\[ *\([0-9][0-9]*\)\].*/\1/p' <<< "$line")
        [[ -n $number ]] || { echo 'Unable to parse UFW rule number' >&2; return 1; }
        ufw --force delete "$number"
    done
}
# A pre-existing duplicate may be owned by someone else and can have a
# different priority. Refuse rather than silently delete it.
remove_managed_ufw_rules
if [[ $action == open ]]; then
    result=$(ufw insert 1 allow "$port/$proto" comment "$marker")
    if grep -qi 'skipping' <<< "$result"; then
        echo 'Existing conflicting UFW rule; review manually.' >&2
        exit 1
    fi
    if ! oracle-docker-guard add "$proto" "$port"; then
        remove_managed_ufw_rules
        ufw insert 1 deny "$port/$proto" comment "$marker" || true
        echo 'Docker guard failed; attempted to restore host denial.' >&2
        exit 1
    fi
else
    result=$(ufw insert 1 deny "$port/$proto" comment "$marker")
    if grep -qi 'skipping' <<< "$result"; then
        echo 'Existing conflicting UFW rule; review manually.' >&2
        exit 1
    fi
    oracle-docker-guard remove "$proto" "$port"
fi
printf '%s %s/%s\n' "$action" "$port" "$proto"

