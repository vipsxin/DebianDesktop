#!/usr/bin/env bash
# Debian Desktop Manager V1.3
# Debian 12 | XFCE | XRDP | Chromium
# RDP is restricted to localhost; connect through an SSH tunnel.

set -Eeuo pipefail

# 不能命名为 VERSION：/etc/os-release 里也有 VERSION，会覆盖它
SCRIPT_VERSION="1.3"
STATE="/etc/debian-desktop-manager"
XRDP_CONF="/etc/xrdp/xrdp.ini"
SESMAN_CONF="/etc/xrdp/sesman.ini"
LOG="/var/log/debian-desktop-manager.log"
APT=(apt-get -o DPkg::Lock::Timeout=120)
PACKAGES=(
    xfce4 xfce4-terminal thunar dbus-x11
    xorg xorgxrdp xrdp ssl-cert
    chromium chromium-sandbox
    fonts-liberation fonts-noto-cjk
    ca-certificates sudo curl wget nano htop
)

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'
CYAN='\033[0;36m'; NC='\033[0m'
info(){ echo -e "${GREEN}[+]${NC} $*"; }
warn(){ echo -e "${YELLOW}[!]${NC} $*"; }
error(){ echo -e "${RED}[-]${NC} $*"; }
die(){ error "$*"; return 1; }
pause(){ read -rp "按回车键返回菜单..." _ || true; }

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
    (( free_kb >= need_kb )) ||
        die "根分区空间不足。当前可用：$((free_kb / 1024))MB"
}

# set_ini 文件 段名 键 值：只修改指定段，保留文件权限
set_ini() {
    local file="$1" section="$2" key="$3" value="$4" tmp
    tmp="$(mktemp)"
    awk -v s="[$section]" -v k="$key" -v v="$value" '
        function add() { if (in_s && !done) { print k "=" v; done = 1 } }
        /^[ \t]*\[/ {
            add()
            name = $0; gsub(/[ \t\r]/, "", name)
            in_s = (tolower(name) == tolower(s))
            if (in_s) { found = 1; done = 0 }
        }
        in_s && tolower($0) ~ ("^[ \t]*" tolower(k) "[ \t]*=") {
            add(); next
        }
        { print }
        END { add(); if (!found) exit 1 }
    ' "$file" > "$tmp" || { rm -f "$tmp"; error "$file 中没有 [$section] 段，未修改"; return 1; }
    cat "$tmp" > "$file"
    rm -f "$tmp"
}

# 3389 有监听，且全部是回环地址时才返回成功
xrdp_local_only() {
    local addrs
    addrs="$(ss -H -lnt 'sport = :3389' | awk '{print $4}')"
    [[ -n "$addrs" ]] &&
        ! grep -qvE '^(127\.0\.0\.1|\[::ffff:127\.0\.0\.1\]|\[::1\]):3389$' <<<"$addrs"
}

desktop_user() {
    local user home group uid i
    read -rp "桌面用户名 [desktop]：" user
    user="${user:-desktop}"
    [[ "$user" =~ ^[a-z_][a-z0-9_-]*$ ]] || die "用户名格式不正确"
    if id "$user" &>/dev/null; then
        uid="$(id -u "$user")"
        (( uid >= 1000 && uid < 60000 )) || die "不能使用 root 或系统账户"
    else
        adduser --disabled-password --gecos "" "$user"
    fi
    info "请设置/确认桌面用户 $user 的密码"
    for i in 1 2 3; do
        passwd "$user" && break
        (( i < 3 )) || die "密码设置失败"
        warn "请重试"
    done
    home="$(getent passwd "$user" | cut -d: -f6)"
    group="$(id -gn "$user")"
    [[ -n "$home" && -d "$home" ]] || die "无法确定用户家目录"
    if [[ -f "$home/.xsession" ]] && ! grep -qx 'exec startxfce4' "$home/.xsession"; then
        cp -a "$home/.xsession" "$home/.xsession.bak.$(date +%Y%m%d%H%M%S)"
    fi
    printf '#!/bin/sh\nexec startxfce4\n' > "$home/.xsession"
    chown "$user:$group" "$home/.xsession"
    chmod 700 "$home/.xsession"
    printf '%s\n' "$user" > "$STATE/user"
}

has_swap() { [[ -n "$(swapon --noheadings --show 2>/dev/null)" ]]; }

# 可能在 || 后被调用（此时 set -e 不生效），所以逐步检查错误
install_swap() {
    if has_swap; then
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
    if ! { fallocate -l 2G /swapfile 2>/dev/null ||
           dd if=/dev/zero of=/swapfile bs=1M count=2048 status=progress; } ||
       ! chmod 600 /swapfile || ! mkswap /swapfile || ! swapon /swapfile; then
        rm -f /swapfile
        error "无法启用 Swap（容器类 VPS 通常不支持），已清理 /swapfile"
        return 1
    fi
    grep -qE '^[[:space:]]*/swapfile[[:space:]]' /etc/fstab ||
        echo '/swapfile none swap sw 0 0' >> /etc/fstab || return 1
    printf 'vm.swappiness=10\nvm.vfs_cache_pressure=100\n' \
        > /etc/sysctl.d/99-debian-desktop.conf || return 1
    sysctl -p /etc/sysctl.d/99-debian-desktop.conf >/dev/null ||
        warn "内核参数未能应用"
    info "2GB Swap 已启用"
}

configure_xrdp() {
    local f i
    for f in "$XRDP_CONF" "$SESMAN_CONF"; do
        [[ -f "$f" ]] || die "找不到 $f"
        [[ -f "$f.ddm-orig" ]] || cp -a "$f" "$f.ddm-orig"
    done

    # XRDP 0.9.x 用 port= 指定监听地址，address= 不起作用
    set_ini "$XRDP_CONF" Globals port "tcp://127.0.0.1:3389"
    sed -i '/^address=127\.0\.0\.1$/d' "$XRDP_CONF"   # 清除 V1.2 写入的行
    set_ini "$SESMAN_CONF" Security AllowRootLogin false

    systemctl unmask xrdp.service
    systemctl enable xrdp xrdp-sesman
    systemctl restart xrdp-sesman xrdp

    for i in {1..10}; do
        if xrdp_local_only; then
            info "XRDP 仅监听 127.0.0.1:3389"
            return 0
        fi
        sleep 1
    done
    systemctl disable --now xrdp 2>/dev/null || true
    die "XRDP 未能只监听本机，已停用以免暴露公网。查看：journalctl -u xrdp -n 80"
}

connect_help() {
    local port user
    port="$(sshd -T 2>/dev/null | awk '$1=="port" && !p {p=$2} END {print p}')" || true
    user="$(cat "$STATE/user" 2>/dev/null || echo desktop)"
    echo
    echo "========== 连接方法 =========="
    echo "1. 在自己的电脑上运行（保持窗口打开）："
    echo "   ssh -N -p ${port:-22} -L 13389:127.0.0.1:3389 root@服务器IP"
    echo "   （NAT VPS 请换成服务商提供的外部 SSH 端口）"
    echo "2. 远程桌面客户端连接 127.0.0.1:13389，用户名：$user"
    if sshd -T 2>/dev/null | grep -x 'allowtcpforwarding no' >/dev/null; then
        warn "SSH 当前禁止端口转发（AllowTcpForwarding no），隧道将无法使用"
    fi
}

install_desktop() {
    local confirm swap_choice=n
    echo
    warn "将安装 XFCE、XRDP 和 Chromium；不会主动修改 SSH/Caddy/网站配置"
    read -rp "确认安装？[y/N]：" confirm
    [[ "$confirm" =~ ^[Yy]$ ]] || return 0

    check_space 4194304
    desktop_user
    has_swap || read -rp "是否安装 2GB Swap？[Y/n]：" swap_choice

    # 先建 Swap，避免小内存机器安装软件时内存不足
    if [[ ! "$swap_choice" =~ ^[Nn]$ ]]; then
        if check_space 6291456; then
            install_swap || warn "继续安装桌面（无 Swap）"
        else
            warn "空间不足以同时建立 Swap，已跳过"
        fi
    fi
    check_space 4194304

    # 首次安装时先屏蔽服务，防止按默认配置在公网启动
    [[ -x /usr/sbin/xrdp ]] || systemctl mask xrdp.service

    export DEBIAN_FRONTEND=noninteractive
    "${APT[@]}" update
    "${APT[@]}" install -y --no-install-recommends "${PACKAGES[@]}"

    adduser xrdp ssl-cert
    configure_xrdp
    printf '%s\n' xfce > "$STATE/desktop"

    info "XFCE 桌面安装完成"
    connect_help
}

change_password() {
    local user
    if [[ -f "$STATE/user" ]]; then
        user="$(cat "$STATE/user")"
    else
        read -rp "桌面用户名：" user
    fi
    id "$user" &>/dev/null || die "用户不存在"
    passwd "$user"
}

show_status() {
    echo
    echo "========== XRDP 服务 =========="
    systemctl status xrdp xrdp-sesman --no-pager -l || true
    echo
    echo "========== 3389 监听 =========="
    ss -lntp 'sport = :3389' || true
    if xrdp_local_only; then
        info "仅本机可访问"
    elif [[ -n "$(ss -H -lnt 'sport = :3389')" ]]; then
        error "警告：3389 对外开放！请执行菜单 4 修复"
    else
        warn "3389 未监听"
    fi
    echo
    echo "========== 内存 / Swap =========="
    free -h
    swapon --show
    echo
    echo "========== 磁盘 =========="
    df -h /
    echo
    echo "========== Chromium =========="
    chromium --version 2>/dev/null || echo "未安装"
    echo
    echo "桌面用户：$(cat "$STATE/user" 2>/dev/null || echo 未记录)"
    echo
    echo "========== 相关服务（只读检查） =========="
    local service
    for service in ssh caddy fail2ban; do
        if systemctl list-unit-files "${service}.service" --no-legend 2>/dev/null |
            grep "${service}.service" >/dev/null; then
            printf '%-12s ' "$service"
            systemctl is-active "$service" 2>/dev/null || true
        fi
    done
    connect_help
}

restart_xrdp() {
    local confirm
    warn "重启会结束正在运行的远程桌面会话，请先保存工作"
    read -rp "继续？[y/N]：" confirm
    [[ "$confirm" =~ ^[Yy]$ ]] || return 0
    configure_xrdp
    info "XRDP 已重启"
}

uninstall_desktop() {
    local confirm
    echo
    warn "将卸载 XFCE、XRDP、Chromium；保留桌面用户和 Swap"
    read -rp "输入 YES 确认卸载：" confirm
    [[ "$confirm" == YES ]] || return 0

    systemctl disable --now xrdp xrdp-sesman 2>/dev/null || true
    "${APT[@]}" remove -y xfce4 xfce4-terminal thunar xrdp xorgxrdp \
        chromium chromium-sandbox || die "卸载失败，状态记录已保留"
    rm -rf "$STATE"

    read -rp "清理不再需要的依赖（会先列出清单）？[y/N]：" confirm
    if [[ "$confirm" =~ ^[Yy]$ ]]; then
        "${APT[@]}" autoremove || warn "依赖清理未执行"
    fi
    info "卸载操作完成。未删除用户和 Swap"
}

# 在子 shell 中执行：操作失败时返回菜单，同时保持 set -e 生效
# （不要改成 "$@" || ...，那样函数内部的 set -e 会失效）
run_action() {
    local rc
    set +e
    ( set -e; "$@" )
    rc=$?
    set -e
    (( rc == 0 )) || error "操作未完成（退出码 $rc），请查看上方信息或 $LOG"
}

while true; do
    clear || true
    echo -e "${CYAN}"
    echo "======================================"
    echo "     Debian Desktop Manager V${SCRIPT_VERSION}"
    echo "======================================"
    echo -e "${NC}"
    echo "系统：Debian 12 | 架构：$ARCH"
    echo
    echo "  1. 安装 XFCE + XRDP + Chromium"
    echo "  2. 修改桌面用户密码"
    echo "  3. 查看状态与连接方法"
    echo "  4. 修复并重启远程桌面服务"
    echo "  5. 安装 2GB Swap"
    echo "  6. 卸载桌面环境"
    echo
    echo "  0. 退出"
    echo "======================================"
    read -rp "请输入选项 [0-6]：" choice || exit 0

    case "$choice" in
        1) run_action install_desktop ;;
        2) run_action change_password ;;
        3) run_action show_status ;;
        4) run_action restart_xrdp ;;
        5) run_action install_swap ;;
        6) run_action uninstall_desktop ;;
        0) info "退出"; exit 0 ;;
        *) warn "无效选项" ;;
    esac
    pause
done
