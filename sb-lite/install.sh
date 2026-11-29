#!/usr/bin/env bash
# sb-lite —— 精简、可审计的 sing-box 服务端安装脚本
# 只做两件事：VLESS-Reality-Vision (TCP) + Hysteria2 (QUIC)
#
# 设计原则（对上游"一键脚本"的取舍）：
#   1. 只从官方来源取东西：sing-box 官方 APT 源（GPG 签名校验）；
#   2. 没有 --insecure、没有 curl | bash、没有预编译二进制；
#   3. 默认非交互、可重复执行，所有秘密本地生成；
#   4. 装完自检，配置不合法就不动正在运行的服务。
#
# 用法：bash install.sh --help

set -Eeuo pipefail

SCRIPT_VERSION="1.0.0"

# ---------------------------------------------------------------- 默认参数
VLESS_PORT=443
HY2_PORT=8443
SNI="www.microsoft.com"
NODE_NAME="node"
SERVER_IP=""
ENABLE_HY2=1
FORCE=0
DRY_RUN=0

SB_DIR="/etc/sing-box"
UNIT="/etc/systemd/system/sing-box.service"
INFO_FILE="/root/sing-box-info.txt"

# ---------------------------------------------------------------- 输出
if [ -t 1 ]; then
  C_RED=$'\033[31m'; C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'; C_DIM=$'\033[2m'; C_OFF=$'\033[0m'
else
  C_RED=""; C_GREEN=""; C_YELLOW=""; C_DIM=""; C_OFF=""
fi

info() { printf '%s[*]%s %s\n' "$C_GREEN" "$C_OFF" "$*"; }
warn() { printf '%s[!]%s %s\n' "$C_YELLOW" "$C_OFF" "$*"; }
die()  { printf '%s[x]%s %s\n' "$C_RED" "$C_OFF" "$*" >&2; exit 1; }
step() { printf '\n%s==> %s%s\n' "$C_DIM" "$*" "$C_OFF"; }

usage() {
  cat <<'USAGE'
sb-lite —— 精简的 sing-box 服务端安装脚本

用法:
  bash install.sh [选项]

选项:
  --vless-port <端口>   VLESS-Reality 监听端口（默认 443）
  --hy2-port <端口>     Hysteria2 监听端口，UDP（默认 8443）
  --sni <域名>          Reality 握手/伪装域名（默认 www.microsoft.com）
  --name <名称>         节点名称，出现在分享链接里（默认 node）
  --ip <公网IP>         覆盖自动探测的公网 IP（IPv6-only 机器建议手动指定）
  --no-hy2              只装 VLESS-Reality，不装 Hysteria2
  --force               忽略端口占用 / 已有安装的检查
  --dry-run             只生成并打印客户端配置，不改动系统（需要已装 sing-box）
  -h, --help            显示本帮助

不做什么:
  * 不安装任何预编译二进制，也不执行任何远程脚本
  * 不修改 SSH、不改 /etc/hosts、不装 cron、不动 resolv.conf
  * 不自动开防火墙，装完会提示你自己放行端口
USAGE
}

# ---------------------------------------------------------------- 参数解析
while [ $# -gt 0 ]; do
  case "$1" in
    --vless-port) VLESS_PORT="${2:-}"; shift 2 ;;
    --hy2-port)   HY2_PORT="${2:-}";   shift 2 ;;
    --sni)        SNI="${2:-}";        shift 2 ;;
    --name)       NODE_NAME="${2:-}";  shift 2 ;;
    --ip)         SERVER_IP="${2:-}";  shift 2 ;;
    --no-hy2)     ENABLE_HY2=0;        shift ;;
    --force)      FORCE=1;             shift ;;
    --dry-run)    DRY_RUN=1;           shift ;;
    -h|--help)    usage; exit 0 ;;
    *) die "未知参数: $1（用 --help 查看用法）" ;;
  esac
done

# ---------------------------------------------------------------- 基础检查
if [ "$DRY_RUN" -eq 0 ] && [ "$(id -u)" -ne 0 ]; then
  die "需要 root 权限运行"
fi

for p in "$VLESS_PORT" "$HY2_PORT"; do
  case "$p" in
    ''|*[!0-9]*) die "端口必须是数字: '$p'" ;;
  esac
  [ "$p" -ge 1 ] && [ "$p" -le 65535 ] || die "端口超出范围: $p"
done
[ "$ENABLE_HY2" -eq 1 ] && [ "$VLESS_PORT" -eq "$HY2_PORT" ] && \
  die "VLESS 和 Hysteria2 不能使用同一个端口"

case "$SNI" in
  *[!a-zA-Z0-9.-]*) die "SNI 只允许字母、数字、点和横线: '$SNI'" ;;
esac
[ -n "$SNI" ] || die "SNI 不能为空"

case "$NODE_NAME" in
  *[!a-zA-Z0-9._-]*) die "节点名称只允许字母、数字、点、下划线、横线: '$NODE_NAME'" ;;
esac

case "$(uname -m)" in
  x86_64|amd64)  ARCH="amd64" ;;
  aarch64|arm64) ARCH="arm64" ;;
  *) die "不支持的架构: $(uname -m)（本脚本只覆盖 amd64 / arm64）" ;;
esac

command -v apt-get >/dev/null 2>&1 || die "本脚本只支持 Debian / Ubuntu 系（需要 apt-get）"
info "架构 $ARCH，脚本版本 $SCRIPT_VERSION，sing-box 未就绪时自动安装"

# 正式运行时写 /etc/sing-box；--dry-run 写临时目录，绝不触碰系统
if [ "$DRY_RUN" -eq 1 ]; then
  WORKDIR="$(mktemp -d)"
else
  WORKDIR="$SB_DIR"
fi
CONF="$WORKDIR/config.json"
CERT="$WORKDIR/cert.pem"
KEY="$WORKDIR/key.pem"

# ---------------------------------------------------------------- 工具函数
port_in_use() {
  local p="$1"
  if command -v ss >/dev/null 2>&1; then
    ss -Hltnu "sport = :$p" 2>/dev/null | grep -q . && return 0
    ss -ltnu 2>/dev/null | grep -Eq "[.:]$p[[:space:]]" && return 0
    return 1
  fi
  return 1
}

version_ge() {  # version_ge A B  ->  A >= B
  [ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -n1)" = "$2" ]
}

detect_ip() {
  [ -n "$SERVER_IP" ] && return 0
  SERVER_IP="$(ip -4 route get 1.1.1.1 2>/dev/null \
    | awk '{for (i=1;i<=NF;i++) if ($i=="src") {print $(i+1); exit}}')" || true
  if [ -z "$SERVER_IP" ]; then
    SERVER_IP="$(hostname -I 2>/dev/null | awk '{print $1}')" || true
  fi
  [ -n "$SERVER_IP" ] || die "无法自动探测公网 IP，请用 --ip 手动指定"
}

# ---------------------------------------------------------------- 安装依赖
export DEBIAN_FRONTEND=noninteractive
if [ "$DRY_RUN" -eq 0 ]; then
  step "安装基础依赖"
  apt-get update -qq
  apt-get install -y --no-install-recommends ca-certificates curl openssl iproute2 >/dev/null
  info "依赖就绪"
fi

# ---------------------------------------------------------------- 安装内核
if [ "$DRY_RUN" -eq 0 ]; then
  step "安装 sing-box（官方 APT 源，GPG 校验）"
fi
if command -v sing-box >/dev/null 2>&1; then
  info "已检测到 sing-box，跳过安装"
elif [ "$DRY_RUN" -eq 1 ]; then
  die "--dry-run 需要本机已安装 sing-box（用于生成密钥和校验配置）"
else
  install -d -m 0755 /etc/apt/keyrings
  curl -fsSL --proto '=https' --tlsv1.2 \
    https://sing-box.app/gpg.key -o /etc/apt/keyrings/sagernet.asc \
    || die "下载 APT 签名公钥失败"
  chmod 0644 /etc/apt/keyrings/sagernet.asc

  cat >/etc/apt/sources.list.d/sagernet.sources <<'EOF'
Types: deb
URIs: https://deb.sagernet.org/
Suites: *
Components: *
Enabled: yes
Signed-By: /etc/apt/keyrings/sagernet.asc
EOF

  apt-get update -qq || die "更新 APT 索引失败"
  apt-get install -y sing-box || die "安装 sing-box 失败"
fi

command -v sing-box >/dev/null 2>&1 || die "sing-box 未安装成功"
SB_VER="$(sing-box version 2>/dev/null | sed -n 's/^sing-box version \([0-9][0-9.]*\).*/\1/p' | head -n1)"
[ -n "$SB_VER" ] || SB_VER="0.0.0"
info "sing-box 版本 $SB_VER"
version_ge "$SB_VER" "1.11.0" || die "sing-box 版本过低（需要 >= 1.11），请先升级：apt-get install --only-upgrade sing-box"

# ---------------------------------------------------------------- 冲突检查
step "检查端口与已有配置"
if [ "$FORCE" -eq 0 ] && [ "$DRY_RUN" -eq 0 ]; then
  for p in "$VLESS_PORT" ${ENABLE_HY2:+$HY2_PORT}; do
    [ -z "$p" ] && continue
    if port_in_use "$p"; then
      ss -ltnup 2>/dev/null | grep -E "[.:]$p[[:space:]]" | head -n3 || true
      die "端口 $p 已被占用，换端口或加 --force（加 --force 只跳过检查，不会解决冲突）"
    fi
  done
fi

if [ -f "$CONF" ] && [ "$DRY_RUN" -eq 0 ]; then
  BAK="$CONF.bak.$(date +%Y%m%d%H%M%S)"
  cp -a "$CONF" "$BAK"
  warn "已存在配置，已备份到 $BAK"
fi

# ---------------------------------------------------------------- 生成密钥
step "本地生成凭据"
UUID="$(cat /proc/sys/kernel/random/uuid)"
KEYPAIR="$(sing-box generate reality-keypair 2>/dev/null || true)"
PRIV="$(printf '%s\n' "$KEYPAIR" | awk -F'[[:space:]:]+' '/PrivateKey/{print $2}')"
PUB="$(printf '%s\n' "$KEYPAIR"  | awk -F'[[:space:]:]+' '/PublicKey/{print $2}')"
[ -n "$PRIV" ] && [ -n "$PUB" ] || die "生成 Reality 密钥对失败（sing-box generate reality-keypair）"
SID="$(sing-box generate rand --hex 8 2>/dev/null || true)"
[ -n "$SID" ] || die "生成 short_id 失败"
HY2_PASS="$(openssl rand -hex 16)"

mkdir -p "$WORKDIR"
chmod 0700 "$WORKDIR"

# Hysteria2 用自签证书；客户端必须 insecure=1 或做证书固定
openssl ecparam -genkey -name prime256v1 -noout -out "$KEY" 2>/dev/null
openssl req -new -x509 -days 3650 -sha256 -key "$KEY" -out "$CERT" -subj "/CN=$SNI" 2>/dev/null
chmod 0600 "$KEY" "$CERT"
info "凭据已生成"

# ---------------------------------------------------------------- 写配置
step "生成配置 $CONF"

vless_json() {
  cat <<EOF
    {
      "type": "vless",
      "tag": "vless-in",
      "listen": "::",
      "listen_port": ${VLESS_PORT},
      "users": [
        { "name": "${NODE_NAME}", "uuid": "${UUID}", "flow": "xtls-rprx-vision" }
      ],
      "tls": {
        "enabled": true,
        "server_name": "${SNI}",
        "reality": {
          "enabled": true,
          "handshake": { "server": "${SNI}", "server_port": 443 },
          "private_key": "${PRIV}",
          "short_id": [ "${SID}" ]
        }
      }
    }
EOF
}

hy2_json() {
  cat <<EOF
    {
      "type": "hysteria2",
      "tag": "hy2-in",
      "listen": "::",
      "listen_port": ${HY2_PORT},
      "users": [
        { "name": "${NODE_NAME}", "password": "${HY2_PASS}" }
      ],
      "tls": {
        "enabled": true,
        "server_name": "${SNI}",
        "certificate_path": "${CERT}",
        "key_path": "${KEY}"
      }
    }
EOF
}

BLOCKS=("$(vless_json)")
if [ "$ENABLE_HY2" -eq 1 ]; then
  BLOCKS+=("$(hy2_json)")
fi

INBOUNDS=""
for i in "${!BLOCKS[@]}"; do
  [ "$i" -gt 0 ] && INBOUNDS+=$',\n'
  INBOUNDS+="${BLOCKS[$i]}"
done

{
  printf '{\n'
  printf '  "log": { "level": "warn", "timestamp": true },\n'
  printf '  "inbounds": [\n%s\n  ],\n' "$INBOUNDS"
  printf '  "outbounds": [ { "type": "direct", "tag": "direct" } ]\n'
  printf '}\n'
} > "$CONF"
chmod 0600 "$CONF"

# ---------------------------------------------------------------- 自检
step "校验配置"
if ! OUT="$(sing-box check -c "$CONF" 2>&1)"; then
  printf '%s\n' "$OUT" >&2
  die "配置校验失败，未改动正在运行的服务（配置留在 $CONF 供排查）"
fi
info "配置合法"

# ---------------------------------------------------------------- systemd
if [ "$DRY_RUN" -eq 0 ]; then
[ -x /usr/bin/sing-box ] || die "内核不在 /usr/bin/sing-box，请确认安装方式（本脚本的 systemd 单元依赖此路径）"
step "写入 systemd 服务"
if [ -f "$UNIT" ]; then
  cp -a "$UNIT" "$UNIT.bak.$(date +%Y%m%d%H%M%S)"
fi

cat > "$UNIT" <<'EOF'
[Unit]
Description=sing-box service (sb-lite)
Documentation=https://sing-box.sagernet.org
After=network.target nss-lookup.target

[Service]
Type=simple
User=root
ExecStart=/usr/bin/sing-box run -c /etc/sing-box/config.json
ExecReload=/bin/kill -HUP $MAINPID
Restart=on-failure
RestartSec=10
LimitNOFILE=infinity

# --- 加固 ---
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectSystem=full
ProtectKernelTunables=true
ProtectControlGroups=true
RestrictSUIDSGID=true
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX AF_NETLINK

[Install]
WantedBy=multi-user.target
EOF
chmod 0644 "$UNIT"

systemctl daemon-reload
systemctl enable sing-box >/dev/null 2>&1 || true
systemctl restart sing-box || true
sleep 2

if ! systemctl is-active --quiet sing-box; then
  journalctl -u sing-box -n 30 --no-pager || true
  die "sing-box 启动失败，请看上面的日志"
fi
info "sing-box 已运行"
fi

# ---------------------------------------------------------------- dry-run 出口
if [ "$DRY_RUN" -eq 1 ]; then
  # 只输出配置本体，便于 CI 用 `sing-box check` 校验
  cat "$CONF"
  exit 0
fi

# ---------------------------------------------------------------- 输出
detect_ip

VLESS_LINK="vless://${UUID}@${SERVER_IP}:${VLESS_PORT}?encryption=none&flow=xtls-rprx-vision&security=reality&sni=${SNI}&fp=chrome&pbk=${PUB}&sid=${SID}&type=tcp&headerType=none#${NODE_NAME}-reality"
HY2_LINK=""
if [ "$ENABLE_HY2" -eq 1 ]; then
  HY2_LINK="hysteria2://${HY2_PASS}@${SERVER_IP}:${HY2_PORT}/?sni=${SNI}&insecure=1#${NODE_NAME}-hy2"
fi

{
  printf '节点名称: %s\n' "$NODE_NAME"
  printf '服务器:   %s\n' "$SERVER_IP"
  printf 'SNI:      %s\n' "$SNI"
  printf 'UUID:     %s\n' "$UUID"
  printf 'Reality公钥: %s\n' "$PUB"
  printf 'Reality shortId: %s\n' "$SID"
  if [ "$ENABLE_HY2" -eq 1 ]; then
    printf 'Hysteria2 密码: %s\n' "$HY2_PASS"
  fi
  printf '\nVLESS 分享链接:\n%s\n' "$VLESS_LINK"
  if [ -n "$HY2_LINK" ]; then
    printf '\nHysteria2 分享链接:\n%s\n' "$HY2_LINK"
  fi
  printf '\n配置文件: %s\n' "$CONF"
  printf '服务管理: systemctl {status|restart|stop} sing-box\n'
  printf '日志查看: journalctl -u sing-box -f --output cat\n'
} | tee "$INFO_FILE"
chmod 0600 "$INFO_FILE"

step "还需要你自己做的事"
if [ "$ENABLE_HY2" -eq 1 ]; then
  warn "1) 放行端口：${VLESS_PORT}/tcp 和 ${HY2_PORT}/udp"
else
  warn "1) 放行端口：${VLESS_PORT}/tcp"
fi
warn "   云厂商安全组 + 本机防火墙都要放行（本脚本不改 iptables/ufw）"
warn "2) 确认没有别的程序占用端口 ${VLESS_PORT}（nginx/caddy 等）"
warn "3) 节点信息已保存到 $INFO_FILE（权限 600），别提交到 Git"
warn "4) Hysteria2 用的是自签证书，客户端里保持 insecure=1"
printf '\n'
info "完成。把上面的分享链接导入 PassWall / SFA / v2rayN 即可。"
