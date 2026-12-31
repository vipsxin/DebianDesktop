#!/usr/bin/env bash
# Debian Desktop Manager V1.2
# Debian 12 | XFCE | XRDP | Chromium
# RDP is restricted to localhost; connect through an SSH tunnel.

set -Eeuo pipefail

VERSION="1.2"
STATE="/etc/debian-desktop-manager"
XRDP_CONF="/etc/xrdp/xrdp.ini"
LOG="/var/log/debian-desktop-manager.log"

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'
CYAN='\033[0;36m'; NC='\033[0m'
info(){ echo -e "${GREEN}[+]${NC} $*"; }
warn(){ echo -e "${YELLOW}[!]${NC} $*"; }
error(){ echo -e "${RED}[-]${NC} $*"; }
pause(){ read -rp "按回车键返回菜单..." _; }

[[ $EUID -eq 0 ]] || { echo "请使用 root 运行"; exit 1; }
[[ -r /etc/os-release ]] || { echo "无法识别系统"; exit 1; }
. /etc/os-release
[[ "${ID:-}" == debian && "${VERSION_ID:-}" == 12 ]] || {
    echo "仅支持 Debian 12"; exit 1;
}
ARCH="$(dpkg --print-architecture)"
[[ "$ARCH" == amd64 || "$ARCH" == arm64 ]] || {
    echo "不支持的架构：$ARCH"; exit 1;
}

mkdir -p "$STATE"
exec > >(tee -a "$LOG") 2>&1

check_space() {
    local need_kb="$1" free_kb
    free_kb="$(df -Pk / | awk 'NR==2 {print $4}')"
    (( free_kb >= need_kb )) || {
        error "根分区空间不足。当前可用：$((free_kb / 1024))MB"
        return 1
    }
}

desktop_user() {
    local user home
    read -rp "桌面用户名 [desktop]：" user
    user="${user:-desktop}"
    [[ "$user" =~ ^[a-z_][a-z0-9_-]*$ ]] || {
        error "用户名格式不正确"; return 1;
    }
    if ! id "$user" &>/dev/null; then
        adduser --disabled-password --gecos "" "$user"
    fi
    info "请设置/确认桌面用户 $user 的密码"
    passwd "$user" || return 1
    home="$(getent passwd "$user" | cut -d: -f6)"
    [[ -n "$home" && -d "$home" ]] || { error "无法确定用户家目录"; return 1; }
    cat > "$home/.xsession" <<'EOF'
#!/bin/sh
exec startxfce4
EOF
    chown "$user:$user" "$home/.xsession"
    chmod 700 "$home/.xsession"
    printf '%s\n' "$user" > "$STATE/user"
}

install_swap() {
    if swapon --noheadings --show 2>/dev/null | grep -q .; then
        warn "系统已有启用的 Swap，不做更改"
        swapon --show
        return 0
    fi
    if [[ -e /swapfile ]]; then
        warn "/swapfile 已存在但未启用；为避免覆盖，不做更改"
        return 0
    fi
    check_space 2500000 || return 1
    info "创建 2GB Swap"
    if ! fallocate -l 2G /swapfile 2>/dev/null; then
        rm -f /swapfile
        dd if=/dev/zero of=/swapfile bs=1M count=2048 status=progress
    fi
    chmod 600 /swapfile
    mkswap /swapfile
    swapon /swapfile
    grep -qE '^[[:space:]]*/swapfile[[:space:]]' /etc/fstab ||
        echo '/swapfile none swap sw 0 0' >> /etc/fstab
    cat > /etc/sysctl.d/99-debian-desktop.conf <<'EOF'
vm.swappiness=10
vm.vfs_cache_pressure=100
EOF
    sysctl --system >/dev/null
    info "2GB Swap 已启用"
}

configure_xrdp() {
    [[ -f "$XRDP_CONF" ]] || { error "找不到 $XRDP_CONF"; return 1; }
    cp -a "$XRDP_CONF" "${XRDP_CONF}.backup.$(date +%Y%m%d%H%M%S)"
    python3 - "$XRDP_CONF" <<'PY'
import sys
path = sys.argv[1]
with open(path, encoding="utf-8") as f:
    lines = f.readlines()

out = []
in_globals = False
seen_globals = False
seen_port = False
seen_address = False

for line in lines:
    stripped = line.strip()
    if stripped.startswith("[") and stripped.endswith("]"):
        if in_globals:
            if not seen_port:
                out.append("port=3389\n")
            if not seen_address:
                out.append("address=127.0.0.1\n")
        in_globals = stripped.lower() == "[globals]"
        if in_globals:
            seen_globals = True
            seen_port = False
            seen_address = False
        out.append(line)
        continue

    if in_globals and "=" in stripped and not stripped.startswith(("#", ";")):
        key = stripped.split("=", 1)[0].strip().lower()
        if key == "port":
            out.append("port=3389\n")
            seen_port = True
            continue
        if key == "address":
            out.append("address=127.0.0.1\n")
            seen_address = True
            continue
    out.append(line)

if in_globals:
    if not seen_port:
        out.append("port=3389\n")
    if not seen_address:
        out.append("address=127.0.0.1\n")

if not seen_globals:
    raise SystemExit("XRDP 配置中没有 [Globals] 段，未写入修改")

with open(path, "w", encoding="utf-8") as f:
    f.writelines(out)
print("已设置 XRDP 仅监听 127.0.0.1:3389")
PY
    systemctl enable xrdp
    systemctl restart xrdp
    sleep 2
    systemctl is-active --quiet xrdp || {
        error "XRDP 未能启动；配置备份已保留"; return 1;
    }
    if ! ss -lnt 2>/dev/null | grep -Eq '127\.0\.0\.1:3389([[:space:]]|$)'; then
        error "未检测到 127.0.0.1:3389 监听。请查看：journalctl -u xrdp -n 80"
        return 1
    fi
}

install_desktop() {
    echo
    warn "将安装 XFCE、XRDP 和 Chromium；不会主动修改 SSH/Caddy/网站配置"
    read -rp "确认安装？[y/N]：" confirm
    [[ "$confirm" =~ ^[Yy]$ ]] || return 0

    check_space 4194304 || return 1
    desktop_user || return 1

    export DEBIAN_FRONTEND=noninteractive
    if ! apt-get update; then
        unset DEBIAN_FRONTEND
        error "apt-get update 失败"; return 1
    fi
    if ! apt-get install -y --no-install-recommends \
        xfce4 xfce4-terminal thunar dbus-x11 \
        xorg xorgxrdp xrdp ssl-cert chromium \
        fonts-liberation ca-certificates sudo curl wget nano htop; then
        unset DEBIAN_FRONTEND
        error "软件安装失败"; return 1
    fi
    unset DEBIAN_FRONTEND

    adduser xrdp ssl-cert
    configure_xrdp || return 1
    printf '%s\n' xfce > "$STATE/desktop"

    echo
    read -rp "是否安装 2GB Swap？[Y/n]：" swap_choice
    [[ "$swap_choice" =~ ^[Nn]$ ]] || install_swap

    info "XFCE 桌面安装完成"
    show_status
}

change_password() {
    local user
    if [[ -f "$STATE/user" ]]; then
        user="$(cat "$STATE/user")"
    else
        read -rp "桌面用户名：" user
    fi
    id "$user" &>/dev/null || { error "用户不存在"; return 1; }
    passwd "$user"
}

show_status() {
    echo
    echo "========== XRDP 服务 =========="
    systemctl status xrdp --no-pager -l || true
    echo
    echo "========== 3389 监听 =========="
    ss -lntp | grep ':3389' || echo "未发现 3389 监听"
    echo
    echo "========== 内存 =========="
    free -h
    echo
    echo "========== 磁盘 =========="
    df -h /
    echo
    echo "========== Swap =========="
    swapon --show
    echo
    echo "========== Chromium =========="
    chromium --version 2>/dev/null || echo "未安装"
    echo
    echo "桌面用户：$(cat "$STATE/user" 2>/dev/null || echo 未记录)"
    echo "桌面类型：XFCE"
    echo
    echo "========== 相关服务（只读检查） =========="
    for service in ssh sshd caddy fail2ban; do
        if systemctl list-unit-files "${service}.service" --no-legend 2>/dev/null |
            grep -q "${service}.service"; then
            printf '%-12s ' "$service"
            systemctl is-active "$service" 2>/dev/null || true
        fi
    done
}

restart_xrdp() {
    systemctl restart xrdp
    systemctl is-active --quiet xrdp && info "XRDP 已重启"
}

uninstall_desktop() {
    echo
    warn "将卸载 XFCE、XRDP、Chromium；保留桌面用户和 Swap"
    read -rp "输入 YES 确认卸载：" confirm
    [[ "$confirm" == YES ]] || return 0

    systemctl disable --now xrdp 2>/dev/null || true
    apt-get remove -y xfce4 xfce4-terminal thunar xrdp xorgxrdp chromium || {
        warn "部分软件包未能卸载，请检查 apt 输出"
    }
    rm -rf "$STATE"
    info "卸载操作完成。未自动删除用户、Swap 或共享依赖包"
}

while true; do
    clear
    echo -e "${CYAN}"
    echo "======================================"
    echo "     Debian Desktop Manager V${VERSION}"
    echo "======================================"
    echo -e "${NC}"
    echo "系统：Debian 12 | 架构：$ARCH"
    echo
    echo "  1. 安装 XFCE + XRDP + Chromium"
    echo "  2. 修改桌面用户密码"
    echo "  3. 查看桌面及 XRDP 状态"
    echo "  4. 重启远程桌面服务"
    echo "  5. 安装 2GB Swap"
    echo "  6. 卸载桌面环境"
    echo
    echo "  0. 退出"
    echo "======================================"
    read -rp "请输入选项 [0-6]：" choice

    case "$choice" in
        1) install_desktop ;;
        2) change_password ;;
        3) show_status ;;
        4) restart_xrdp ;;
        5) install_swap ;;
        6) uninstall_desktop ;;
        0) info "退出"; exit 0 ;;
        *) warn "无效选项" ;;
    esac
    pause
done
