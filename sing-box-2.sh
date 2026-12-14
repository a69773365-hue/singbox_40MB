#!/usr/bin/env bash
# sing-box 一键安装：VLESS-Reality + Hysteria2 + VMess-Argo
#
# 安装：
#   PORT=12345 bash <(curl -Ls https://raw.githubusercontent.com/a69773365-hue/singbox_40MB/main/sing-box.sh)
#
# 管理（安装后可用 sb 代替整段 bash <(curl ...)）：
#   ... argo [域名 密钥 | temp]   切换固定隧道 / 切回临时隧道
#   ... SNI_change [域名]         更换 vless + hy2 的 SNI
#   ... info                      查看节点链接
#   ... uninstall                 卸载
#
# 环境变量：PORT  SNI(默认 www.maps.google.com)  UUID  ARGO_PORT(默认 8001)
#           CFIP(vmess-argo 连接地址)  IP_STRATEGY(默认 prefer_ipv4)
#
# 原则：
#   1. 体积：sing-box + cloudflared 合计硬性 ≤ 40MB（UPX 压缩）；放不下 argo 就不装 argo
#   2. 安全：始终装最新版，绝不降级；所有下载都必须通过 GitHub 官方 SHA256 校验
#   3. 逐个处理：下载一个包 → 校验 → 解压 → 立刻删除安装包 → 再处理下一个

set -e

SNI="${SNI:-www.maps.google.com}"
ARGO_PORT="${ARGO_PORT:-8001}"
CFIP="${CFIP:-www.visa.com.sg}"
IP_STRATEGY="${IP_STRATEGY:-prefer_ipv4}"
IN_ARGO_DOMAIN="$ARGO_DOMAIN"
IN_ARGO_AUTH="$ARGO_AUTH"
SCRIPT_URL="https://raw.githubusercontent.com/a69773365-hue/singbox_40MB/main/sing-box.sh"

LIMIT=40000000                       # 40MB（按 40,000,000 字节严格计算）
WORK="/etc/sing-box"
DL="$WORK/dl"                        # 临时下载目录，安装结束即删除
SB_BIN="$WORK/sing-box"
CF_BIN="$WORK/cloudflared"
STATE="$WORK/state.env"
ARGO_RUN="$WORK/argo-run.sh"
ARGO_LOG="$WORK/argo.log"

red()    { echo -e "\033[31m$*\033[0m"; }
green()  { echo -e "\033[32m$*\033[0m"; }
yellow() { echo -e "\033[33m$*\033[0m"; }
die()    { red "$*"; exit 1; }

[ "$(id -u)" -eq 0 ] || die "请使用 root 运行"

has_systemd() { command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; }
has_openrc()  { command -v rc-service >/dev/null 2>&1 && command -v rc-update >/dev/null 2>&1; }
fsize()       { stat -c %s "$1"; }
mb()          { awk "BEGIN{printf \"%.1f\", $1/1000000}"; }
ask()         { local v; read -r -p "$1" v </dev/tty; echo "$v"; }
valid_domain(){ [[ "$1" =~ ^([a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?\.)+[a-zA-Z]{2,}$ ]]; }

# 可用磁盘空间是否 ≥ $1 MB
has_space() {
    local kb; kb=$(df -Pk "$WORK" 2>/dev/null | awk 'NR==2{print $4}')
    [ "${kb:-0}" -ge $(( $1 * 1024 )) ]
}

# ================= 状态 =================
save_state() {
    cat > "$STATE" <<EOF
PORT='${PORT}'
SNI='${SNI}'
UUID='${UUID}'
HY2_PASS='${HY2_PASS}'
PRIV_KEY='${PRIV_KEY}'
PUB_KEY='${PUB_KEY}'
SHORT_ID='${SHORT_ID}'
ARGO_PORT='${ARGO_PORT}'
ARGO_ENABLED='${ARGO_ENABLED}'
ARGO_MODE='${ARGO_MODE}'
ARGO_DOMAIN='${ARGO_DOMAIN}'
CFIP='${CFIP}'
IP_STRATEGY='${IP_STRATEGY}'
EOF
    chmod 600 "$STATE"
}

load_state() {
    [ -f "$STATE" ] || die "未检测到安装信息，请先安装"
    . "$STATE"
}

# ================= GitHub 下载 + 官方 SHA256 校验 =================
# 仓库最新 release 的 tag；失败输出空
latest_tag() {
    local t
    t=$(curl -fsL --max-time 10 "https://api.github.com/repos/$1/releases/latest" 2>/dev/null \
        | grep -m1 '"tag_name"' | sed -E 's/.*"tag_name": *"([^"]+)".*/\1/' || true)
    if [ -z "$t" ]; then
        t=$(curl -fsIL --max-time 10 -o /dev/null -w '%{url_effective}' "https://github.com/$1/releases/latest" 2>/dev/null \
            | sed -E 's#.*/tag/##' || true)
    fi
    case "$t" in ""|*/*|*" "*) t="" ;; esac
    echo "$t"
}

# 官方 sha256：$1=仓库 $2=tag $3=文件名；取不到输出空
gh_digest() {
    curl -fsL --max-time 10 "https://api.github.com/repos/$1/releases/tags/$2" 2>/dev/null \
        | awk -v n="\"name\": \"$3\"" 'index($0,n){f=1} f && /"digest"/{gsub(/.*sha256:|".*/,""); print; exit}' || true
}

# fetch 仓库 tag 文件名 输出路径：下载并校验，校验值取不到或不一致一律失败
fetch() {
    local repo="$1" tag="$2" asset="$3" out="$4" want got
    want=$(gh_digest "$repo" "$tag" "$asset")
    [ -n "$want" ] || { red "取不到 $asset 的官方 SHA256（GitHub API 不可用或限流），为安全起见停止"; return 1; }
    curl -fL --retry 3 -o "$out" "https://github.com/$repo/releases/download/$tag/$asset" \
        || { red "下载失败：$asset"; rm -f "$out"; return 1; }
    got=$(sha256sum "$out" | cut -d' ' -f1)
    [ "$want" = "$got" ] || { red "SHA256 校验失败：$asset"; rm -f "$out"; return 1; }
    green "已下载并校验：$asset"
}

# ================= 逐个安装组件 =================
# 步骤 1：UPX（只用来压缩，装完即删）
install_upx() {
    local tag ver f dir
    tag=$(latest_tag upx/upx); ver="${tag#v}"
    [ -n "$tag" ] || die "无法获取 UPX 最新版本，无法保证体积 ≤ 40MB"
    f="upx-${ver}-${UPX_ARCH}_linux.tar.xz"; dir="upx-${ver}-${UPX_ARCH}_linux"
    fetch upx/upx "$tag" "$f" "$DL/$f" || die "UPX 获取失败，无法保证体积 ≤ 40MB"
    tar -xJf "$DL/$f" -C "$DL" "$dir/upx" || { rm -f "$DL/$f"; die "UPX 解压失败（磁盘空间不足？）"; }
    rm -f "$DL/$f"
    mv "$DL/$dir/upx" "$DL/upx"; rm -rf "$DL/$dir"
    UPX="$DL/upx"
    "$UPX" -V >/dev/null 2>&1 || die "UPX 无法运行"
}

compress() {
    yellow "UPX 压缩 $(basename "$1")..."
    "$UPX" -q --best --lzma "$1" >/dev/null 2>&1 || "$UPX" -q --best "$1" >/dev/null 2>&1
}

# 步骤 2：sing-box（必装，最新版；压缩后本身超限则失败，不降级）
install_singbox() {
    local tag ver f
    tag=$(latest_tag SagerNet/sing-box); ver="${tag#v}"
    [[ "$ver" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "无法确定 sing-box 最新版本号（GitHub 访问受限？），请稍后重试"
    f="sing-box-${ver}-linux-${ARCH}.tar.gz"
    has_space 200 || die "磁盘可用空间不足 200MB，无法安装 sing-box"
    green "sing-box 最新版：v${ver}"
    fetch SagerNet/sing-box "$tag" "$f" "$DL/$f" || exit 1
    tar -xzO -f "$DL/$f" "sing-box-${ver}-linux-${ARCH}/sing-box" > "$SB_BIN" \
        || { rm -f "$DL/$f" "$SB_BIN"; die "解压失败（磁盘空间/配额不足？）"; }
    rm -f "$DL/$f"
    chmod 755 "$SB_BIN"
    compress "$SB_BIN" || die "sing-box 压缩失败（磁盘或内存不足）"
    "$SB_BIN" version >/dev/null 2>&1 || die "sing-box 压缩后无法运行"
    [ "$(fsize "$SB_BIN")" -le "$LIMIT" ] \
        || die "sing-box 压缩后仍有 $(mb "$(fsize "$SB_BIN")")MB，超过 40MB；为保证安全不降级旧版本，已停止"
    green "sing-box：$(mb "$(fsize "$SB_BIN")")MB"
}

# 步骤 3：cloudflared（可选，体积额度/磁盘空间不够就跳过，返回 1）
install_argo() {
    local left tag f
    left=$(( LIMIT - $(fsize "$SB_BIN") ))
    if [ "$left" -lt 8000000 ]; then
        yellow "体积额度仅剩 $(mb "$left")MB，放不下 cloudflared，跳过 argo"; return 1
    fi
    if ! has_space 120; then
        yellow "磁盘可用空间不足 120MB，跳过 argo"; return 1
    fi
    tag=$(latest_tag cloudflare/cloudflared)
    [ -n "$tag" ] || { yellow "无法获取 cloudflared 最新版本，跳过 argo"; return 1; }
    f="cloudflared-linux-${CF_ARCH}"
    fetch cloudflare/cloudflared "$tag" "$f" "$CF_BIN" || { rm -f "$CF_BIN"; yellow "cloudflared 获取失败，跳过 argo"; return 1; }
    chmod 755 "$CF_BIN"
    if ! compress "$CF_BIN" || ! "$CF_BIN" --version >/dev/null 2>&1; then
        rm -f "$CF_BIN"; yellow "cloudflared 压缩失败，跳过 argo"; return 1
    fi
    if [ $(( $(fsize "$SB_BIN") + $(fsize "$CF_BIN") )) -gt "$LIMIT" ]; then
        yellow "加入 cloudflared 后合计 $(mb $(( $(fsize "$SB_BIN") + $(fsize "$CF_BIN") )))MB，超过 40MB，跳过 argo"
        rm -f "$CF_BIN"; return 1
    fi
    green "cloudflared：$(mb "$(fsize "$CF_BIN")")MB"
}

install_deps() {
    local pm xz_pkg=xz ps_pkg=procps need=() c
    if   command -v apt-get >/dev/null 2>&1; then pm="apt-get install -y"; xz_pkg=xz-utils; apt-get update -y >/dev/null 2>&1 || true
    elif command -v dnf     >/dev/null 2>&1; then pm="dnf install -y"; ps_pkg=procps-ng
    elif command -v yum     >/dev/null 2>&1; then pm="yum install -y"; ps_pkg=procps-ng
    elif command -v apk     >/dev/null 2>&1; then pm="apk add --no-cache"
    else die "不支持的包管理器，请手动安装 curl tar openssl xz procps"; fi
    for c in curl tar openssl; do command -v $c >/dev/null 2>&1 || need+=($c); done
    command -v xz    >/dev/null 2>&1 || need+=($xz_pkg)
    command -v pkill >/dev/null 2>&1 || need+=($ps_pkg)
    if [ ${#need[@]} -gt 0 ]; then
        yellow "安装依赖：${need[*]}"
        $pm "${need[@]}" >/dev/null 2>&1 || die "依赖安装失败：${need[*]}"
    fi
}

# ================= 配置 / 服务 =================
gen_cert() {
    openssl ecparam -genkey -name prime256v1 -out "$WORK/private.key" 2>/dev/null
    openssl req -new -x509 -days 3650 -key "$WORK/private.key" -out "$WORK/cert.pem" -subj "/CN=${SNI}" 2>/dev/null
    chmod 600 "$WORK/private.key"
}

gen_config() {
    local vmess=""
    if [ "$ARGO_ENABLED" = "1" ]; then
        vmess=',
    {
      "type": "vmess", "tag": "vmess-argo", "listen": "127.0.0.1", "listen_port": '"${ARGO_PORT}"',
      "users": [ { "uuid": "'"${UUID}"'", "alterId": 0 } ],
      "transport": { "type": "ws", "path": "/vmess-argo" }
    }'
    fi
    cat > "$WORK/config.json" <<EOF
{
  "log": { "level": "warn" },
  "dns": { "servers": [ { "type": "local", "tag": "local" } ] },
  "inbounds": [
    {
      "type": "vless", "tag": "vless-reality", "listen": "::", "listen_port": ${PORT},
      "users": [ { "uuid": "${UUID}", "flow": "xtls-rprx-vision" } ],
      "tls": {
        "enabled": true, "server_name": "${SNI}",
        "reality": {
          "enabled": true,
          "handshake": { "server": "${SNI}", "server_port": 443 },
          "private_key": "${PRIV_KEY}", "short_id": ["${SHORT_ID}"]
        }
      }
    },
    {
      "type": "hysteria2", "tag": "hy2", "listen": "::", "listen_port": ${PORT},
      "users": [ { "password": "${HY2_PASS}" } ],
      "ignore_client_bandwidth": true,
      "tls": {
        "enabled": true, "alpn": ["h3"],
        "certificate_path": "${WORK}/cert.pem", "key_path": "${WORK}/private.key"
      }
    }${vmess}
  ],
  "outbounds": [ { "type": "direct", "tag": "direct" } ],
  "route": { "default_domain_resolver": { "server": "local", "strategy": "${IP_STRATEGY}" } }
}
EOF
    chmod 600 "$WORK/config.json"
    "$SB_BIN" check -c "$WORK/config.json" || die "配置检查失败"
}

# $1=temp|token|json  $2=域名  $3=密钥
write_argo_run() {
    local mode="$1" domain="$2" auth="$3" tid
    case "$mode" in
        temp)  echo "exec $CF_BIN tunnel --edge-ip-version auto --no-autoupdate --protocol http2 --url http://localhost:${ARGO_PORT} >> $ARGO_LOG 2>&1" ;;
        token) echo "exec $CF_BIN tunnel --edge-ip-version auto --no-autoupdate --protocol http2 run --token '${auth}' >> $ARGO_LOG 2>&1" ;;
        json)
            tid=$(echo "$auth" | sed -E 's/.*"TunnelID" *: *"([^"]+)".*/\1/')
            echo "$auth" > "$WORK/tunnel.json"; chmod 600 "$WORK/tunnel.json"
            printf 'tunnel: %s\ncredentials-file: %s/tunnel.json\nprotocol: http2\ningress:\n  - hostname: %s\n    service: http://localhost:%s\n  - service: http_status:404\n' \
                "$tid" "$WORK" "$domain" "$ARGO_PORT" > "$WORK/tunnel.yml"
            echo "exec $CF_BIN tunnel --edge-ip-version auto --no-autoupdate --config $WORK/tunnel.yml run >> $ARGO_LOG 2>&1" ;;
    esac > "$ARGO_RUN.tmp"
    { echo '#!/bin/bash'; cat "$ARGO_RUN.tmp"; } > "$ARGO_RUN"; rm -f "$ARGO_RUN.tmp"
    chmod 700 "$ARGO_RUN"
}

# mk_service 名称 命令 参数
mk_service() {
    if has_systemd; then
        cat > "/etc/systemd/system/$1.service" <<EOF
[Unit]
Description=$1
After=network.target

[Service]
ExecStart=$2 $3
Restart=on-failure
RestartSec=5
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
EOF
        systemctl daemon-reload; systemctl enable "$1" >/dev/null 2>&1
    elif has_openrc; then
        cat > "/etc/init.d/$1" <<EOF
#!/sbin/openrc-run
command="$2"
command_args="$3"
command_background=true
pidfile="/run/$1.pid"
depend() { need net; }
EOF
        chmod 755 "/etc/init.d/$1"; rc-update add "$1" default >/dev/null 2>&1 || true
    fi
}

svc_restart() {
    if has_systemd; then systemctl restart "$1"
    elif has_openrc; then rc-service "$1" restart >/dev/null 2>&1 || rc-service "$1" start
    elif [ "$1" = "sing-box" ]; then
        pkill -x sing-box 2>/dev/null || true; nohup "$SB_BIN" run -c "$WORK/config.json" >/dev/null 2>&1 &
    else
        pkill -x cloudflared 2>/dev/null || true; nohup bash "$ARGO_RUN" >/dev/null 2>&1 &
    fi
}

restart_argo() { : > "$ARGO_LOG"; svc_restart argo; }

wait_temp_domain() {
    local d="" i
    for i in $(seq 1 40); do
        d=$(grep -oE '[a-z0-9-]+\.trycloudflare\.com' "$ARGO_LOG" 2>/dev/null | head -n1 || true)
        [ -n "$d" ] && break
        sleep 1
    done
    echo "$d"
}

# ================= 输出节点 =================
show_urls() {
    local ip host pin vless hy2 vj
    ip=$(curl -s4 --max-time 5 https://api.ipify.org || curl -s4 --max-time 5 https://ip.sb || true)
    [ -n "$ip" ] || ip=$(curl -s6 --max-time 5 https://api64.ipify.org || echo "你的服务器IP")
    host="$ip"; [[ "$ip" == *:* ]] && host="[$ip]"
    pin=$(openssl x509 -in "$WORK/cert.pem" -noout -fingerprint -sha256 2>/dev/null | cut -d= -f2)

    vless="vless://${UUID}@${host}:${PORT}?encryption=none&flow=xtls-rprx-vision&security=reality&sni=${SNI}&fp=chrome&pbk=${PUB_KEY}&sid=${SHORT_ID}&type=tcp&headerType=none#vless-reality"
    hy2="hysteria2://${HY2_PASS}@${host}:${PORT}/?sni=${SNI}&alpn=h3&insecure=1&pinSHA256=${pin}#hy2"
    {
        echo "$vless"; echo; echo "$hy2"
    } > "$WORK/url.txt"

    echo; green "端口：${PORT}（TCP: vless / UDP: hy2）  SNI：${SNI}"
    echo; green "VLESS-Reality："; echo "$vless"
    echo; green "Hysteria2（已附证书指纹 pinSHA256）："; echo "$hy2"

    if [ "$ARGO_ENABLED" != "1" ]; then
        echo; yellow "VMess-Argo：未安装（体积额度或磁盘空间不足）"
    elif [ -n "$ARGO_DOMAIN" ]; then
        vj=$(printf '{"v":"2","ps":"vmess-argo","add":"%s","port":"443","id":"%s","aid":"0","scy":"auto","net":"ws","type":"none","host":"%s","path":"/vmess-argo","tls":"tls","sni":"%s","alpn":"","fp":"chrome"}' \
             "$CFIP" "$UUID" "$ARGO_DOMAIN" "$ARGO_DOMAIN")
        echo; green "VMess-Argo（$([ "$ARGO_MODE" = temp ] && echo "临时隧道，重启后域名会变，执行 info 刷新" || echo "固定隧道")：${ARGO_DOMAIN}）："
        echo "vmess://$(printf '%s' "$vj" | base64 | tr -d '\n')" | tee -a "$WORK/url.txt"
    else
        echo; yellow "VMess-Argo：暂未获取到隧道域名，稍后执行 info 重试（日志：$ARGO_LOG）"
    fi
    echo; yellow "请放行端口 ${PORT} 的 TCP 和 UDP；节点已保存：$WORK/url.txt"
}

# ================= 子命令 =================
cmd_install() {
    [ "$(uname -s)" = "Linux" ] || die "仅支持 Linux"
    case "$(uname -m)" in
        x86_64|amd64)  ARCH=amd64; CF_ARCH=amd64; UPX_ARCH=amd64 ;;
        aarch64|arm64) ARCH=arm64; CF_ARCH=arm64; UPX_ARCH=arm64 ;;
        armv7*|armv8l) ARCH=armv7; CF_ARCH=arm;   UPX_ARCH=arm ;;
        *) die "不支持的架构：$(uname -m)" ;;
    esac
    local os; os=$( . /etc/os-release 2>/dev/null && echo "${PRETTY_NAME:-$NAME}" || true )
    green "系统：${os:-Linux}  架构：$(uname -m) → ${ARCH}  服务管理：$(has_systemd && echo systemd || { has_openrc && echo OpenRC || echo nohup; })"

    [ -n "$PORT" ] || { PORT=$(( RANDOM % 50000 + 10000 )); yellow "未指定 PORT，随机使用 $PORT"; }
    [[ "$PORT" =~ ^[0-9]+$ ]] && [ "$PORT" -ge 1 ] && [ "$PORT" -le 65535 ] || die "PORT 不合法：$PORT"
    valid_domain "$SNI" || die "SNI 格式不正确：$SNI"
    case "$IP_STRATEGY" in prefer_ipv4|prefer_ipv6|ipv4_only|ipv6_only) ;; *) die "IP_STRATEGY 不合法" ;; esac

    install_deps

    # 清理旧安装，逐个组件重装
    svc_stop_all
    rm -rf "$DL" /etc/systemd/system/argo.service /etc/init.d/argo
    rm -f "$SB_BIN" "$CF_BIN" "$WORK"/{config.json,cert.pem,private.key,state.env,url.txt,argo-run.sh,argo.log,tunnel.json,tunnel.yml}
    mkdir -p "$DL"; chmod 700 "$WORK"
    trap 'rm -rf "$DL"' EXIT

    install_upx
    install_singbox
    ARGO_ENABLED=0; ARGO_MODE=temp; ARGO_DOMAIN=""
    if install_argo; then ARGO_ENABLED=1; fi
    rm -rf "$DL"                                  # UPX 用完即删

    local total; total=$(fsize "$SB_BIN"); [ "$ARGO_ENABLED" = "1" ] && total=$(( total + $(fsize "$CF_BIN") ))
    green "程序合计：$(mb "$total")MB（上限 40MB）"

    UUID="${UUID:-$("$SB_BIN" generate uuid)}"
    HY2_PASS=$(openssl rand -hex 12)
    local kp; kp=$("$SB_BIN" generate reality-keypair)
    PRIV_KEY=$(echo "$kp" | awk '/PrivateKey/{print $2}')
    PUB_KEY=$(echo "$kp" | awk '/PublicKey/{print $2}')
    SHORT_ID=$(openssl rand -hex 4)

    gen_cert; gen_config; save_state
    mk_service sing-box "$SB_BIN" "run -c $WORK/config.json"
    svc_restart sing-box
    if [ "$ARGO_ENABLED" = "1" ]; then
        write_argo_run temp
        mk_service argo /bin/bash "$ARGO_RUN"
        restart_argo
    fi
    sleep 2
    pgrep -x sing-box >/dev/null 2>&1 || die "sing-box 启动失败，请查看：journalctl -u sing-box -e"

    if [ "$ARGO_ENABLED" = "1" ]; then
        yellow "获取 Argo 临时隧道域名..."
        ARGO_DOMAIN=$(wait_temp_domain); save_state
    fi

    # 保存本地管理命令 sb
    if [ -f "$0" ] && [ "${0#/dev/}" = "$0" ]; then [ "$0" -ef "$WORK/sb.sh" ] || cp "$0" "$WORK/sb.sh"; else curl -fsL --max-time 15 -o "$WORK/sb.sh" "$SCRIPT_URL" || true; fi
    if [ -s "$WORK/sb.sh" ]; then printf '#!/bin/bash\nexec bash %s "$@"\n' "$WORK/sb.sh" > /usr/local/bin/sb; chmod 755 /usr/local/bin/sb; fi

    green "========== 安装完成 =========="
    show_urls
    echo; yellow "管理：sb argo | sb SNI_change | sb info | sb uninstall（或 bash <(curl -Ls $SCRIPT_URL) 命令）"
}

svc_stop_all() {
    systemctl stop sing-box argo 2>/dev/null || true
    rc-service sing-box stop 2>/dev/null || true
    rc-service argo stop 2>/dev/null || true
    pkill -x sing-box 2>/dev/null || true
    pkill -x cloudflared 2>/dev/null || true
}

cmd_uninstall() {
    svc_stop_all
    systemctl disable sing-box argo 2>/dev/null || true
    rc-update del sing-box default 2>/dev/null || true
    rc-update del argo default 2>/dev/null || true
    rm -rf "$WORK" /etc/systemd/system/sing-box.service /etc/systemd/system/argo.service \
           /etc/init.d/sing-box /etc/init.d/argo /usr/local/bin/sb
    systemctl daemon-reload 2>/dev/null || true
    green "已卸载"
}

cmd_info() {
    load_state
    if [ "$ARGO_ENABLED" = "1" ] && [ "$ARGO_MODE" = "temp" ]; then
        local d; d=$(grep -oE '[a-z0-9-]+\.trycloudflare\.com' "$ARGO_LOG" 2>/dev/null | tail -n1 || true)
        if [ -n "$d" ] && [ "$d" != "$ARGO_DOMAIN" ]; then ARGO_DOMAIN="$d"; save_state; fi
    fi
    show_urls
}

cmd_argo() {
    load_state
    [ "$ARGO_ENABLED" = "1" ] || die "未安装 argo（安装时体积额度或磁盘空间不足）"
    if [ "$1" = "temp" ]; then
        write_argo_run temp; ARGO_MODE=temp; ARGO_DOMAIN=""
        restart_argo; yellow "获取临时隧道域名..."
        ARGO_DOMAIN=$(wait_temp_domain); save_state
        green "已切换为临时隧道"; show_urls; return
    fi

    local domain="${1:-$IN_ARGO_DOMAIN}" auth="${2:-$IN_ARGO_AUTH}" mode t
    [ -n "$domain" ] || domain=$(ask "请输入 argo 固定隧道域名（如 tunnel.example.com）：")
    [ -n "$auth" ]   || auth=$(ask "请输入 argo 密钥（Token 或 Json 凭据内容）：")
    domain=$(echo "$domain" | sed -E 's#^https?://##; s#/.*$##; s/[[:space:]]//g')
    [ -n "$domain" ] && [ -n "$auth" ] || die "域名和密钥都不能为空"
    if echo "$auth" | grep -q 'TunnelSecret'; then
        mode=json
    else
        t=$(echo "$auth" | grep -oE 'eyJ[A-Za-z0-9=_-]+' | head -n1 || true)   # 兼容粘贴整条安装命令
        [ -n "$t" ] && auth="$t"
        auth=$(echo "$auth" | tr -d '[:space:]'); mode=token
    fi

    write_argo_run "$mode" "$domain" "$auth"
    ARGO_MODE=fixed; ARGO_DOMAIN="$domain"; save_state
    restart_argo; sleep 3
    green "已切换为固定隧道：${domain}"
    [ "$mode" = "token" ] && yellow "Token 方式请在 Cloudflare Zero Trust → Tunnels → Public Hostname 把 ${domain} 的服务设为 HTTP localhost:${ARGO_PORT}"
    show_urls
}

cmd_sni() {
    load_state
    local new="${1:-}"
    [ -n "$new" ] || new=$(ask "请输入新的 SNI（当前 ${SNI}）：")
    new=$(echo "$new" | sed -E 's#^https?://##; s#/.*$##; s/[[:space:]]//g')
    valid_domain "$new" || die "SNI 格式不正确：$new"
    SNI="$new"
    gen_cert; gen_config; save_state
    svc_restart sing-box; sleep 1
    green "SNI 已更换为：${SNI}（vless + hy2 已同步，请使用新链接）"
    show_urls
}

# ================= 入口 =================
case "$(echo "${1:-install}" | tr 'A-Z' 'a-z')" in
    install)   cmd_install ;;
    argo)      shift || true; cmd_argo "$@" ;;
    sni_change|snichange|sni) shift || true; cmd_sni "$@" ;;
    info)      cmd_info ;;
    uninstall) cmd_uninstall ;;
    *) die "未知命令：$1（可用：install | argo | SNI_change | info | uninstall）" ;;
esac
