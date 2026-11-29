# sb-lite

一个**看得完**的 sing-box 服务端安装脚本。只做两件事：

- **VLESS-Reality-Vision**（TCP，无需域名、无需证书）
- **Hysteria2**（QUIC/UDP，自签证书）

约 400 行 bash，全部依赖来自官方渠道，装完自动校验并输出可直接导入的分享链接。

> 这不是 [yonggekkk/sing-box-yg](https://github.com/yonggekkk/sing-box-yg) 的分支，代码从零编写。
> 如果你改了本项目的代码再分发，保持 MIT 即可；如果你拷贝了原项目的代码片段，那部分必须按其 GPL-3.0 处理。

---

## 为什么重写

原项目功能很全（五协议、Argo、WARP、Psiphon、ACME、GitLab 订阅），代价是 4,469 行、多处供应链风险。本项目只保留最常用的两种协议，并把每一个安全决策写死：

| 项目 | yg 原脚本 | sb-lite |
|---|---|---|
| sing-box 来源 | GitHub release tarball，**无校验和** | 官方 APT 源，**GPG 签名校验** |
| TLS 校验 | 两处 `curl --insecure`（下载后以 root 执行） | 全部 `--proto '=https' --tlsv1.2`，从不关闭校验 |
| 预编译二进制 | `sbwpph_amd64` 24MB，无源码无校验 | 没有，一个都不装 |
| 远程执行 | 运行时 `bash <(curl ...)` 拉 3 个第三方脚本 | 不执行任何远程脚本 |
| 订阅服务 | busybox httpd 监听 `0.0.0.0`，明文 HTTP | 不提供；需要就用 SSH 隧道 |
| 配置权限 | 默认 644（私钥可被普通用户读） | 目录 700、配置/证书 600 |
| 出错处理 | 无 `set -e`，失败继续跑 | `set -Eeuo pipefail`，校验不过不动线上服务 |

完整审计记录见 [docs/SECURITY.md](docs/SECURITY.md)。

## 快速开始

```bash
git clone https://github.com/<你的名字>/singbox-vps-safe.git
cd singbox-vps-safe
sudo bash install.sh
```

默认参数：VLESS `443/tcp`、Hysteria2 `8443/udp`、SNI `www.microsoft.com`。

装完会打印分享链接，同时存到 `/root/sing-box-info.txt`（权限 600）。

**首次使用前建议**：先在一台临时 VPS 上跑一遍。本脚本无法替你在你的机器上测试，`sing-box check` 会在启动前拦下不合法配置，但端口、防火墙、系统差异仍需你实测。

## 参数

| 参数 | 说明 | 默认 |
|---|---|---|
| `--vless-port <端口>` | VLESS-Reality 监听端口 | `443` |
| `--hy2-port <端口>` | Hysteria2 端口（UDP） | `8443` |
| `--sni <域名>` | Reality 握手/伪装域名 | `www.microsoft.com` |
| `--name <名称>` | 节点名，出现在分享链接里 | `node` |
| `--ip <IP>` | 手动指定公网 IP（IPv6-only 机器必填） | 自动探测 |
| `--no-hy2` | 只装 VLESS | — |
| `--force` | 跳过端口占用/重复安装检查 | — |

例：

```bash
sudo bash install.sh --vless-port 8443 --name tokyo --sni www.apple.com
```

## 装了什么，装在哪

| 路径 | 内容 | 权限 |
|---|---|---|
| `/usr/bin/sing-box` | 官方 APT 包安装的内核 | 755 |
| `/etc/sing-box/config.json` | 服务端配置（含 Reality 私钥） | 600 |
| `/etc/sing-box/cert.pem`、`key.pem` | Hysteria2 自签证书 | 600 |
| `/etc/systemd/system/sing-box.service` | 服务单元（含加固项） | 644 |
| `/root/sing-box-info.txt` | 节点参数与分享链接 | 600 |

**不会**改动：SSH 配置、`/etc/hosts`、`/etc/resolv.conf`、`iptables`、`cron`。

## 客户端接入

- **PassWall（iStoreOS）**：节点列表 → 导入 → 粘贴 `vless://` 链接即可；或手动新建 VLESS 节点，填地址/端口/UUID/流控 `xtls-rprx-vision`/Reality 公钥/shortId/SNI。
- **SFA / v2rayN / NekoBox**：直接导入分享链接。
- **Hysteria2**：用的是自签证书，客户端里必须勾选"允许不安全 / insecure"，否则握手失败。

放行端口这一步脚本不代劳：

```bash
# 云厂商安全组要同时放行 VPC 外网侧
# 本机如果用 ufw / firewalld：
ufw allow 443/tcp && ufw allow 8443/udp
firewall-cmd --add-port=443/tcp --add-port=8443/udp --permanent && firewall-cmd --reload
```

## 验证

```bash
# 服务状态
systemctl status sing-box --no-pager
journalctl -u sing-box -n 50 --output cat

# 配置是否合法
sing-box check -c /etc/sing-box/config.json

# 端口是否在听
ss -lntp | grep -E ':(443|8443)\b'

# 本机直连自测（Hysteria2 走 QUIC，建议用客户端实测）
```

## 常见问题

**Q：443 被 nginx/caddy 占了怎么办？**
脚本会直接报错退出（加 `--force` 也不会解决占用）。要么停掉占用者，要么 `--vless-port` 换端口。

**Q：想换 SNI 或端口？**
重新跑 `install.sh` 并传新参数即可。旧配置会自动备份成 `config.json.bak.<时间戳>`。

**Q：IPv6-only 的 VPS？**
加 `--ip <你的IPv6>`。脚本的自动探测只取 IPv4。

**Q：怎么升级 sing-box？**
`sudo apt-get update && sudo apt-get install --only-upgrade sing-box && sudo systemctl restart sing-box`。
升级后如配置不兼容，`sing-box check` 会先拦下来。

**Q：为什么不带订阅链接 / 节点面板？**
那需要对外暴露一个 HTTP 服务，而你的节点配置里有私钥。真想远程取，用 SSH 隧道：`ssh -L 8080:127.0.0.1:8080 root@vps`。

## 卸载

```bash
sudo bash uninstall.sh          # 停服务，保留配置
sudo bash uninstall.sh --purge  # 连配置和软件包一起删
```

## 仓库自动化

克隆后跑一次，启用本地防呆：

```bash
bash scripts/install-hooks.sh
```

启用后每次 `git push` 前会自动扫描（[`.githooks/pre-push`](.githooks/pre-push)）：

- 路径黑名单：`sing-box-info.txt`、`config.json`、`*.pem`、`*.key`、`.env` 等；
- 内容特征：PEM 私钥、`"private_key"` 字段、真实 UUID 格式；
- 命中就阻止推送，确认是示例数据可用 `git push --no-verify` 跳过。

推到 GitHub 后 CI 会跑三个 job：

| Job | 做什么 |
|---|---|
| `lint` | `bash -n` + `shellcheck -S error` |
| `config` | 装官方 sing-box，用 `--dry-run` 渲染配置并 `sing-box check` 校验（双协议、仅 VLESS 两种都验） |
| `secrets` | gitleaks 扫**全历史**，误推的密钥即使后来删掉也会被抓到 |

私有仓库建议同时在 GitHub 网页上开：**Settings → Code security → Secret scanning**，免费。

## 附带工具：VPS 巡检

[`scripts/vps-check.sh`](scripts/vps-check.sh) 是一个只读巡检脚本，用来发现「内核与 GRUB 默认项不同步、apt 依赖损坏、磁盘快满、日志无限增长、服务待重启」这类问题——它们不会让机器立刻挂掉，但会在某次升级时集中爆发。

```bash
# 单台
bash scripts/vps-check.sh
bash scripts/vps-check.sh --no-color     # 纯文本，方便贴日志

# 不落地，直接远程跑
ssh root@your-host 'bash -s' < scripts/vps-check.sh

# 多台循环
for h in host1 host2 host3; do
  echo "########## $h ##########"
  ssh root@$h 'bash -s --no-color' < scripts/vps-check.sh
done
```

退出码：`0` 全绿 / `1` 有警告 / `2` 有严重问题，可以直接串进定时任务里判断。

检查项：发行版与启动耗时、运行内核与 dpkg 来源、第三方内核识别、headers 匹配、GRUB 默认启动项、`reboot-required`、`needrestart` 的 KSTA/SVC、失败单元、根分区与 `/boot` 余量、journal 占用与上限、BBR 与队列算法、`dpkg --audit`、可升级包数量、常见代理/防火墙服务状态。

它**不检查**端口连通性、证书有效期、流量用量——这些需要联网或依赖具体用途，混进来会让脚本变脆。

## 作为自己的项目发布

```bash
cd sb-lite
git init -b main
bash scripts/install-hooks.sh     # 先装钩子，第一次 push 就受保护
git add .
git commit -m "feat: initial installer"

# 先在 GitHub 上创建一个空仓库（例如 singbox-vps-safe，Private），然后：
git remote add origin git@github.com:<你的名字>/singbox-vps-safe.git
git push -u origin main
```

仓库里带了一个 CI 工作流，push 后会自动跑 `bash -n` 和 `shellcheck`，语法或明显缺陷会直接标红。

## 许可

MIT，见 [LICENSE](LICENSE)。
