# sing-box 一键脚本（singbox_40MB）

一键安装 **VLESS-Reality + Hysteria2 + VMess-Argo**，基于 [sing-box](https://github.com/SagerNet/sing-box) 与 [cloudflared](https://github.com/cloudflare/cloudflared)。

## 特性

- 一次安装三种节点：`vless-reality`（TCP）、`hysteria2`（UDP）、`vmess-argo`（Cloudflare 隧道）
- vless 与 hy2 共用同一个端口号，默认 SNI 为 `www.maps.google.com`
- Argo 默认使用临时隧道，可随时切换为固定隧道
- vless 与 hy2 的 SNI 可一条命令更换
- 默认 IPv4 优先：出站解析域名时优先使用 IPv4，没有 IPv4 时自动回落到 IPv6
- 使用 UPX 压缩，sing-box + cloudflared 合计目标 **不超过 40MB**
- 自动检测系统与架构（amd64 / arm64 / armv7 / 386），自动创建 systemd 或 OpenRC 服务并开机自启

## 安装

```bash
PORT=12345 bash <(curl -Ls https://raw.githubusercontent.com/a69773365-hue/singbox_40MB/main/sing-box.sh)
```

把 `12345` 换成你要使用的端口，不填则随机。安装完成后会输出三条节点链接，并保存到 `/etc/sing-box/url.txt`。

> 需要 root 权限。请在防火墙 / 云安全组中放行该端口的 **TCP 和 UDP**。

### 可选环境变量

| 变量 | 说明 | 默认值 |
| --- | --- | --- |
| `PORT` | vless(TCP) / hy2(UDP) 共用端口 | 随机 |
| `SNI` | vless + hy2 的伪装域名 | `www.maps.google.com` |
| `UUID` | 自定义 UUID | 自动生成 |
| `ARGO_PORT` | Argo 本地回源端口 | `8001` |
| `CFIP` | vmess-argo 节点的连接地址（优选域名 / IP） | `www.visa.com.sg` |
| `IP_STRATEGY` | 出站解析域名的 IP 策略：`prefer_ipv4` / `prefer_ipv6` / `ipv4_only` / `ipv6_only` | `prefer_ipv4`（IPv4 优先） |
| `SCRIPT_URL` | 本脚本的 raw 地址（用于保存 `sb` 命令） | 脚本内置占位地址 |

示例：

```bash
PORT=12345 SNI=www.example.com bash <(curl -Ls https://raw.githubusercontent.com/a69773365-hue/singbox_40MB/main/sing-box.sh)
```

## 管理命令

以下命令都可以写成 `bash <(curl -Ls https://raw.githubusercontent.com/a69773365-hue/singbox_40MB/main/sing-box.sh) 命令`。如果安装时已在本机保存脚本，也可以直接用 `sb 命令`。

| 命令 | 作用 |
| --- | --- |
| `info` | 查看当前节点链接 |
| `argo` | 交互输入 argo 域名 + 密钥，切换为固定隧道 |
| `argo 域名 密钥` | 非交互方式切换固定隧道 |
| `argo temp` | 切回临时隧道 |
| `SNI_change` | 交互输入新的 SNI |
| `SNI_change 新域名` | 直接指定新的 SNI |
| `uninstall` | 卸载 |

### 切换固定隧道

```bash
bash <(curl -Ls https://raw.githubusercontent.com/a69773365-hue/singbox_40MB/main/sing-box.sh) argo
```

按提示输入域名和密钥，密钥支持：

- **Token**：也可以直接粘贴整条 `cloudflared service install eyJ...` 命令
- **Json 凭据**：粘贴凭据文件内容，脚本会自动生成 ingress 配置

使用 Token 时，还需要到 Cloudflare Zero Trust → Networks → Tunnels → Public Hostname，把该域名的服务设置为：

```
HTTP    localhost:8001
```

（端口以你设置的 `ARGO_PORT` 为准。）Json 方式不需要这一步。

### 更换 SNI

```bash
bash <(curl -Ls https://raw.githubusercontent.com/a69773365-hue/singbox_40MB/main/sing-box.sh) SNI_change www.example.com
```

会同时更新 vless 与 hy2，重新生成 hy2 证书并重启服务，请改用输出的新链接。

## 文件位置

| 路径 | 说明 |
| --- | --- |
| `/etc/sing-box/config.json` | sing-box 配置 |
| `/etc/sing-box/url.txt` | 节点链接 |
| `/etc/sing-box/state.env` | 脚本保存的参数（含密钥，权限 600） |
| `/etc/sing-box/argo.log` | cloudflared 日志 |
| `/etc/systemd/system/sing-box.service`、`argo.service` | 系统服务 |

常用服务命令：

```bash
systemctl status sing-box
systemctl status argo
journalctl -u sing-box -e
```

## 系统与架构支持

脚本会自动检测系统环境，并下载对应的程序：

| 项目 | 支持情况 |
| --- | --- |
| 系统 | Linux（Debian / Ubuntu / CentOS / RHEL / Fedora / Alpine 等） |
| 架构 | amd64（x86_64）、arm64（aarch64）、armv7、386，自动选择对应的 sing-box、cloudflared、UPX |
| 包管理器 | apt / dnf / yum / apk，缺少的依赖自动安装 |
| 服务管理 | systemd、OpenRC（Alpine），都没有时用 nohup 后台运行 |

安装开始时会打印检测到的系统、架构和服务管理方式。

> Alpine 默认没有 bash 和 curl，需要先执行 `apk add bash curl`。不支持 macOS、FreeBSD 和 Windows。

## 体积说明

sing-box 与 cloudflared 未压缩时合计远超 40MB，脚本会自动安装 UPX 并压缩两个程序，安装结束时打印实际体积；超过 40MB 会给出警告。UPX 压缩后的程序启动时会多占一点内存，小内存机器请留意。若服务器无法访问 GitHub 导致 UPX 安装失败，则会跳过压缩。

## 客户端说明

- **hy2** 使用自签证书，客户端需开启「跳过证书验证 / insecure」（链接中已带 `insecure=1`）。
- **vmess-argo** 临时隧道的域名在 argo 服务重启后会变化，执行 `info` 可刷新链接；想要固定域名请切换为固定隧道。
- 重新执行安装命令会重新生成所有密钥和 UUID，旧链接会失效。

## 常见问题

**vless 连不上？** 确认 `SNI` 对应的域名能正常响应 TLS 1.3，必要时用 `SNI_change` 换一个。

**hy2 连不上？** 检查 UDP 端口是否放行，并确认客户端已跳过证书验证。

**vmess-argo 没有链接？** 查看 `/etc/sing-box/argo.log`，服务器需要能访问 Cloudflare；稍后执行 `info` 重试。

## 免责声明

本项目仅供学习和技术交流使用，请遵守所在地区的法律法规，使用者需自行承担使用风险。
