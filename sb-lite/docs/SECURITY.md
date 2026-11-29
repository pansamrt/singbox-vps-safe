# 安全说明

## 威胁模型

本脚本假设：

- 目标机器是**你自己控制的 VPS**，初始状态干净（没有跑着别的一键脚本）；
- 攻击者可能位于**你的 VPS 到互联网之间**（能劫持 DNS、能对未校验 TLS 的连接做中间人）；
- 你不希望安装过程引入**无法审计的二进制**或**运行时拉取的第三方代码**。

不假设：能抵御 VPS 已经被入侵、或云厂商本身作恶。

## 设计约束

| 约束 | 实现 |
|---|---|
| 只从官方渠道取二进制 | `deb.sagernet.org` APT 源，apt 自身做 GPG 校验 |
| 任何下载都校验 TLS | `curl --proto '=https' --tlsv1.2`，脚本内**没有** `-k` / `--insecure` |
| 不执行远程代码 | 没有 `curl \| bash`、没有运行时 `bash <(curl ...)` |
| 不带预编译二进制 | 仓库里没有任何二进制文件 |
| 秘密本地生成 | UUID 取 `/proc/sys/kernel/random/uuid`；Reality 密钥对用 `sing-box generate`；Hysteria2 密码用 `openssl rand -hex` |
| 最小权限 | 配置目录 700，配置与证书 600，信息文件 600 |
| 失败即停 | `set -Eeuo pipefail`；`sing-box check` 不通过就不重启服务 |
| 不越界改系统 | 不碰 SSH、`/etc/hosts`、`resolv.conf`、`iptables`、`cron` |

## 对 yonggekkk/sing-box-yg 的审计摘要

审计对象：`sb.sh`，148,778 字节，4,469 行，blob SHA `b894e97256e4c2fe3294d31ad5290fd5863bd91c`（main 分支，2026-11 抓取）。方法：全文静态阅读。

**结论：未发现窃取节点、回连作者服务器或远程控制的行为。** 存在以下供应链与默认配置问题：

### P0 — 关闭 TLS 校验后以 root 执行

```bash
# 第 3827 行
curl -L -o /usr/bin/sb --retry 2 --insecure https://raw.githubusercontent.com/.../sb.sh
# 第 4155 行
curl -L -o /etc/s-box/sbwpph --retry 2 --insecure https://raw.githubusercontent.com/.../sbwpph_$cpu
```

`--insecure` 使链路上任意一环都能替换这两个文件，而它们随后以 root 身份运行。这是唯一一处**无需作者配合即可被利用**的缺陷。

### P1 — 无法验证的预编译二进制

`sbwpph_amd64` / `sbwpph_arm64` 各约 24MB，仓库内无源码、无校验和、无签名。由其启动参数（`-b 127.0.0.1:$port -4 --endpoint 162.159.192.1:2408`，第 4221 行）判断，几乎可以确定是开源项目 `warp-plus` 的重新打包，但无法证明未被修改。它常驻运行且权限高于 sing-box 本身。

### P1 — 运行时拉取并执行的第三方 root 脚本

```bash
# 第 306、4016 行
bash <(curl -Ls https://raw.githubusercontent.com/yonggekkk/acme-yg/main/acme.sh)
# 第 4020 行
bash <(curl -Ls https://raw.githubusercontent.com/yonggekkk/warp-yg/main/CFwarp.sh)
```

不锁 commit、不校验哈希，取 `main` 分支最新内容执行。另外 sing-box 内核下载（第 223、3878 行）也没有任何 SHA256 校验，仅依赖 GitHub 的 TLS。

### P1 — 明文 HTTP 订阅服务

```bash
# 第 3152 行
busybox httpd -f -p "$(cat /etc/s-box/subport.log)" -h /root/websbox
```

busybox httpd 默认监听 `0.0.0.0`，目录内为完整节点配置（含 Reality 私钥），保护仅靠 URL 中的路径密码，且密码会在终端明文打印（第 3104 行）。密码进入 URL 即进入浏览器历史与中间设备日志。

### P2 — 其它

| 问题 | 位置 | 影响 |
|---|---|---|
| 全文无 `chmod 600`，配置默认 644 | `/etc/s-box/*.json` | 本机非 root 用户可读私钥 |
| 纯 IPv6 场景覆盖 `/etc/resolv.conf`，不备份 | 第 152 行 | 破坏 systemd-resolved 环境下原有配置 |
| 卸载时 `iptables -t nat -F PREROUTING` | 第 3923 行 | 会清掉用户自建的 NAT 规则 |
| 无 `set -e`、无 `umask` | 全文 | 步骤失败继续执行，可能留下半成品配置 |
| 修改 `/etc/crontab`、`rc-update`、`mknod net/tun` | 多处 | 侵入性强，卸载不保证干净 |

## 本项目的对应处理

| 上述问题 | sb-lite 的做法 |
|---|---|
| `--insecure` | 不存在；所有 `curl` 强制 `--proto '=https'` |
| 二进制不可验证 | 不引入任何第三方二进制，内核只从官方 APT 源安装 |
| 运行时远程脚本 | 不执行任何远程脚本，仓库即全部代码 |
| 明文订阅服务 | 不实现；远程取配置用 SSH 隧道 |
| 配置 644 | 目录 700，配置/证书/信息文件 600 |
| 无错误处理 | `set -Eeuo pipefail` + `sing-box check` 门禁 |
| 系统入侵性 | 只写 `/etc/sing-box`、systemd 单元、`/root/sing-box-info.txt` |

## 已知局限

1. **信任官方 APT 源**。脚本没有额外校验 `sing-box.app/gpg.key` 的指纹；APT 会在每次拉包时用该公钥校验索引与包签名，但如果公钥分发本身被劫持，这一步无效。需要更强保证时，请自行比对指纹后手动装包。
2. **Reality 依赖 SNI 的可达性**。选一个在你 VPS 上能被正常访问的、支持 TLS1.3 的站点作为 SNI，否则握手失败。默认值只是示例。
3. **Hysteria2 使用自签证书**，客户端必须 `insecure=1`。要消除此提示，可换成域名 + ACME 证书，本项目不实现 ACME。
4. **端口占用检查基于 `ss`**，在极端容器环境下可能拿不到完整信息；`--force` 会跳过检查。
5. **脚本未在真实 VPS 上做过端到端测试**（编写环境无 Linux）。CI 只做语法与静态检查，首次部署请用临时机器验证。
