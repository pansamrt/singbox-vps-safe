#!/usr/bin/env bash
# vps-check.sh —— Debian / Ubuntu VPS 一键巡检（只读）  v1.3
#
# 用法:
#   bash vps-check.sh              # 彩色输出
#   bash vps-check.sh --no-color   # 纯文本（贴日志 / 截图用）
#   bash vps-check.sh --version    # 只打印版本号
#
# 退出码:
#   0 = 全部正常
#   1 = 有警告（可继续运行，建议处理）
#   2 = 有严重问题（apt 损坏 / 失败单元 / 磁盘告急）
#
# 本脚本不修改任何系统状态，所有检查都是读取式。
#
# 变更记录:
#   v1.1  磁盘可用空间人类可读；服务告警降噪；去掉 sshd 重复项；
#         journal 只显示大小；启动耗时去掉前缀
#   v1.2  增加版本常量与启动横幅；结论行附带版本号；支持 --version
#   v1.3  修复版本号被 /etc/os-release 的 VERSION 覆盖（改用 VC_VER + 子 shell 读取）；
#         启动耗时超过 1 分钟时给出告警

set -uo pipefail

VC_VER="1.3"

NOCOLOR=0
for arg in "$@"; do
  case "$arg" in
    --no-color) NOCOLOR=1 ;;
    --version|-V) printf 'vps-check v%s\n' "$VC_VER"; exit 0 ;;
  esac
done

if [ "$NOCOLOR" -eq 0 ] && [ -t 1 ]; then
  R=$'\033[31m'; G=$'\033[32m'; Y=$'\033[33m'; B=$'\033[1m'; D=$'\033[2m'; N=$'\033[0m'
else
  R=""; G=""; Y=""; B=""; D=""; N=""
fi

WARNINGS=0
CRITICALS=0

section() { printf '\n%s== %s ==%s\n' "$B" "$*" "$N"; }
ok()   { printf '  %sOK%s   %s\n' "$G" "$N" "$*"; }
warn() { printf '  %sWARN%s %s\n' "$Y" "$N" "$*"; WARNINGS=$((WARNINGS + 1)); }
crit() { printf '  %sFAIL%s %s\n' "$R" "$N" "$*"; CRITICALS=$((CRITICALS + 1)); }
inf()  { printf '  %s-    %s%s\n' "$D" "$*" "$N"; }

printf '%s== vps-check v%s · %s · %s ==%s\n' \
  "$B" "$VC_VER" "$(hostname 2>/dev/null || echo unknown)" "$(date '+%F %T')" "$N"

# ---------------------------------------------------------------- 系统
section "系统"
inf "主机名  : $(hostname 2>/dev/null || echo unknown)"
if [ -r /etc/os-release ]; then
  # 在子 shell 里读取，避免 os-release 的 VERSION/NAME 等变量污染本脚本
  OS_PRETTY="$(
    # shellcheck disable=SC1091
    . /etc/os-release
    printf '%s' "${PRETTY_NAME:-unknown}"
  )"
  inf "发行版  : ${OS_PRETTY:-unknown}"
fi
inf "运行时长: $(uptime -p 2>/dev/null | sed 's/^up //' || echo unknown)"
of="$(systemd-analyze 2>/dev/null | head -n1 | sed 's/^Startup finished in //')"
if [ -n "$of" ]; then
  inf "启动耗时: $of"
  case "$of" in
    *min*) warn "启动耗时偏长（$of）—— 用 systemd-analyze blame 定位" ;;
  esac
fi
inf "执行用户: $(id -un 2>/dev/null) (uid=$(id -u 2>/dev/null))"
if [ "$(id -u)" -ne 0 ]; then
  warn "非 root 运行：needrestart / journal 等检查可能不完整"
fi

# ---------------------------------------------------------------- 内核
section "内核"
KERNEL="$(uname -r)"
inf "运行内核: $KERNEL"

KPKG=""
if command -v dpkg >/dev/null 2>&1; then
  KPKG="$(dpkg -S "/boot/vmlinuz-$KERNEL" 2>/dev/null | awk -F': ' 'NR==1{print $1}')"
fi
if [ -n "$KPKG" ]; then
  inf "安装包  : $KPKG"
else
  inf "安装包  : 未由 dpkg 管理（手工或第三方编译内核）"
fi

case "$KPKG$KERNEL" in
  *joeyblog*|*bbrv3*|*bbrplus*|*xanmod*)
    warn "第三方内核：不随 apt 更新，安全补丁需自行跟进" ;;
esac

if [ -d "/usr/src/linux-headers-$KERNEL" ]; then
  ok "headers 匹配：/usr/src/linux-headers-$KERNEL"
else
  warn "headers 缺失：编译内核模块会失败（apt install linux-headers-$KERNEL）"
fi

NK="$(ls -1 /boot/vmlinuz-* 2>/dev/null | wc -l)"
inf "已装内核: ${NK} 个"

# ---------------------------------------------------------------- 启动项
section "GRUB 默认启动项"
if [ -r /boot/grub/grub.cfg ]; then
  SAVED="$(grub-editenv list 2>/dev/null | sed -n 's/^saved_entry=//p')"
  DEFPATH=""

  if [ -n "$SAVED" ] && printf '%s' "$SAVED" | grep -q '[^0-9>]'; then
    TITLE="${SAVED##*>}"
    inf "GRUB_DEFAULT=saved（saved_entry=$TITLE）"
    DEFPATH="$(awk -v t="$TITLE" '
      index($0, "menuentry ") { inb = (index($0, t) > 0) }
      inb && /vmlinuz-/ { for (i = 1; i <= NF; i++) if ($i ~ /\/vmlinuz-/) { print $i; exit } }
    ' /boot/grub/grub.cfg)"
  elif [ -n "$SAVED" ]; then
    inf "saved_entry 为索引形式（$SAVED），跳过内核比对"
  fi

  if [ -z "$DEFPATH" ]; then
    DEFPATH="$(awk '
      /^menuentry / { n++ }
      n == 1 && /vmlinuz-/ { for (i = 1; i <= NF; i++) if ($i ~ /\/vmlinuz-/) { print $i; exit } }
    ' /boot/grub/grub.cfg)"
  fi

  if [ -n "$DEFPATH" ]; then
    DEFK="$(basename "$DEFPATH" | sed 's/^vmlinuz-//')"
    inf "默认内核: $DEFK"
    if [ "$DEFK" = "$KERNEL" ]; then
      ok "默认启动项与运行内核一致"
    else
      warn "默认项与运行内核不一致：下次重启会切换到 $DEFK"
    fi
  else
    warn "无法解析 GRUB 默认项，请开机时人工确认"
  fi

  TO="$(sed -n 's/^GRUB_TIMEOUT=//p' /etc/default/grub 2>/dev/null | tail -n1)"
  if [ "${TO:-}" = "0" ]; then
    warn "GRUB_TIMEOUT=0：开机无法手动选择内核，起不来时只能靠控制台"
  elif [ -n "${TO:-}" ]; then
    inf "GRUB_TIMEOUT=$TO"
  fi
else
  warn "/boot/grub/grub.cfg 不可读，跳过启动项检查"
fi

# ---------------------------------------------------------------- 重启与服务
section "重启与服务"
if [ -f /var/run/reboot-required ]; then
  RP="$(tr '\n' ' ' < /var/run/reboot-required.pkgs 2>/dev/null)"
  warn "系统要求重启${RP:+（$RP）}"
else
  ok "无需重启"
fi

if command -v needrestart >/dev/null 2>&1; then
  NR="$(needrestart -b 2>/dev/null || true)"
  KSTA="$(printf '%s\n' "$NR" | sed -n 's/^NEEDRESTART-KSTA: //p' | head -n1)"
  case "${KSTA:-}" in
    1) ok "内核状态：最新（KSTA=1）" ;;
    2) warn "内核状态：已装新内核未运行（KSTA=2），需重启" ;;
    "") inf "内核状态：无法判定" ;;
    *) inf "内核状态：KSTA=$KSTA" ;;
  esac
  SVCS="$(printf '%s\n' "$NR" | sed -n 's/^NEEDRESTART-SVC: //p' | tr '\n' ' ')"
  if [ -n "$SVCS" ]; then
    warn "待重启服务：$SVCS"
  else
    ok "无待重启服务"
  fi
else
  inf "needrestart 未安装（apt install needrestart 后可检查服务重启）"
fi

FAILED="$(systemctl --failed --no-legend --plain 2>/dev/null | awk '{print $1}' | tr '\n' ' ')"
if [ -n "${FAILED// /}" ]; then
  crit "失败单元：$FAILED"
else
  ok "无失败单元"
fi

# ---------------------------------------------------------------- 磁盘
section "磁盘"
check_fs() {
  local mnt="$1" line pct avail avail_h
  line="$(df -P "$mnt" 2>/dev/null | awk 'NR==2{print}')"
  [ -n "$line" ] || return 0
  pct="$(printf '%s\n' "$line" | awk '{print $5}' | tr -d '%')"
  avail="$(printf '%s\n' "$line" | awk '{print $4}')"
  avail_h="$(df -h "$mnt" 2>/dev/null | awk 'NR==2{print $4}')"
  inf "$mnt 可用 ${avail_h:-$avail}，已用 ${pct}%"
  if [ "$pct" -ge 95 ]; then
    crit "$mnt 空间告急（${pct}%）"
  elif [ "$pct" -ge 85 ]; then
    warn "$mnt 空间偏高（${pct}%）"
  fi
}
check_fs /
if mountpoint -q /boot 2>/dev/null; then
  check_fs /boot
  BOOTAVAIL="$(df -P /boot 2>/dev/null | awk 'NR==2{print $4}')"
  if [ -n "$BOOTAVAIL" ] && [ "$BOOTAVAIL" -lt 307200 ]; then
    warn "/boot 可用不足 300MB，内核升级可能失败"
  fi
fi
ROOTAVAIL="$(df -P / 2>/dev/null | awk 'NR==2{print $4}')"
if [ -n "$ROOTAVAIL" ] && [ "$ROOTAVAIL" -lt 524288 ]; then
  warn "根分区可用不足 500MB，大包升级（如内核）可能失败"
fi

# ---------------------------------------------------------------- 日志
section "日志"
if command -v journalctl >/dev/null 2>&1; then
  JU_RAW="$(journalctl --disk-usage 2>/dev/null | tr -d '\n')"
  JU="$(printf '%s' "$JU_RAW" | sed -n 's/.*take up \([0-9.]*[KMG]\).*/\1/p')"
  inf "journal 占用：${JU:-${JU_RAW:-未知}}"
  MAXU="$(grep -hE '^[[:space:]]*SystemMaxUse=' /etc/systemd/journald.conf /etc/systemd/journald.conf.d/*.conf 2>/dev/null | head -n1 | cut -d= -f2 | tr -d ' ')"
  if [ -n "$MAXU" ]; then
    ok "已设上限：SystemMaxUse=$MAXU"
  else
    warn "未设 journal 上限（建议 SystemMaxUse=200M）"
  fi
else
  inf "无 journalctl"
fi

# ---------------------------------------------------------------- BBR
section "BBR"
CC="$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo unknown)"
QD="$(sysctl -n net.core.default_qdisc 2>/dev/null || echo unknown)"
inf "拥塞控制=$CC  队列算法=$QD"
case "$CC" in
  *bbr*) ok "BBR 生效" ;;
  *) warn "未启用 BBR（当前 $CC）" ;;
esac
case "$QD" in
  fq|fq_codel) ok "队列算法合理" ;;
  *) warn "建议设置 net.core.default_qdisc=fq（当前 $QD）" ;;
esac

# ---------------------------------------------------------------- 软件包
section "软件包"
AUD="$(dpkg --audit 2>/dev/null | grep -vE '^[[:space:]]*$' | head -n3)"
if [ -n "$AUD" ]; then
  crit "存在损坏/半配置包，先执行 apt --fix-broken install"
else
  ok "dpkg 状态正常"
fi

if UP="$(apt-get -s full-upgrade 2>/dev/null | awk '/^Inst /{c++} END{print c+0}')"; then
  if [ "${UP:-0}" -gt 0 ]; then
    warn "$UP 个可升级包（apt list --upgradable 查看）"
  else
    ok "无待升级包"
  fi
else
  inf "无法获取升级信息（APT 列表可能未同步）"
fi

# ---------------------------------------------------------------- 服务
section "关键服务"
FOUND=0
for s in sing-box xray v2ray hysteria-server tuic-server nftables fail2ban ssh; do
  if [ -f "/lib/systemd/system/$s.service" ] || [ -f "/etc/systemd/system/$s.service" ] \
     || [ -f "/usr/lib/systemd/system/$s.service" ]; then
    FOUND=1
    st="$(systemctl is-active "$s.service" 2>/dev/null || true)"
    en="$(systemctl is-enabled "$s.service" 2>/dev/null || true)"
    case "$st:$en" in
      active:*)  ok   "$s: active（$en）" ;;
      *:enabled) warn "$s: ${st:-unknown}（$en）" ;;
      *)         inf  "$s: ${st:-unknown}（$en）" ;;
    esac
  fi
done
[ "$FOUND" -eq 0 ] && inf "未发现常见代理/防火墙服务单元"

# ---------------------------------------------------------------- 结论
printf '\n%s== 结论 ==%s\n' "$B" "$N"
if [ "$CRITICALS" -gt 0 ]; then
  printf '  %s严重 %d 项，警告 %d 项 —— 需要处理   [v%s]%s\n' \
    "$R" "$CRITICALS" "$WARNINGS" "$VC_VER" "$N"
  exit 2
elif [ "$WARNINGS" -gt 0 ]; then
  printf '  %s警告 %d 项 —— 可继续运行，建议排期处理   [v%s]%s\n' \
    "$Y" "$WARNINGS" "$VC_VER" "$N"
  exit 1
else
  printf '  %s全部正常   [v%s]%s\n' "$G" "$VC_VER" "$N"
  exit 0
fi
