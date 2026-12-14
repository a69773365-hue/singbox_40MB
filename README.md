# sing-box 一键脚本（singbox_40MB）

一键安装 **VLESS-Reality + Hysteria2 + VMess-Argo**，基于 [sing-box](https://github.com/SagerNet/sing-box) 与 [cloudflared](https://github.com/cloudflare/cloudflared)。

## 特性

- 三种节点：`vless-reality`（TCP）、`hysteria2`（UDP）、`vmess-argo`（Cloudflare 隧道）
- vless 与 hy2 共用一个端口号，默认 SNI 为 `www.maps.google.com`
- Argo 默认临时隧道，可随时切换固定隧道；SNI 可一条命令更换
- 出站默认 IPv4 优先（没有 IPv4 时自动回落 IPv6）
- 程序合计 **硬性不超过 40MB**，始终使用最新版，不降级
- 自动识别系统与架构（amd64 / arm64 / armv7），支持 systemd、OpenRC（Alpine）

## 安装

```bash
PORT=12345 bash <(curl -Ls https://raw.githubusercontent.com/a69773365-hue/singbox_40MB/main/sing-box.sh)
```

需要 root。`PORT` 不填则随机。安装完成会直接打印节点链接，并保存到 `/etc/sing-box/url.txt`。请在防火墙 / 安全组放行该端口的 **TCP 和 UDP**。

Alpine 需先执行 `apk add bash curl`。

### 环境变量

| 变量 | 说明 | 默认值 |
| --- | --- | --- |
| `PORT` | vless(TCP) / hy2(UDP) 共用端口 | 随机 |
| `SNI` | vless + hy2 的伪装域名 | `www.maps.google.com` |
| `UUID` | 自定义 UUID | 自动生成 |
| `ARGO_PORT` | Argo 本地回源端口 | `8001` |
| `CFIP` | vmess-argo 节点连接地址（优选域名 / IP） | `www.visa.com.sg` |
| `IP_STRATEGY` | `prefer_ipv4` / `prefer_ipv6` / `ipv4_only` / `ipv6_only` | `prefer_ipv4` |

## 安装流程（逐个处理，用完即删）

1. **UPX**：下载 → 校验 → 解压 → 删除安装包（仅用于压缩，装完即删）
2. **sing-box**：下载最新版 → 校验 → 解压 → 删除安装包 → UPX 压缩
3. **cloudflared**（argo）：先检查体积额度和磁盘空间，够才下载 → 校验 → 压缩；**放不下就不装 argo**，节点只有 vless + hy2

任何时刻磁盘上最多只有「一个安装包 + 一个程序」，适合小磁盘 / 有配额的容器。

## 管理命令

以下命令可写成 `bash <(curl -Ls https://raw.githubusercontent.com/a69773365-hue/singbox_40MB/main/sing-box.sh) 命令`，安装成功后也可直接用 `sb 命令`。

| 命令 | 作用 |
| --- | --- |
| `info` | 查看节点链接（临时隧道域名变化时会刷新） |
| `argo` | 交互输入 argo 域名 + 密钥，切换固定隧道 |
| `argo 域名 密钥` | 非交互切换固定隧道 |
| `argo temp` | 切回临时隧道 |
| `SNI_change` / `SNI_change 新域名` | 更换 vless + hy2 的 SNI |
| `uninstall` | 卸载 |

固定隧道的密钥支持 Token（可直接粘贴整条 `cloudflared service install eyJ...` 命令）或 Json 凭据。使用 Token 时需在 Cloudflare Zero Trust → Tunnels → Public Hostname 把该域名的服务设为 `HTTP localhost:8001`（端口以 `ARGO_PORT` 为准）；Json 方式不需要。

## 体积（硬性上限 40MB）

sing-box 与 cloudflared 未压缩时合计远超 40MB，脚本用 UPX 压缩后按 **40,000,000 字节** 严格检查：

- sing-box 压缩后本身超限 → 安装失败（不会降级旧版本）
- 加入 cloudflared 后合计超限，或剩余额度 / 磁盘空间不够 → 自动跳过 argo
- UPX 获取失败 → 停止安装，不会装出超限结果

安装结束会打印实际体积。UPX 压缩后的程序启动时会多占一点内存。

## 安全

- **始终最新版**：sing-box、cloudflared、UPX 都取最新 release，不降级。
- **强制校验**：所有下载都与 GitHub Release 官方 SHA256 比对；取不到官方值或不一致一律拒绝，不会"跳过校验继续装"。
- **hy2 证书固定**：自签证书，链接附带 `pinSHA256` 指纹；仍保留 `insecure=1` 以兼容不支持指纹的客户端（这类客户端不校验证书）。
- **文件权限**：配置、私钥、状态文件、隧道凭据仅 root 可读。
- 服务以 root 运行，请自行做好 SSH 与防火墙加固。

## 文件位置

| 路径 | 说明 |
| --- | --- |
| `/etc/sing-box/config.json` | sing-box 配置 |
| `/etc/sing-box/url.txt` | 节点链接 |
| `/etc/sing-box/state.env` | 脚本参数（含密钥，权限 600） |
| `/etc/sing-box/argo.log` | cloudflared 日志 |

## 注意

- hy2 客户端建议使用支持 `pinSHA256` 的版本。
- 临时隧道域名在 argo 服务重启后会变，执行 `info` 刷新链接。
- 重新执行安装命令会重新生成所有密钥和 UUID，旧链接失效。
- `SNI` 同时是 Reality 的握手目标，请选择支持 TLS 1.3 且稳定的域名。

## 免责声明

本项目仅供学习和技术交流使用，请遵守所在地区法律法规，使用风险自负。
