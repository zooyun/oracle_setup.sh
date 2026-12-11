#!/usr/bin/env bash
set -Eeuo pipefail

if (( EUID != 0 )); then
    exec sudo --preserve-env=SSH_CONNECTION bash "$0" "$@"
fi

fail() { printf '错误：%s\n' "$*" >&2; exit 1; }
prompt() { read -r -p "$1" "$2" </dev/tty; }
valid_port() { [[ $1 =~ ^[1-9][0-9]{0,4}$ ]] && (( 10#$1 <= 65535 )); }

install_docker() {
    if command -v docker >/dev/null; then
        docker --version
        docker compose version || fail 'Docker 已存在但 Compose 插件不可用，请先修复现有安装。'
        return
    fi
    . /etc/os-release
    [[ $ID == ubuntu ]] || fail '仅支持 Ubuntu。'
    apt-get update
    apt-get install -y ca-certificates curl
    install -m 0755 -d /etc/apt/keyrings
    curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
    chmod a+r /etc/apt/keyrings/docker.asc
    local arch
    arch=$(dpkg --print-architecture)
    printf 'deb [arch=%s signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu %s stable\n' "$arch" "$VERSION_CODENAME" > /etc/apt/sources.list.d/docker-oracle-setup.list
    apt-get update
    apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
    docker --version
    docker compose version
}

enable_password_login() {
    local account config=/etc/ssh/sshd_config.d/00-oracle-setup-password.conf effective
    prompt '要允许密码登录的普通用户名：' account
    [[ $account =~ ^[a-z_][a-z0-9_-]*\$?$ && $account != root ]] || { echo '请输入有效的普通用户名。'; return; }
    getent passwd "$account" >/dev/null || { echo '用户不存在。'; return; }
    [[ ! -e $config ]] || { echo "配置文件 $config 已存在，请先检查，未作修改。"; return; }
    if sshd -T -C user=root,host=localhost,addr=127.0.0.1 | grep -qx 'permitrootlogin yes'; then
        echo '现有配置允许 root 密码登录；请先禁用 root 密码登录，脚本未作修改。'
        return 1
    fi
    echo '先设置密码；现有密钥登录不会被关闭。请保持当前会话，并另开窗口测试。'
    passwd "$account" || { echo '密码设置失败，SSH 配置未改变。'; return; }
    install -d -m 0755 /etc/ssh/sshd_config.d
    printf '%s\n' 'PasswordAuthentication yes' > "$config"
    chmod 0644 "$config"
    if ! sshd -t || ! effective=$(sshd -T) || ! grep -qx 'passwordauthentication yes' <<< "$effective"; then
        rm -f -- "$config"
        echo 'SSH 配置无效或被其他配置覆盖，已撤销配置修改。账户密码仍已更改。'
        return 1
    fi
    if ! sshd -T -C "user=$account,host=localhost,addr=127.0.0.1" | grep -qx 'passwordauthentication yes'; then
        rm -f -- "$config"
        echo '用户的 SSH 密码认证被 Match 配置覆盖，已撤销配置修改。账户密码仍已更改。'
        return 1
    fi
    if systemctl is-active --quiet ssh.service && ! systemctl reload ssh.service; then
        rm -f -- "$config"
        systemctl reload ssh.service || true
        echo 'SSH 重载失败，已撤销配置修改。账户密码仍已更改。'
        return 1
    fi
    echo '已允许 SSH 密码认证；保持当前会话，先从新窗口测试普通用户密码登录。'
}

show_status() {
    echo 'UFW 状态：'
    ufw status numbered
    echo 'Docker 端口：'
    if command -v docker >/dev/null; then
        docker ps --format 'table {{.Names}}\t{{.Ports}}' || true
    fi
    echo 'SSH 监听：'
    ss -lntp | grep -E 'sshd|systemd.*:22' || true
}

main() {
    [[ -t 0 || -r /dev/tty ]] || fail '需要交互式终端。'
    command -v ufw >/dev/null || { apt-get update; apt-get install -y ufw; }
    while true; do
        echo '1 查看状态  2 安装 Docker 和 Compose  3 允许密码登录  0 退出'
        prompt '选择：' choice
        case "$choice" in
            1) show_status ;;
            2) echo '草稿：Docker 端口防护尚未完成，安装选项暂不可用。' ;;
            3) enable_password_login ;;
            0) return 0 ;;
            *) echo '无效选项。' ;;
        esac
    done
}

main "$@"

