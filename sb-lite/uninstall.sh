#!/usr/bin/env bash
# sb-lite 卸载脚本
#
#   bash uninstall.sh            停止并移除服务，保留配置与软件包
#   bash uninstall.sh --purge    连配置、凭据、软件包、APT 源一起删掉

set -Eeuo pipefail

SB_DIR="/etc/sing-box"
UNIT="/etc/systemd/system/sing-box.service"
INFO_FILE="/root/sing-box-info.txt"

PURGE=0
while [ $# -gt 0 ]; do
  case "$1" in
    --purge) PURGE=1; shift ;;
    -h|--help)
      sed -n '2,6p' "$0" | sed 's/^# \{0,1\}//'
      exit 0 ;;
    *) echo "未知参数: $1" >&2; exit 1 ;;
  esac
done

[ "$(id -u)" -eq 0 ] || { echo "需要 root 权限运行" >&2; exit 1; }

info() { printf '[*] %s\n' "$*"; }
warn() { printf '[!] %s\n' "$*"; }

info "停止并禁用 sing-box"
systemctl stop sing-box 2>/dev/null || true
systemctl disable sing-box 2>/dev/null || true

info "移除 sb-lite 的 systemd 单元"
if [ -f "$UNIT" ]; then
  rm -f "$UNIT"
fi

# 若安装时备份过其它单元，恢复最近一份
RESTORE="$(ls -1t "$UNIT".bak.* 2>/dev/null | head -n1 || true)"
if [ -n "$RESTORE" ]; then
  mv "$RESTORE" "$UNIT"
  warn "已恢复原有 systemd 单元：$UNIT"
fi

systemctl daemon-reload

if [ "$PURGE" -eq 1 ]; then
  info "清理配置与凭据"
  rm -rf "$SB_DIR"
  rm -f "$INFO_FILE"

  info "移除 APT 源并卸载软件包"
  rm -f /etc/apt/sources.list.d/sagernet.sources
  rm -f /etc/apt/keyrings/sagernet.asc
  if command -v sing-box >/dev/null 2>&1; then
    DEBIAN_FRONTEND=noninteractive apt-get purge -y sing-box || true
  fi
  apt-get autoremove -y >/dev/null 2>&1 || true
  info "已彻底卸载"
else
  info "已停止服务，配置保留在 $SB_DIR"
  warn "想彻底清除请加 --purge"
fi
