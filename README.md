# DebianDesktop
 Debian Desktop Manager（XFCE 专用版）
 ```
 bash <(curl -fsSL https://raw.githubusercontent.com/vipsxin/DebianDesktop/main/install.sh)
 ```
 ============
     Debian Desktop Manager
============

 1. 安装 XFCE + XRDP + Chromium
 2. 修改桌面用户密码
 3. 查看桌面及 XRDP 状态
 4. 重启远程桌面服务
 5. 安装 2GB Swap
 6. 卸载桌面环境

 0. 退出

=============
如果提示找不到 curl，先执行 apt-get update && apt-get install -y curl ca-certificates。菜单标题应显示 V1.3；如果仍是旧版本，稍等几分钟再运行（GitHub 可能有缓存）。

三、菜单功能

| 选项 | 功能 | 说明 |
| 1 | 安装 XFCE + XRDP + Chromium | 首次部署使用 |
| 2 | 修改桌面用户密码 | 修改远程桌面登录密码 |
| 3 | 查看状态与连接方法 | 检查服务、端口、内存、磁盘，并显示隧道命令 |
| 4 | 修复并重启远程桌面服务 | 重新限制为仅本机访问；会结束正在运行的桌面会话 |
| 5 | 安装 2GB Swap | 已有 Swap 时不做更改 |
| 6 | 卸载桌面环境 | 保留桌面用户和 Swap |
| 0 | 退出 |  |

四、首次安装

1. 在菜单中输入 1，再输入 y 确认安装。
2. 输入桌面用户名，直接回车则使用 desktop。用户名用小写字母开头，不能是 root 或系统账户。
3. 输入两次密码。输入时屏幕不显示字符，属于正常现象。
4. 询问是否安装 2GB Swap 时，直接回车表示安装（系统已有 Swap 时不会询问）。
5. 等待软件下载和安装完成，期间不要关闭 SSH 窗口。
6. 看到“XRDP 仅监听 127.0.0.1:3389”和“XFCE 桌面安装完成”即成功。

五、连接远程桌面

第 1 步：建立 SSH 隧道

在自己的电脑上打开终端（Windows 用 PowerShell），执行：

ssh -N -p 22 -L 13389:127.0.0.1:3389 root@服务器IP

- 把 服务器IP 换成实际地址，22 换成实际 SSH 端口。NAT VPS 要用服务商提供的外部端口。
- 这里输入的是 SSH 账户（如 root）的密码或密钥，不是桌面用户密码。
- 登录后窗口没有任何输出是正常的。使用桌面期间保持窗口打开。

第 2 步：打开远程桌面客户端

| 电脑系统 | 客户端 | 连接地址 |
| Windows | 远程桌面连接（按 Win+R，输入 mstsc） | 127.0.0.1:13389 |
| macOS | Windows App（原 Microsoft Remote Desktop） | 127.0.0.1:13389 |
| Linux | Remmina（协议选 RDP） | 127.0.0.1:13389 |

第 3 步：登录桌面

出现证书提示时选择继续（XRDP 默认使用自签名证书，请确认地址是 127.0.0.1）。在 XRDP 登录界面中，Session 选 Xorg，填写桌面用户名和密码。

六、日常使用

- 浏览器： 在应用菜单中打开 Chromium。
- 暂时离开： 直接关闭远程桌面窗口，程序通常会继续运行，重新连接即可恢复。
- 彻底退出： 在 XFCE 菜单中选择“注销”（Log Out），可以释放内存。
- 系统更新： 定期以 root 执行 apt-get update && apt-get upgrade。
- 声音： 脚本没有配置远程声音。

中文输入法（可选，脚本不包含）

以 root 执行：

apt-get update && apt-get install -y fcitx5 fcitx5-chinese-addons im-config

然后在远程桌面的终端里（桌面用户身份）执行 im-config -n fcitx5，注销后重新登录，在 Fcitx5 配置工具中添加“拼音”。

七、维护与卸载

- 改密码： 菜单 2。
- 查看状态： 菜单 3，应显示“仅本机可访问”。
- 修复服务： 菜单 4，输入 y 确认，请先保存桌面里的工作。
- 卸载： 菜单 6，输入大写 YES。之后可选择清理依赖，请先看清清单再确认。
- 安装日志： /var/log/debian-desktop-manager.log
- 原配置备份： /etc/xrdp/xrdp.ini.ddm-orig 和 /etc/xrdp/sesman.ini.ddm-orig

八、常见问题

| 现象 | 处理方法 |
| 远程桌面无法连接 | 确认隧道窗口未关闭；运行菜单 3 检查状态，必要时运行菜单 4 |
| 隧道提示 administratively prohibited | 检查 /etc/ssh/sshd_config 中的 AllowTcpForwarding，改为 yes 后执行 systemctl restart ssh |
| 提示 Address already in use | 本地端口被占用，把命令和客户端中的 13389 一起换成 13390 |
| 登录后黑屏或闪退 | 查看桌面用户目录下的 .xsession-errors 和 /var/log/xrdp-sesman.log，再运行菜单 4 |
| root 无法登录远程桌面 | 脚本有意禁止，请用桌面用户登录 |
| 提示“XRDP 未能只监听本机” | 执行 journalctl -u xrdp -n 80，并检查 3389 是否被其他程序占用 |
| Swap 启用失败 | 容器类 VPS 通常不支持，可以不用 Swap 继续 |

九、安全注意事项

- 不要在防火墙或云安全组中开放 3389，SSH 隧道不需要它。
- 使用过 V1.2 的服务器请立即执行 ss -lntp | grep 3389。如果显示 *:3389 或 0.0.0.0:3389，先执行 systemctl disable --now xrdp，再用 V1.3 的菜单 4 修复。
- 桌面用户和 SSH 账户都应使用强密码，SSH 建议改用密钥登录。
