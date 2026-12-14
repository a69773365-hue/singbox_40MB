#!/usr/bin/env bash
# sing-box 一键安装：VLESS-Reality + Hysteria2 + VMess-Argo
#
# 安装：
#   PORT=12345 bash <(curl -Ls https://raw.githubusercontent.com/a69773365-hue/singbox_40MB/main/sing-box.sh)
#
# 安装后管理（把下面的 bash <(curl ...) 换成 sb 也行，前提是安装时本地保存成功）：
#   bash <(curl -Ls https://raw.githubusercontent.com/a69773365-hue/singbox_40MB/main/sing-box.sh) argo               # 交互输入 argo 域名 + 密钥，切换为固定隧道
#   bash <(curl -Ls https://raw.githubusercontent.com/a69773365-hue/singbox_40MB/main/sing-box.sh) argo temp          # 切回临时隧道
#   bash <(curl -Ls https://raw.githubusercontent.com/a69773365-hue/singbox_40MB/main/sing-box.sh) SNI_change         # 交互输入新的 SNI（vless + hy2）
#   bash <(curl -Ls https://raw.githubusercontent.com/a69773365-hue/singbox_40MB/main/sing-box.sh) SNI_change 域名    # 直接指定新 SNI
#   bash <(curl -Ls https://raw.githubusercontent.com/a69773365-hue/singbox_40MB/main/sing-box.sh) info               # 查看节点链接
#   bash <(curl -Ls https://raw.githubusercontent.com/a69773365-hue/singbox_40MB/main/sing-box.sh) uninstall          # 卸载
#
# 可选环境变量（安装时）：
#   PORT       vless(TCP) / hy2(UDP) 共用端口，不填则随机
#   SNI        默认 www.maps.google.com
#   UUID       自定义 UUID
#   ARGO_PORT  argo 本地回源端口，默认 8001
#   CFIP       vmess-argo 节点连接地址（优选域名/IP），默认 www.visa.com.sg
#   IP_STRATEGY 出站解析域名的 IP 策略，默认 prefer_ipv4（IPv4 优先）
#              可选：prefer_ipv4 | prefer_ipv6 | ipv4_only | ipv6_only
#   SCRIPT_URL 本脚本的 raw 地址（用于在本机保存 sb 命令）

set -e

SCRIPT_URL="${SCRIPT_URL:-https://raw.githubusercontent.com/a69773365-hue/singbox_40MB/main/sing-box.sh}"
IN_ARGO_DOMAIN="$ARGO_DOMAIN"
IN_ARGO_AUTH="$ARGO_AUTH"

SNI="${SNI:-www.maps.google.com}"
ARGO_PORT="${ARGO_PORT:-8001}"
CFIP="${CFIP:-www.visa.com.sg}"
IP_STRATEGY="${IP_STRATEGY:-prefer_ipv4}"

WORK_DIR="/etc/sing-box"
SB_BIN="$WORK_DIR/sing-box"
CF_BIN="$WORK_DIR/cloudflared"
STATE="$WORK_DIR/state.env"
ARGO_RUN="$WORK_DIR/argo-run.sh"
ARGO_LOG="$WORK_DIR/argo.log"
FALLBACK_VER="1.11.15"
SIZE_LIMIT=$((40*1024*1024))

red()   { echo -e "\033[31m$*\033[0m"; }
green() { echo -e "\033[32m$*\033[0m"; }
yellow(){ echo -e "\033[33m$*\033[0m"; }

[ "$(id -u)" -eq 0 ] || { red "请使用 root 运行"; exit 1; }

has_systemd() { command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; }
has_openrc()  { command -v rc-service >/dev/null 2>&1 && command -v rc-update >/dev/null 2>&1; }
ask() { local v; read -r -p "$1" v </dev/tty; echo "$v"; }

# ---------------- 状态保存 / 读取 ----------------
save_state() {
    mkdir -p "$WORK_DIR"
    cat > "$STATE" <<EOF
PORT='${PORT}'
SNI='${SNI}'
UUID='${UUID}'
HY2_PASS='${HY2_PASS}'
PRIV_KEY='${PRIV_KEY}'
PUB_KEY='${PUB_KEY}'
SHORT_ID='${SHORT_ID}'
ARGO_PORT='${ARGO_PORT}'
ARGO_MODE='${ARGO_MODE}'
ARGO_DOMAIN='${ARGO_DOMAIN}'
CFIP='${CFIP}'
IP_STRATEGY='${IP_STRATEGY}'
EOF
    chmod 600 "$STATE"
}

load_state() {
    if [ ! -f "$STATE" ]; then
        red "未检测到安装信息，请先安装：PORT=端口 bash <(curl -Ls https://raw.githubusercontent.com/a69773365-hue/singbox_40MB/main/sing-box.sh)"
        exit 1
    fi
    . "$STATE"
}

# ---------------- 服务管理 ----------------
restart_sb() {
    if has_systemd; then
        systemctl restart sing-box
    elif has_openrc; then
        rc-service sing-box restart >/dev/null 2>&1 || rc-service sing-box start
    else
        pkill -x sing-box 2>/dev/null || true
        nohup "$SB_BIN" run -c "$WORK_DIR/config.json" >/dev/null 2>&1 &
    fi
}

restart_argo() {
    : > "$ARGO_LOG"
    if has_systemd; then
        systemctl restart argo
    elif has_openrc; then
        rc-service argo restart >/dev/null 2>&1 || rc-service argo start
    else
        pkill -x cloudflared 2>/dev/null || true
        nohup bash "$ARGO_RUN" >/dev/null 2>&1 &
    fi
}

write_units() {
    if ! has_systemd && has_openrc; then
        cat > /etc/init.d/sing-box <<EOF
#!/sbin/openrc-run
name="sing-box"
command="${SB_BIN}"
command_args="run -c ${WORK_DIR}/config.json"
command_background=true
pidfile="/run/sing-box.pid"
depend() { need net; }
EOF
        cat > /etc/init.d/argo <<EOF
#!/sbin/openrc-run
name="argo"
command="/bin/bash"
command_args="${ARGO_RUN}"
command_background=true
pidfile="/run/argo.pid"
depend() { need net; after sing-box; }
EOF
        chmod 755 /etc/init.d/sing-box /etc/init.d/argo
        rc-update add sing-box default >/dev/null 2>&1 || true
        rc-update add argo default >/dev/null 2>&1 || true
        return 0
    fi
    has_systemd || return 0
    cat > /etc/systemd/system/sing-box.service <<EOF
[Unit]
Description=sing-box service
After=network.target nss-lookup.target

[Service]
ExecStart=${SB_BIN} run -c ${WORK_DIR}/config.json
Restart=on-failure
RestartSec=5
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
EOF
    cat > /etc/systemd/system/argo.service <<EOF
[Unit]
Description=Cloudflare Argo tunnel
After=network.target sing-box.service

[Service]
ExecStart=/bin/bash ${ARGO_RUN}
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    systemctl enable sing-box argo >/dev/null 2>&1
}

# ---------------- 配置生成 ----------------
gen_cert() {
    openssl ecparam -genkey -name prime256v1 -out "$WORK_DIR/private.key" 2>/dev/null
    openssl req -new -x509 -days 3650 -key "$WORK_DIR/private.key" \
        -out "$WORK_DIR/cert.pem" -subj "/CN=${SNI}" 2>/dev/null
}

gen_config() {
    # 出站 IPv4 优先：不同 sing-box 版本写法不同
    local sbv major minor top_extra="" out_extra=""
    sbv=$("$SB_BIN" version 2>/dev/null | head -n1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n1 || true)
    major=$(echo "$sbv" | cut -d. -f1); minor=$(echo "$sbv" | cut -d. -f2)
    if [ "${major:-1}" -gt 1 ] || [ "${minor:-0}" -ge 12 ]; then
        top_extra=',
  "dns": { "servers": [ { "type": "local", "tag": "local" } ], "strategy": "'"${IP_STRATEGY}"'" },
  "route": { "default_domain_resolver": { "server": "local", "strategy": "'"${IP_STRATEGY}"'" } }'
    else
        out_extra=', "domain_strategy": "'"${IP_STRATEGY}"'"'
    fi
    cat > "$WORK_DIR/config.json" <<EOF
{
  "log": { "level": "warn" },
  "inbounds": [
    {
      "type": "vless",
      "tag": "vless-reality",
      "listen": "::",
      "listen_port": ${PORT},
      "users": [ { "uuid": "${UUID}", "flow": "xtls-rprx-vision" } ],
      "tls": {
        "enabled": true,
        "server_name": "${SNI}",
        "reality": {
          "enabled": true,
          "handshake": { "server": "${SNI}", "server_port": 443 },
          "private_key": "${PRIV_KEY}",
          "short_id": ["${SHORT_ID}"]
        }
      }
    },
    {
      "type": "hysteria2",
      "tag": "hy2",
      "listen": "::",
      "listen_port": ${PORT},
      "users": [ { "password": "${HY2_PASS}" } ],
      "ignore_client_bandwidth": true,
      "tls": {
        "enabled": true,
        "alpn": ["h3"],
        "certificate_path": "${WORK_DIR}/cert.pem",
        "key_path": "${WORK_DIR}/private.key"
      }
    },
    {
      "type": "vmess",
      "tag": "vmess-argo",
      "listen": "127.0.0.1",
      "listen_port": ${ARGO_PORT},
      "users": [ { "uuid": "${UUID}", "alterId": 0 } ],
      "transport": { "type": "ws", "path": "/vmess-argo" }
    }
  ],
  "outbounds": [ { "type": "direct", "tag": "direct"${out_extra} } ]${top_extra}
}
EOF
    "$SB_BIN" check -c "$WORK_DIR/config.json" || { red "配置检查失败"; exit 1; }
}

# $1=temp|token|json   $2=域名   $3=密钥（token 或 json 内容）
write_argo_run() {
    local mode="$1" domain="$2" auth="$3"
    case "$mode" in
        temp)
            cat > "$ARGO_RUN" <<EOF
#!/bin/bash
exec ${CF_BIN} tunnel --edge-ip-version auto --no-autoupdate --protocol http2 --url http://localhost:${ARGO_PORT} >> ${ARGO_LOG} 2>&1
EOF
            ;;
        token)
            cat > "$ARGO_RUN" <<EOF
#!/bin/bash
exec ${CF_BIN} tunnel --edge-ip-version auto --no-autoupdate --protocol http2 run --token '${auth}' >> ${ARGO_LOG} 2>&1
EOF
            ;;
        json)
            local tid
            tid=$(echo "$auth" | sed -E 's/.*"TunnelID" *: *"([^"]+)".*/\1/')
            echo "$auth" > "$WORK_DIR/tunnel.json"
            chmod 600 "$WORK_DIR/tunnel.json"
            cat > "$WORK_DIR/tunnel.yml" <<EOF
tunnel: ${tid}
credentials-file: ${WORK_DIR}/tunnel.json
protocol: http2
ingress:
  - hostname: ${domain}
    service: http://localhost:${ARGO_PORT}
  - service: http_status:404
EOF
            cat > "$ARGO_RUN" <<EOF
#!/bin/bash
exec ${CF_BIN} tunnel --edge-ip-version auto --no-autoupdate --config ${WORK_DIR}/tunnel.yml run >> ${ARGO_LOG} 2>&1
EOF
            ;;
    esac
    chmod 700 "$ARGO_RUN"
}

wait_temp_domain() {
    local d="" i
    for i in $(seq 1 40); do
        d=$(grep -oE '[a-z0-9-]+\.trycloudflare\.com' "$ARGO_LOG" 2>/dev/null | head -n1 || true)
        [ -n "$d" ] && break
        sleep 1
    done
    echo "$d"
}

# ---------------- 输出节点 ----------------
show_urls() {
    local ip host vmess_json vmess_url vless_url hy2_url
    ip=$(curl -s4 --max-time 5 https://api.ipify.org || curl -s4 --max-time 5 https://ip.sb || true)
    [ -z "$ip" ] && ip=$(curl -s6 --max-time 5 https://api64.ipify.org || echo "你的服务器IP")
    host="$ip"; [[ "$ip" == *:* ]] && host="[$ip]"

    vless_url="vless://${UUID}@${host}:${PORT}?encryption=none&flow=xtls-rprx-vision&security=reality&sni=${SNI}&fp=chrome&pbk=${PUB_KEY}&sid=${SHORT_ID}&type=tcp&headerType=none#vless-reality"
    hy2_url="hysteria2://${HY2_PASS}@${host}:${PORT}/?sni=${SNI}&alpn=h3&insecure=1#hy2"

    : > "$WORK_DIR/url.txt"
    echo
    green "端口：${PORT}（TCP: vless / UDP: hy2）   当前 SNI：${SNI}"
    echo
    green "VLESS-Reality："; echo "$vless_url"
    echo
    green "Hysteria2："; echo "$hy2_url"
    echo
    printf '%s\n\n%s\n\n' "$vless_url" "$hy2_url" >> "$WORK_DIR/url.txt"

    if [ -n "$ARGO_DOMAIN" ]; then
        vmess_json=$(printf '{"v":"2","ps":"vmess-argo","add":"%s","port":"443","id":"%s","aid":"0","scy":"auto","net":"ws","type":"none","host":"%s","path":"/vmess-argo","tls":"tls","sni":"%s","alpn":"","fp":"chrome"}' \
            "$CFIP" "$UUID" "$ARGO_DOMAIN" "$ARGO_DOMAIN")
        vmess_url="vmess://$(printf '%s' "$vmess_json" | base64 | tr -d '\n')"
        if [ "$ARGO_MODE" = "temp" ]; then
            green "VMess-Argo（临时隧道：${ARGO_DOMAIN}，重启后域名会变，届时执行 info / argo 刷新）："
        else
            green "VMess-Argo（固定隧道：${ARGO_DOMAIN}）："
        fi
        echo "$vmess_url"
        printf '%s\n' "$vmess_url" >> "$WORK_DIR/url.txt"
    else
        yellow "VMess-Argo：暂未获取到隧道域名，请稍后查看 ${ARGO_LOG}，或执行 info 重试"
    fi
    echo
    yellow "放行端口 ${PORT} 的 TCP 和 UDP；节点信息已保存：${WORK_DIR}/url.txt"
}

# ---------------- 子命令 ----------------
cmd_uninstall() {
    systemctl stop sing-box argo 2>/dev/null || true
    systemctl disable sing-box argo 2>/dev/null || true
    pkill -x sing-box 2>/dev/null || true
    pkill -x cloudflared 2>/dev/null || true
    if has_openrc; then
        rc-service sing-box stop 2>/dev/null || true
        rc-service argo stop 2>/dev/null || true
        rc-update del sing-box default 2>/dev/null || true
        rc-update del argo default 2>/dev/null || true
        rm -f /etc/init.d/sing-box /etc/init.d/argo
    fi
    rm -f /etc/systemd/system/sing-box.service /etc/systemd/system/argo.service /usr/local/bin/sb
    rm -rf "$WORK_DIR"
    systemctl daemon-reload 2>/dev/null || true
    green "已卸载 sing-box / argo"
}

cmd_info() {
    load_state
    if [ "$ARGO_MODE" = "temp" ]; then
        local d; d=$(grep -oE '[a-z0-9-]+\.trycloudflare\.com' "$ARGO_LOG" 2>/dev/null | tail -n1 || true)
        if [ -n "$d" ] && [ "$d" != "$ARGO_DOMAIN" ]; then ARGO_DOMAIN="$d"; save_state; fi
    fi
    show_urls
}

cmd_argo() {
    load_state
    local domain auth mode
    if [ "$1" = "temp" ]; then
        write_argo_run temp
        ARGO_MODE="temp"; ARGO_DOMAIN=""
        restart_argo
        yellow "正在获取临时隧道域名..."
        ARGO_DOMAIN=$(wait_temp_domain)
        save_state
        green "已切换为临时隧道"
        show_urls
        return
    fi

    domain="${1:-$IN_ARGO_DOMAIN}"
    auth="${2:-$IN_ARGO_AUTH}"
    [ -n "$domain" ] || domain=$(ask "请输入 argo 固定隧道域名（如 tunnel.example.com）：")
    [ -n "$auth" ]   || auth=$(ask "请输入 argo 密钥（Token 或 Json 凭据内容）：")
    domain=$(echo "$domain" | sed -E 's#^https?://##; s#/.*$##; s/[[:space:]]//g')
    [ -n "$domain" ] && [ -n "$auth" ] || { red "域名和密钥都不能为空"; exit 1; }

    if echo "$auth" | grep -q 'TunnelSecret'; then
        mode="json"
    else
        # 兼容粘贴整条 "cloudflared service install eyJ..." 命令
        local t; t=$(echo "$auth" | grep -oE 'eyJ[A-Za-z0-9=_-]+' | head -n1 || true)
        [ -n "$t" ] && auth="$t"
        auth=$(echo "$auth" | tr -d '[:space:]')
        mode="token"
    fi

    write_argo_run "$mode" "$domain" "$auth"
    ARGO_MODE="fixed"; ARGO_DOMAIN="$domain"
    save_state
    restart_argo
    sleep 3
    green "已切换为固定隧道：${domain}"
    if [ "$mode" = "token" ]; then
        yellow "Token 方式请在 Cloudflare Zero Trust → Tunnels → Public Hostname 中，"
        yellow "把 ${domain} 的服务设为：HTTP  localhost:${ARGO_PORT}"
    fi
    show_urls
}

cmd_sni() {
    load_state
    local new="$1"
    [ -n "$new" ] || new=$(ask "请输入新的 SNI（当前 ${SNI}）：")
    new=$(echo "$new" | sed -E 's#^https?://##; s#/.*$##; s/[[:space:]]//g')
    if ! [[ "$new" =~ ^([a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?\.)+[a-zA-Z]{2,}$ ]]; then
        red "SNI 格式不正确：$new"; exit 1
    fi
    SNI="$new"
    gen_cert
    gen_config
    save_state
    restart_sb
    sleep 1
    green "SNI 已更换为：${SNI}（vless + hy2 已同步更新，请使用下面的新链接）"
    show_urls
}

# ---------------- 安装 ----------------
install_deps() {
    local need=() c
    for c in curl tar openssl; do command -v $c >/dev/null 2>&1 || need+=($c); done
    command -v pkill >/dev/null 2>&1 || need+=(procps)
    [ ${#need[@]} -eq 0 ] && return 0
    yellow "安装依赖：${need[*]}"
    if command -v apt-get >/dev/null 2>&1; then
        apt-get update -y >/dev/null 2>&1; apt-get install -y "${need[@]}" >/dev/null 2>&1
    elif command -v dnf >/dev/null 2>&1; then dnf install -y "${need[@]/procps/procps-ng}" >/dev/null 2>&1
    elif command -v yum >/dev/null 2>&1; then yum install -y "${need[@]/procps/procps-ng}" >/dev/null 2>&1
    elif command -v apk >/dev/null 2>&1; then apk add --no-cache "${need[@]}" >/dev/null 2>&1
    else red "无法自动安装依赖：${need[*]}，请手动安装"; exit 1; fi
}

# 三个程序合计原始体积远超 40MB，必须用 UPX 压缩
ensure_upx() {
    command -v upx >/dev/null 2>&1 && return 0
    local up_arch="$1" tmp
    tmp=$(mktemp -d)
    if curl -fsL --retry 2 -o "$tmp/upx.tar.xz" \
        "https://github.com/upx/upx/releases/download/v4.2.4/upx-4.2.4-${up_arch}_linux.tar.xz" \
        && tar -xJf "$tmp/upx.tar.xz" -C "$tmp" 2>/dev/null; then
        install -m 755 "$tmp"/upx-*/upx /usr/local/bin/upx
    fi
    rm -rf "$tmp"
    command -v upx >/dev/null 2>&1 && return 0
    if command -v apt-get >/dev/null 2>&1; then apt-get install -y upx-ucl >/dev/null 2>&1 || apt-get install -y upx >/dev/null 2>&1 || true
    elif command -v dnf >/dev/null 2>&1; then dnf install -y upx >/dev/null 2>&1 || true
    elif command -v yum >/dev/null 2>&1; then yum install -y upx >/dev/null 2>&1 || true
    elif command -v apk >/dev/null 2>&1; then apk add --no-cache upx >/dev/null 2>&1 || true
    fi
    command -v upx >/dev/null 2>&1
}

cmd_install() {
    install_deps

    [ "$(uname -s)" = "Linux" ] || { red "仅支持 Linux，当前系统：$(uname -s)"; exit 1; }

    local ARCH CF_ARCH UPX_ARCH OS_NAME INIT_NAME
    case "$(uname -m)" in
        x86_64|amd64)   ARCH="amd64"; CF_ARCH="amd64"; UPX_ARCH="amd64" ;;
        aarch64|arm64)  ARCH="arm64"; CF_ARCH="arm64"; UPX_ARCH="arm64" ;;
        armv7*|armv8l)  ARCH="armv7"; CF_ARCH="arm";   UPX_ARCH="arm" ;;
        i386|i686)      ARCH="386";   CF_ARCH="386";   UPX_ARCH="i386" ;;
        *) red "不支持的架构：$(uname -m)"; exit 1 ;;
    esac
    OS_NAME=$( . /etc/os-release 2>/dev/null && echo "${PRETTY_NAME:-$NAME}" || true )
    if has_systemd; then INIT_NAME="systemd"; elif has_openrc; then INIT_NAME="OpenRC"; else INIT_NAME="无（nohup 后台运行）"; fi
    green "检测到系统：${OS_NAME:-未知 Linux}  架构：$(uname -m) → ${ARCH}  服务管理：${INIT_NAME}"

    if [ -z "$PORT" ]; then
        PORT=$(( RANDOM % 50000 + 10000 ))
        yellow "未指定 PORT，随机使用 $PORT"
    fi
    if ! [[ "$PORT" =~ ^[0-9]+$ ]] || [ "$PORT" -lt 1 ] || [ "$PORT" -gt 65535 ]; then
        red "PORT 不合法：$PORT"; exit 1
    fi
    if ! [[ "$SNI" =~ ^([a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?\.)+[a-zA-Z]{2,}$ ]]; then
        red "SNI 格式不正确：$SNI"; exit 1
    fi
    case "$IP_STRATEGY" in
        prefer_ipv4|prefer_ipv6|ipv4_only|ipv6_only) ;;
        *) red "IP_STRATEGY 不合法：$IP_STRATEGY"; exit 1 ;;
    esac

    systemctl stop sing-box argo 2>/dev/null || true
    pkill -x sing-box 2>/dev/null || true
    pkill -x cloudflared 2>/dev/null || true
    mkdir -p "$WORK_DIR"
    local TMP; TMP=$(mktemp -d)
    trap 'rm -rf "$TMP"' EXIT

    # --- sing-box ---
    local VER
    VER=$(curl -fsL --max-time 10 https://api.github.com/repos/SagerNet/sing-box/releases/latest \
          | grep -m1 '"tag_name"' | sed -E 's/.*"v?([0-9][^"]*)".*/\1/' || true)
    [[ "$VER" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || VER="$FALLBACK_VER"
    green "下载 sing-box v${VER} (${ARCH})"
    curl -fL --retry 3 -o "$TMP/sb.tar.gz" \
        "https://github.com/SagerNet/sing-box/releases/download/v${VER}/sing-box-${VER}-linux-${ARCH}.tar.gz" \
        || { red "sing-box 下载失败"; exit 1; }
    tar -xzf "$TMP/sb.tar.gz" -C "$TMP"
    install -m 755 "$TMP"/sing-box-*/sing-box "$SB_BIN"

    # --- cloudflared ---
    green "下载 cloudflared (${CF_ARCH})"
    curl -fL --retry 3 -o "$CF_BIN" \
        "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-${CF_ARCH}" \
        || { red "cloudflared 下载失败"; exit 1; }
    chmod 755 "$CF_BIN"

    # --- UPX 压缩 ---
    if ensure_upx "$UPX_ARCH"; then
        yellow "UPX 压缩中（需要十几秒）..."
        upx -q --best --lzma "$SB_BIN" >/dev/null 2>&1 || true
        upx -q --best --lzma "$CF_BIN" >/dev/null 2>&1 || true
    else
        yellow "未能安装 UPX，跳过压缩"
    fi

    local total
    total=$(( $(stat -c %s "$SB_BIN") + $(stat -c %s "$CF_BIN") ))
    echo "sing-box: $(du -h "$SB_BIN" | cut -f1)   cloudflared: $(du -h "$CF_BIN" | cut -f1)   合计: $((total/1024/1024))MB"
    if [ "$total" -gt "$SIZE_LIMIT" ]; then
        red "警告：合计体积超过 40MB（UPX 未生效或压缩率不足）"
    else
        green "合计体积未超过 40MB"
    fi

    # --- 凭据 ---
    UUID="${UUID:-$("$SB_BIN" generate uuid)}"
    HY2_PASS=$(openssl rand -hex 12)
    local KP; KP=$("$SB_BIN" generate reality-keypair)
    PRIV_KEY=$(echo "$KP" | awk '/PrivateKey/{print $2}')
    PUB_KEY=$(echo "$KP" | awk '/PublicKey/{print $2}')
    SHORT_ID=$(openssl rand -hex 4)
    ARGO_MODE="temp"; ARGO_DOMAIN=""

    gen_cert
    gen_config
    write_argo_run temp
    write_units
    save_state

    restart_sb
    restart_argo
    sleep 2
    pgrep -x sing-box >/dev/null 2>&1 || { red "sing-box 启动失败：journalctl -u sing-box -e"; exit 1; }

    yellow "正在获取 Argo 临时隧道域名..."
    ARGO_DOMAIN=$(wait_temp_domain)
    save_state

    # --- 保存本地管理命令 sb ---
    if [ -f "$0" ] && [ "${0#/dev/}" = "$0" ]; then
        cp "$0" "$WORK_DIR/sb.sh"
    elif [ -n "$SCRIPT_URL" ]; then
        curl -fsL --max-time 15 -o "$WORK_DIR/sb.sh" "$SCRIPT_URL" || true
    fi
    if [ -s "$WORK_DIR/sb.sh" ]; then
        printf '#!/bin/bash\nexec bash %s "$@"\n' "$WORK_DIR/sb.sh" > /usr/local/bin/sb
        chmod 755 /usr/local/bin/sb
    fi

    green "========== 安装完成 =========="
    show_urls
    echo
    yellow "切换固定隧道：bash <(curl -Ls https://raw.githubusercontent.com/a69773365-hue/singbox_40MB/main/sing-box.sh) argo"
    yellow "更换 SNI：    bash <(curl -Ls https://raw.githubusercontent.com/a69773365-hue/singbox_40MB/main/sing-box.sh) SNI_change"
    [ -x /usr/local/bin/sb ] && yellow "也可直接使用：sb argo / sb SNI_change / sb info / sb uninstall"
    return 0
}

# ---------------- 入口 ----------------
cmd="$(echo "${1:-install}" | tr 'A-Z' 'a-z')"
case "$cmd" in
    install)     cmd_install ;;
    argo)        shift || true; cmd_argo "$@" ;;
    sni_change|snichange|sni) shift || true; cmd_sni "$@" ;;
    info)        cmd_info ;;
    uninstall)   cmd_uninstall ;;
    *) red "未知命令：$1"; echo "可用：install | argo | SNI_change | info | uninstall"; exit 1 ;;
esac
