# 家庭网络穿透：Tailscale 回家访问内网

> 本文是 `SKILL.md` §11 的展开。**先读 §11 的三条判据，再读这里。**
>
> 场景：人在外面，要用手机访问家里的路由器后台 / NAS / 任何内网服务，
> 而且家里这台路由器**正跑着 OpenClash 做透明代理**。
>
> ⚠️ 这个组合是本文的全部价值所在。脱离 OpenClash，
> 网上任何一篇「Tailscale 回家」教程都比本文简单 —— 但它们**对这个组合是错的**，
> 因为它们的假设（有公网 IPv4、单层 NAT、设备上没有 TPROXY）在这种环境里一条都不成立。
>
> **关于文中出现的设备名与地址**：`192.168.x`、`240e:...`、节点名等
> 都是脱敏后的示例，不代表任何真实环境。亲自动手时一律以本机实测为准
> （取法见 §5.1）。

---

## 0 · 先搞清楚「打洞」是什么，别被名词带跑

| 名词 | 实际含义 | 判据 |
|---|---|---|
| **直连 / 打洞 / P2P** | 两端互相知道对方的公网 `IP:端口`，各自往外发一个 UDP 包，双方 NAT 各开一个洞，之后直接对传 | `tailscale ping` 显示 `via <公网IP>:<端口> in XXms` |
| **DERP 中继** | 打洞失败，流量绕道 Tailscale 的公共中继服务器（最近的在香港/东京/新加坡/洛杉矶） | `tailscale ping` 显示 `via DERP(lax) in XXXms` |
| **Peer Relay** | 用 tailnet 里某个节点当中继（Surge 只能当客户端，不能当服务端） | `tailscale status` 里出现 peer relay 字样 |

**只有直连才有速度优势。** 中继要绕一次海外服务器，实测：

| 链路 | RTT | LuCI 首屏（30–60 个串行请求） |
|---|---|---|
| DERP(lax) 中继 | 370–1800ms，且随机场节点抖动 | 12–40 秒，经常白屏 |
| IPv6 直连 | **22–46ms，零丢包** | 1–2 秒 |
| 同局域网 | 3–10ms | 瞬开 |

**所以「能不能打洞」是唯一值得投入的方向，调参数、换中继区域都是次要的。**

---

## 1 · 三个判定（决定后面所有分支，先做完再动手）

### 判定 A：家里有没有公网 IPv4？

```bash
# 在光猫管理页看 WAN 侧 IPv4（不是 LAN 侧！）
# 或从内网任何一台机器访问 ip.sb / myip.ipip.net，拿到的是「出口 IP」
```

| WAN 侧 IPv4 落在 | 含义 | 结论 |
|---|---|---|
| `100.64.0.0/10`（即 100.64–100.127） | **运营商级 NAT（CGNAT）** | ❌ IPv4 打洞物理不可能，**立刻停止所有端口映射工作** |
| `10.x` / `172.16–31.x` / `192.168.x` | 多层私网 | ❌ 同上，还要往上找一层 |
| 公网段（如 `14.x` / `113.x` / `1.x`…） | 真公网 | ✅ IPv4 打洞可行，走「端口映射」路线 |

> **这一条必须第一个查。**
> 这个组合最常见的处境就是 CGNAT（光猫 WAN 是 `100.64/10` 段），
> 结果花了两个小时配了两层端口映射（光猫 + 小米），
> 最后 `tcpdump` 证明**入向包一个都没到** —— 包在运营商机房里就被 NAT 掉了。
> 端口映射的配置项全部白做。

**CGNAT 的旁证**（不用登光猫也能看出来）：

```bash
# 1. 路由器主动往外打，映射端口 ≠ 本地端口（且每次不同）= 上层在做 NAT 改写
tailscale netcheck | grep -A2 "IPv4"
#    看到 "IPv4: yes, 14.x.x.x:25054" 而本地是 41641 → 上层 NAT 换端口了

# 2. NAT 类型判定
tailscale netcheck | grep MappingVariesByDestIP
#    true  = 对称型 NAT（每个目标分配不同端口）→ 打洞几乎不可能
#    false = 锥形 NAT → 打洞可能

# 3. 外部视角探测（最直接）
#    把内网某端口映射出去，然后从外网 check-host.net 之类的 TCP 探测打一下
#    全部 "Connection timed out" 而不是 "Connection refused" = 包没到，不是没开
```

### 判定 B：家里有没有 IPv6？

CGNAT 环境下 IPv6 是**唯一出路**，因为 IPv6 不需要打洞——地址本身就是公网可路由的，
只要状态防火墙允许「内→外」发起的会话回包，双方就能直连。

```bash
# 光猫 / 小米的管理页看 IPv6 是否开启（natvie / DHCPv6 而不是 off）
# 内网机器上：
ip -6 addr show | grep "scope global"
ping6 -c 3 2400:3200::1        # 阿里 IPv6 DNS，通就说明有 IPv6 出口
```

| 现象 | 结论 |
|---|---|
| 完全无全局 IPv6 | 去光猫/小米开 IPv6（`native` / `DHCPv6-PD`），或打 10000 申请公网 IPv4 |
| 有全局 IPv6 但只能访问国内 | 正常，境外一律走代理即可（见 §2.3） |
| 有全局 IPv6 且 `ping6 2400:3200::1` 通 | ✅ 走 IPv6 路线，**不需要任何端口映射** |

### 判定 C：这台路由器上的 OpenClash 会不会把 Tailscale 的流量吃掉？

**这是 80% 坑的来源，必查。**

```bash
uci get openclash.@openclash[0].enable_udp_proxy     # 1 = UDP 全量 TPROXY
uci get openclash.@openclash[0].router_self_proxy    # 1 = 路由器自身流量也走代理
tailscale netcheck | grep "IPv4:"                    # 显示的是机场 IP 而不是真实 WAN → 被吃了
```

判据表：

| 现象 | 根因 | 修法 |
|---|---|---|
| `netcheck` 的 `IPv4:` 是机场/代理出口 IP | `router_self_proxy=1` 把 tailscaled 的 STUN 也代理了 | §3.3 `PROCESS-NAME` 规则 |
| `netcheck` 的 `UDP: false`、STUN 全部 timeout | UDP TPROXY 把 STUN 包劫走了 | §3.4 nft 绕过（**必须加在 `mangle_output`**） |
| 局域网设备全断网、路由器自己却正常 | `src_valid_mark=1` 撞 TPROXY 的 fwmark | §3.2 `--netfilter-mode=off` |
| 全屋 IPv4 黑洞，SSH 都进不去 | 子网路由灌进了 `table 52` | §3.5 `--accept-routes=false` |

---

## 2 · 架构：为什么这台机器上的坑比别人的多

典型玩家的拓扑（网上教程假设的）：

```
光猫(桥接) → 路由器(拨号,公网IP,跑OpenClash) → 设备
                    ↑ 一台机器，一条规则，一个出口
```

这个组合的典型拓扑（地址为示例）：

```
光猫(拨号, WAN=100.64/10 即CGNAT, 自己也在做 NAT)
  └─ 小米路由器(WAN=192.168.1.2 static, LAN=192.168.2.1, 不做 DHCP 给下游)
       └─ iStoreOS 旁路由(<ROUTER_LAN_IP>, 无 WAN 口, 默认路由指小米)
            ├─ OpenClash (TPROXY 全量劫持 TCP+UDP, router_self_proxy=1)
            ├─ tailscaled (要打洞)
            └─ 内网设备(网关指向 <ROUTER_LAN_IP>)
```

冲突面 4 处：**双层 NAT × 旁路由无 WAN 口 × TPROXY 全量劫持 × 自身流量也代理**。

结论：**别人一条命令能通的事，这里要 4 处同时满足。**
所以后面每一步都带判据——漏一步就是一整晚。

---

## 3 · 必要操作（8 步，每步都带验收判据）

> 顺序不能乱。**每一步的判据不过，不要往下做。**

### 3.1 在路由器上装 tailscaled（静态包 + procd）

iStoreOS 的 opkg/apk 源里没有 tailscale，用官方静态包：

```bash
# 在路由器上（或本地下载后 push）
wget -O /root/ts.tgz https://pkgs.tailscale.com/stable/tailscale_<版本>_arm64.tgz
tar -xzf /root/ts.tgz -C /root
cp /root/tailscale_<版本>_arm64/tailscale  /usr/bin/
cp /root/tailscale_<版本>_arm64/tailscaled /usr/sbin/
chmod +x /usr/bin/tailscale /usr/sbin/tailscaled
```

init 脚本 `/etc/init.d/tailscale`（procd）：

```sh
#!/bin/sh /etc/rc.common
START=99
STOP=10
USE_PROCD=1
PROG=/usr/sbin/tailscaled
start_service() {
    procd_open_instance
    procd_set_param command $PROG \
        --state=/etc/tailscale/tailscaled.state \
        --socket=/var/run/tailscale/tailscaled.sock \
        --port=41641
    [ -f /etc/tailscale/userspace ] && procd_append_param command --tun=userspace-networking
    procd_set_param respawn 3600 5 5
    procd_set_param stdout 1
    procd_set_param stderr 1
    procd_set_param limits nofile="65535 65535"
    procd_close_instance
}
```

```bash
chmod +x /etc/init.d/tailscale
/etc/init.d/tailscale enable
/etc/init.d/tailscale start
```

**⚠️ 坑 1：`tailscaled` 没有 `-netfilter-mode` 命令行参数。** 只有
`-port` / `-socket` / `-tun` / `-statedir` / `-syslog` 等。
`netfilter-mode` 是 `tailscale set` 的运行时配置，不是 tailscaled 的启动参数 ——
写进 init 脚本会让 tailscaled 直接打印 help 然后退出。

**⚠️ 坑 2：首次启动先走 userspace 模式。** 建一个 `/etc/tailscale/userspace` 空文件，
让它先以 `--tun=userspace-networking` 起来（不碰路由表、不碰防火墙、零风险），
`tailscale up` 授权成功、`tailscale status` 看到节点上线后，**再**删掉这个文件切 TUN 模式。
这样授权失败/网络不通时不会影响任何东西。

**判据**：

```bash
pgrep -f tailscaled                    # 有 PID
tailscale version                      # 有版本号
netstat -uln | grep 41641              # 0.0.0.0:41641 在监听
tailscale status                       # 能看到自己和别的节点
```

### 3.2 关掉 netfilter 自动配置（`src_valid_mark` 陷阱）

**这是最阴的一个坑：故障时路由器自己完全正常，只有下游设备全线丢包。**

机理：

```
Tailscale 1.98+ 默认 NetfilterMode=2，启动时写 net.ipv4.conf.all.src_valid_mark=1
            ↓
TPROXY 用 fwmark + 策略路由转发流量
            ↓
fib_validate_source() 看到「包的源地址不该从这块网卡进来」判定为 martian source
            ↓
静默丢弃：无日志、无 SNMP 计数、无任何提示
```

**判据**：`sysctl net.ipv4.conf.all.src_valid_mark` 返回 `1` 就是踩了。

```bash
tailscale set --netfilter-mode=off
# 输出: Warning: netfilter=off; configure iptables yourself.   ← 正常
sysctl net.ipv4.conf.all.src_valid_mark
# 期望 0
```

**⚠️ 注意**：`--netfilter-mode=off` **不会**把已经写进去的 `1` 改回 0。
如果之前跑过 TUN 模式，必须手工：

```bash
sysctl -w net.ipv4.conf.all.src_valid_mark=0
tailscale debug prefs | grep NetfilterMode      # 期望 0
```

**永久化**（否则重启后 tailscaled 又写回去）：

```bash
echo 'net.ipv4.conf.all.src_valid_mark=0' > /etc/sysctl.d/99-tailscale.conf
```

### 3.3 让 tailscaled 自己直连（`PROCESS-NAME` 规则）

`router_self_proxy=1` 时，**路由器自己发出的流量也走 mihomo**，
tailscaled 的 STUN 请求会被代理到机场出口，
于是它向控制面公告的是机场 IP —— 对端按那个地址打洞，必然失败。

在 OpenClash 源配置的 rules 顶部加（走 §1 标准流程，两道闸门都要过）：

```yaml
  - PROCESS-NAME,tailscaled,DIRECT
  - PROCESS-NAME,tailscale,DIRECT
```

**判据**：

```bash
tailscale netcheck | grep "IPv4:"
# 修复前: IPv4: yes, <机场出口IP>:53532
# 修复后: IPv4: yes, <你的真实公网IP>:21865
```

> 这条规则只影响路由器本机的进程流量，**不影响 LAN 设备的分流**，可以长期保留。
> 对比：曾经试过往 rules 里加 10 条 DERP 服务器 IP 段的 `DIRECT` —— 那是**错的**，
> 它会污染正常分流规则，而且 DERP IP 会变。见 §4.4。

### 3.4 nft 绕过 UDP TPROXY（**必须加在 `mangle_output`**）

`enable_udp_proxy=1` 时，fw4 里是**全量 UDP TPROXY**：

```nft
chain mangle_prerouting { type filter hook prerouting priority mangle; ... }
chain mangle_output     { type route hook output priority mangle; ... }
```

本机发出的包走的是 **`mangle_output`**（output hook），
转发流量才走 `mangle_prerouting`。**这是最容易搞错的一点。**

```bash
nft insert rule inet fw4 mangle_output \
    meta l4proto udp udp sport 41641 counter return
```

**判据 1：规则在链首，计数器在涨**

```bash
nft list chain inet fw4 mangle_output
# 期望第一行:
#   udp sport 41641 counter packets <递增> bytes <递增> return
```

**判据 2：`restun` 后出现「本地端口 = 映射端口」**

```bash
tailscale debug restun
# 期望输出里同时有:
#   14.x.x.x:41641 (stun4localport)   ← 关键！说明 NAT 保留了源端口
#   14.x.x.x:25054 (stun)             ← 普通 STUN，端口随机属正常
```

`stun4localport` 这个标记的意思是「用本地端口 41641 发出去的包，外面看到的还是 41641」。
有它 = 上层 NAT 支持端口保留（锥形/端口保留型）。
**这是 IPv4 打洞能否成功的唯一硬指标。**

**⚠️ 反例（真实踩过）**：把同样的规则加在 `openclash_mangle` 链上：

```bash
# ❌ 错的
nft insert rule inet fw4 openclash_mangle meta l4proto udp udp sport 41641 counter return
```

结果：计数器一路涨到 16166 包，**但完全无效** ——
因为 `openclash_mangle` 是 `mangle_prerouting` 下面的转发链，
本机自己发出的包永远不经过它。看到计数器在涨就以为生效了，
白排查了两小时。

**永久化**：写进 OpenClash 的自定义防火墙钩子
`/etc/openclash/custom/openclash_custom_firewall_rules.sh`，
每次 OpenClash 重启会自动重插：

```sh
#!/bin/sh
# 清理时按 "udp sport 41641" 匹配，不要按 comment 匹配。
# 原因：手工插的规则没有 comment，只按 comment 删会留下它，
# 结果链里两条一样的规则并存，旧的那条还在前面 —— 真实踩过。
nft list chain inet fw4 mangle_output >/dev/null 2>&1 || exit 0

for h in $(nft -a list chain inet fw4 mangle_output 2>/dev/null \
           | grep 'udp sport 41641' \
           | sed 's/.*handle //'); do
    nft delete rule inet fw4 mangle_output handle "$h" 2>/dev/null
done

nft insert rule inet fw4 mangle_output \
    meta l4proto udp udp sport 41641 counter return \
    comment "tailscale-udp-direct"
```

**自检（幂等性）**：先手工插一条无 comment 的同款规则，再执行上面的脚本，
`grep -c 'udp sport 41641'` 必须等于 **1**。等于 2 就说明清理逻辑写错了。

BusyBox 兼容性已实测：`xargs -r -n1` 与 `awk '{...; exit N}'` 在 iStoreOS 24.x 自带的
busybox 1.37 上都能用，但上面的 `for h in $(...)` 写法不依赖它们，更省心。
`od` 在该 busybox 上**不存在**，别用它做 shebang 校验，用 `head -c 2`。

> **注意 OpenClash 重启期间 `openclash_mangle` 链会消失 3–5 秒**，
> 这时 `nft list chain` 报 `Error: No such file or directory` 属正常，等链重建即可。
> 同样，`mangle_output` 也可能短暂不存在 —— 所以脚本里要先判断再插。

### 3.5 绝不加 `--accept-routes`（全屋断网事故的唯一原因）

**这是最严重的一次事故：全屋断网 3 小时，包括 SSH 都进不去。**

机理：

```
① Windows 上执行了 --advertise-routes=192.168.2.0/24（作为子网路由器）
② 后台批准了这条路由
③ 软路由装 tailscaled 时照抄了客户端配置：--accept-routes
④ 软路由接受 → 写入 ip route table 52:  192.168.2.0/24 dev tailscale0
⑤ ip rule 里有 5270: from all lookup 52（无条件！）
⑥ 这条 rule 优先级高于 main 表的 br-lan 直连路由（32766）
⑦ ⇒ 软路由上所有去 192.168.2.0/24 的流量（包括它自己的 SSH/HTTP 回包）
     全被灌进 tailscale0 隧道 → 自环黑洞
```

**为什么当时自测全绿**：`ip rule` 第一条是 `0: from all lookup local`，
优先级最高。所以 `curl <ROUTER_LAN_IP>` 永远 200 —— 本机到本机走 local 表，
**根本不经过那条坏掉的规则**。

**验收必须用另一台机器**（或用外网视角），不能用路由器自己 curl 自己。
这条和 `SKILL.md` §10 的「路由器能上网 ≠ 设备能上网」是同一类误判。

**正确配置**：

| 角色 | 该设什么 | 不该设什么 |
|---|---|---|
| 广告子网的那台 | `--advertise-routes=<网段>` | — |
| 接受方（客户端） | `--accept-routes`（**仅当真的需要访问对端子网**） | — |
| **网关型节点**（本项目软路由） | **什么都不加** | ❌ `--accept-routes` |

**同一网段只能有一个广告者。** 换广告者时顺序必须是：

```bash
# ① 先撤掉旧的（在旧广告端执行）
tailscale set --advertise-routes=
# ② 等 status 里 AllowedIPs 不再包含该网段
tailscale status --json | grep -A3 '"AllowedIPs"'
# ③ 才启动新广告端
```

**判据**（每次改完必查）：

```bash
ip route show table 52
# ✅ 只有 100.x 单机路由（100.x/32、100.100.100.100/32…）
# ❌ 出现 192.168.x.0/24 dev tailscale0 → 立刻 --accept-routes=false
```

**救援通道**：如果已经断网了，IPv4 全废的情况下，
**IPv6 link-local 还在**（`fe80::...` 不走 IPv4 路由表）：

```bash
# 在断网机器上
ping fe80::xxxx:xxxx:xxxx:xxxx%<网卡序号>
ssh -6 root@fe80::xxxx:xxxx:xxxx:xxxx%<网卡序号>
```

这条路是唯一救得回来的。

### 3.6 IPv6 路线（CGNAT 环境下的唯一正解）

前置：光猫已经下发 IPv6-PD 给小米（`wanType != off`）。

**① 小米路由器（小米固件的 API，见 §8）**

```bash
# 开启原生 IPv6（DHCPv6-PD）
POST /api/xqnetwork/set_wan6   body: wanType=native
# 等 15-20 秒，读 wan_info 确认
GET  /api/xqnetwork/wan_info
#    ipv6_info.ip6addr     = WAN 侧地址
#    ipv6_info.lan_ip6addr = LAN 侧地址
#    ipv6_info.lan_ip6prefix = 下发给下游的前缀
```

**② 软路由（旁路由，默认 `accept_ra=0`）**

旁路由没有 WAN 口，`network.lan.ip6assign='60'` 会让内核认为自己是 RA **服务端**，
所以默认 `accept_ra=0`，永远拿不到全局 IPv6：

```bash
sysctl -w net.ipv6.conf.br-lan.accept_ra=2     # 2 = 接受 RA 且允许转发
```

**判据**：

```bash
ip -6 addr show br-lan | grep "scope global dynamic"
# 期望: inet6 <前缀>:<后缀>/64 scope global dynamic mngtmpaddr proto kernel_ra

ip -6 route show default
# 期望: default via fe80::<小米LAN链路本地> dev br-lan proto ra metric 1024 expires <递减>
```

**③ 重启 tailscaled，让 magicsock 重新 netcheck**

```bash
/etc/init.d/tailscale restart
sleep 10
tailscale netcheck | grep "IPv6:"
# 期望: IPv6: yes, [<你的全局IPv6>]:<端口>
```

**④ 验收（必须是外网视角）**

```bash
# 在路由器上（只能看到出了多少，看不到直连）
tailscale ping -c 3 <手机节点名>
# 期望: pong from xxx via [<手机的IPv6>]:<端口> in 20-40ms
#       （不是 via DERP(xxx)）
```

```bash
# 从手机侧（Surge 的策略运行时状态 / 官方 App）
# 看 path type 是 direct 还是 relay
```

**为什么 IPv6 不需要端口映射**：两端的地址都全球可路由，
双方各自往对方发一个 UDP 包，**状态防火墙就会为这个会话放行回包**。
不需要任何入站规则、不需要 UPnP、不需要 DMZ。
本文作者的环境里，光猫和小米上的 `UDP 41641` 映射**一条都没起作用**（都配了，全是白配）。

**⚠️ 必须知道的副作用：IPv6 数据面完全不经过 OpenClash。**

OpenClash 的 TPROXY 规则写的是 IPv4：

```nft
chain openclash_mangle {
    ip daddr @localnetwork return
    meta l4proto udp tproxy ip to 127.0.0.1:7895 accept   # ← 只匹配 IPv4
}
```

`ip protocol udp` 严格匹配 IPv4，IPv6 流量一条都不进 mihomo。所以：

| 现象 | 含义 |
|---|---|
| 国内站点的 IPv6 直连 | 正常，本来也不需要代理 |
| 境外站点的 IPv6 直连 | **不受代理控制**，出口是你的真实 IPv6 |
| `mihomo` 的 `/connections` 里看不到任何 IPv6 连接 | 正常，不是故障 |

所以正确的做法是「**境外域名一律不给 AAAA**」
（`fake-ip-filter` 只放 `rule-set:cn`，见 §4.11）——
从 DNS 层掐掉境外 IPv6，让它们只能走 IPv4 + 代理。
如果境外域名拿到了 AAAA，浏览器会优先用 IPv6 直连，**绕过全部分流规则**。

反过来也要注意：出问题排查时，`ip -6 addr` 有地址、`curl -6` 却失败，
说明问题不在 OpenClash（它压根没参与），而在上游 IPv6 路由。

### 3.7 持久化（否则重启一次就回到解放前）

三件套，缺一不可：

**① sysctl**

```bash
cat > /etc/sysctl.d/99-tailscale-ipv6-ra.conf <<'EOF'
net.ipv6.conf.br-lan.accept_ra=2
net.ipv4.conf.all.src_valid_mark=0
EOF
```

**② rc.local（顺序很重要）**

```sh
# /etc/rc.local
[ -f /etc/sysctl.d/99-tailscale-ipv6-ra.conf ] && sysctl -p /etc/sysctl.d/99-tailscale-ipv6-ra.conf >/dev/null 2>&1

# 兜底默认路由：不依赖 RA 是否及时到达
GW=$(ip -6 route show default proto ra 2>/dev/null | awk '/default via/ {print $3; exit}')
if [ -n "$GW" ]; then
    ip -6 route show default | grep -q "metric 2048" || \
        ip -6 route add default via "$GW" dev br-lan metric 2048 2>/dev/null
fi

sleep 6
if ! /usr/bin/tailscale netcheck 2>/dev/null | grep -q "IPv6: yes"; then
    /etc/init.d/tailscale restart >/dev/null 2>&1
fi
```

> **rc.local 有两件事容易踩**
>
> ① `rc.local` 执行时机很早，上游路由器的 RA 可能还没到，`GW` 取到空值 →
> 这条兜底静默失效。实际部署里，rc.local 直接写了固定的上游 link-local
> （`fe80::xxxx:xxxx:xxxx:xxxx`，从 `ip -6 neigh` 或上游 LAN 口 MAC 用 EUI-64 推出来），
> 因为那台路由器不会换。
> **可移植的写法**：rc.local 用动态取值（取不到就跳过，不报错），
> **真正的兜底交给 ③ 的 cron watchdog** —— 它每 5 分钟跑一次，那时 RA 早就到了。
>
> ② `sysctl -p /etc/sysctl.d/...` 必须写成显式文件名。`sysctl -p` 不带参数在
> busybox 上行为不确定（有的版本不读整个目录）。

**③ cron watchdog（每 5 分钟）**

见 `scripts/ts_ipv6_guard.sh`（本仓库提供）。核心逻辑：

```
检查 accept_ra=2       → 不是就改回来
检查 br-lan 有 240e: 地址 → 没有就记录（RA 没来）
检查 tailscaled 的 status --json 里有全局 IPv6 → 没有就 restart
检查 IPv6 默认路由      → 没有就用上次记住的网关补一条 metric 2048
```

**判据**：重启路由器后，`tailscale ping` 仍显示 `via [...]`。

> ### ⚠️ ④ 换 PD 之后：旧前缀地址不会自己消失（2026-12-12 真实事故）
>
> 上面三件套只保证「能拿到 IPv6」，**不保证「用对 IPv6」**。
> 真实事故：运营商 PPPoE 重播 → 下发新 PD（`344e:fb98::/64` → `34ee:ac18::/64`），
> 小米 LAN 前缀已经切到新的，RA 也正常，但 br-lan 上**旧前缀的 SLAAC 地址还挂着**
> （`valid_lft` 还剩两天多，不会自己过期）。结果：
>
> ```
> ip -6 addr show br-lan | grep 240e
>   inet6 240e:3bc:34ee:ac18:...   ← 新的
>   inet6 240e:3bc:344e:fb98:...   ← 旧的，仍然 Preferred
> ping6 240e:ff:e020:98c:0:ff:b061:c306  → 100% loss   （源地址挑了旧的）
> ping6 -S 240e:3bc:34ee:ac18:...       → 0% loss     （指定新地址就通）
> ```
>
> **判据**：`ping6` 全丢，但 `ping6 -S <新前缀地址>` 通 → 就是旧地址在捣鬼。
>
> **修法**（两台设备都要做）：
>
> ```sh
> # 路由器
> ip -6 addr del 240e:3bc:344e:fb98:<ifid>/64 dev br-lan
> # Windows
> Get-NetIPAddress -AddressFamily IPv6 -InterfaceAlias WLAN |
>   Where-Object { $_.IPAddress -like '240e:3bc:344e:fb98*' } |
>   Remove-NetIPAddress -Confirm:$false
> # 验证：tailscale netcheck 里 IPv6 的 endpoint 从 (local) 变成 (stun)
> ```
>
> **`(local)` vs `(stun)` 是判断 IPv6 是否真可用的硬指标** ——
> 地址在网卡上不等于能从它出网。`(local)` = 只有本地链路，没通过 STUN 探测；
> `(stun)` = 真正可路由可达。日志见 `tailscaled` 的 `endpoints changed`。
>
> `ts_ipv6_guard.sh` 已覆盖这个场景（步骤 3.5 `clean_stale_v6`）：
> br-lan 上出现多个不同的 `240e:` /64 前缀时，保留 `preferred_lft` 最大的一条
> （= RA 新发的），`ip -6 addr del` 掉其余；只有一个前缀时什么都不做。
> 2026-12-13 13:40 实测删掉了一条残留的旧前缀地址，日志见 `/root/ts_ipv6_guard.log`。

### 3.8 验收（**绝对不能用的三种自测**）

| ❌ 错误自测 | 为什么无效 |
|---|---|
| 在路由器上 `curl http://<ROUTER_LAN_IP>` | 走 local 表，永远 200，看不出路由坏了 |
| 在路由器上 `curl https://www.google.com` | 路由器自己走 `nat_output`，不受 LAN 访问控制限制 |
| `tailscale status` 看到节点 Online | 只说明控制面连接正常，不代表数据面能过 |

**✅ 有效验收**：

```bash
# 1. 从外网（手机蜂窝数据）访问内网服务
#    成功判据：页面在 1-2 秒内出，而不是 10 秒+
# 2. tailscale ping 显示 via [IPv6] 而不是 via DERP
# 3. 从另一台内网机器测网关设备（不能是本机）
```

---

## 4 · 试过但失败（**不要再试**，每条附原因）

> 这一节比 §3 更值钱。**没有这一节，下一个人会把同样的路再走一遍。**

### 4.1 给光猫 + 小米配 UDP 41641 端口映射

- 光猫：`UDP 41641 → <小米WAN口IP>:41641`
- 小米：`UDP 41641 → <软路由IP>:41641`
- 结果：全部配好、`conntrack` 里出向正常、`tcpdump` **入向 0 包**

**原因**：光猫 WAN 侧是 CGNAT 地址（`100.64/10`），公网 IP 在运营商机房里，
那台设备不归你管。映射表写在你自己的光猫上，包根本没到光猫。

**判据**：`check-host.net` 之类的多节点 TCP 探测，全部 `Connection timed out`
（timeout = 包没到；refused = 包到了但没开端口）。

**什么时候这条会成立**：光猫 WAN 侧是真公网 IPv4。
那时这个配置就是对的，且**不需要 DDNS**（Tailscale 靠控制面交换 endpoint，不依赖固定 IP）。

### 4.2 Surge 里设 `allow-peer-access = true`

**误解**：以为这是「允许打洞」。
**实际语义**：「允许其他节点主动连接到本设备」（相当于入站放行）。
默认 false 时，别的节点 ping 本设备会超时 —— **这是正常现象，不是故障**。

实测（值得记下来，因为和直觉相反）：
- 设成 `true` 之后 `tailscale ping` **仍然超时**，用户侧体验「还是很卡」
- 最终打通靠的是 IPv6，`allow-peer-access` 全程没起作用
- IPv6 直连后即使它是 `false`，`tailscale ping` 也能拿到
  `pong ... via [240e:...]:60114 in 22ms` —— 因为 DISCO 探测包是**双向同时出站**，
  不是「一方主动连另一方」

**结论**：这个参数不是打洞的开关，改它等于没改。
**真正决定打洞的是**：两边 NAT 类型 + 至少一端有全球可路由地址（IPv6 最省事）。

### 4.3 在 `openclash_mangle` 链上加 41641 绕过

见 §3.4 反例。**看链名要看清是 `mangle_output` 还是 `mangle_prerouting` 的子链。**

判别口诀：

```
iptables/nft 里 output hook 处理「本机进程发出的包」
prerouting hook 处理「从网卡进来要转发的包」
tailscaled 是本机进程 → 它的包永远走 output
```

### 4.4 给 DERP 服务器 IP 段加 `DIRECT` 规则

曾经往 mihomo rules 里加了 10 条 `IP-CIDR,<DERP网段>,DIRECT,no-resolve`，
想让 DERP 数据面不走代理。

**问题**：
1. DERP IP 段会变（`netcheck` 每次可能给不同节点）
2. 这些网段里有共享 IP，会影响正常分流
3. 用户实测「加上这些会影响旁路由代理效果」，要求全部删除

**正确做法**：不要按 IP 段放行，而是按**进程**放行（§3.3 `PROCESS-NAME`），
它精确、稳定、不影响任何其他流量。

### 4.5 `DOMAIN-SUFFIX,tailscale.com,DIRECT`

**为什么无效**：`tailscale netcheck` 测的是 DERP 服务器的 **IP:3478**，
中间不做域名匹配 —— 域名规则对它完全不生效。

什么时候有用：如果你要用 `https://login.tailscale.com` 在浏览器里登录授权，
那条规则能让登录页快一点。但它**不解决**打洞问题。

### 4.6 在 Windows 上把 Tailscale 配成子网路由器

```bash
# ❌ 这条导致了全屋断网 3 小时
tailscale set --advertise-routes=192.168.2.0/24
```

见 §3.5。**如果要广告子网，广告者应该是网关机器（软路由），不是下游的 PC。**

而且下游 PC 当子网路由器还有个问题：PC 睡眠/关机，子网路由就断了。

### 4.7 把 `tailscale ping` 到 Surge 节点超时当故障

`tailscale ping <surge节点>` 返回超时，但 `tailscale status` 显示 Online。

**三个不同原因，别混为一谈**：

| 现象 | 原因 | 是否故障 |
|---|---|---|
| `status` 显示 `offline, last seen Xm ago` | iOS 把 Surge 的网络扩展挂起了（后台超时） | 正常，让用户把 Surge 切前台 |
| `status` Online 但 ping 超时，路径是 DERP | 只能中继，且中继 RTT 高 / 丢包 | 是，看 §3.6 换 IPv6 |
| `status` Online、路径 direct，ping 仍超时 | `allow-peer-access = false` 且对方是「被动方」 | 看情况，见 §4.2 |

**实测结论**：IPv6 直连建立后，`tailscale ping` 从路由器发出去是能通的
（`pong ... via [240e:...] in 22–46ms`），此时 Surge 那边的 `allow-peer-access` 是
`true`。但 §4.2 证明了它**不是**打通的原因 —— 别在下一次排障时又去改它。

**判别先后顺序**：
```bash
tailscale status | grep <节点名>     # 先看 online / offline / direct / relay
tailscale ping -c 3 <节点名>          # 再看实际路径
```
先看 `status`，别一上来就 `ping` —— 对方 offline 时 ping 必然超时，浪费 5 分钟。

### 4.8 用 TCP 入站探测判断「能不能打洞」

曾经在软路由上开个 18080 端口，从外部 check-host 探测，全部 timeout，
于是以为「打洞不可能」。

**方向错了**：
- TCP 入站探测测的是「外网能不能主动新建连接到你家」
- 打洞靠的是「双方同时出站，状态防火墙放行已建立会话的回包」
- 入站被防火墙挡住，**完全不影响**打洞

**正确的判据**：`tailscale ping` 的 `via <IP:端口>` vs `via DERP`。

### 4.9 用 `ipv6.ip.sb` / `ipw.cn` 测手机有没有 IPv6

这些站在国内经常打不开（本身需要代理），拿它测「手机有没有 IPv6」会得到错误结论。

**正确做法**：
- 手机开蜂窝数据，浏览器访问一个**国内** IPv6-only 站点（如 `test-ipv6.com` 国内镜像 / 运营商测速页）
- 或直接看手机网络详情里的 IPv6 地址（iOS：设置 → 无线局域网 →  cellular → 详细信息）

### 4.10 看门狗的 `rm /tmp/ts_ok` 时序错误

有一支「480 秒内没确认就自动回滚」的保险脚本，
结果**保险自己把配置回滚了**：

```
15:28:50 guard armed, sleeping 480s     ← 第一支
15:30:46 重新武装，执行 rm -f /tmp/ts_ok ← 删掉了成功标记
15:32:30 NO COMMIT -> rolling back      ← 第一支到期，找不到标记
15:32:52 rollback complete              ← 把 tailscale 停用+禁用了
```

**教训**：定时回滚脚本**不能用「标记文件存在」做唯一条件**，
必须让标记带上时间戳（`/tmp/ts_ok` 内容写成 `date +%s`），
判断「标记比 guard 启动时间新」才算成功。

### 4.11 只开 OpenClash 的 `ipv6_dns=1` 就想让国内拿到 AAAA

**试过**：`uci set openclash.config.ipv6_dns=1` + restart。
运行配置里确实出现 `ipv6: true` 和 `dns: ipv6: true` 了。

**结果**：**国内外 AAAA 全部为空**。

**根因**（这是 OpenClash + mihomo 最容易误判的一点）：

```
OpenClash 的 ipv6_dns 只决定「mihomo 允不允许返回 AAAA」
能不能真拿到，取决于域名在不在 fake-ip-filter 里
```

`enhanced-mode: fake-ip` 且**没有**配 `fake-ip-range6` 时，mihomo 的行为是：

| 域名位置 | A | AAAA |
|---|---|---|
| 在 `fake-ip-filter` 里 | 真实 A | **真实 AAAA** |
| 不在 | fake A（`198.18.x.x`） | **空** |

**反证实验**（一眼看清）：mihomo 的 REST API `/dns/query` **绕过 fake-ip**，
所以 API 查得到 AAAA、客户端却查不到 —— 别拿 API 结果当验收，那是假的。

```bash
# 在路由器上，用客户端真实路径查（不是 API）
# 名单内：
nslookup -type=AAAA stun.l.google.com 127.0.0.1:7874    # → 有真实 AAAA
# 名单外：
nslookup -type=AAAA www.baidu.com 127.0.0.1:7874        # → 空
```

**正解**：把国内域名灌进 `fake-ip-filter`：

```yaml
fake-ip-filter:
  - "+.tailscale.com"
  - "+.ts.net"
  - "+.r2049.cn"
  - "rule-set:cn"        # ← 这一条，rule-provider 名见 rule-providers 段
  # ...
```

**副作用（必须知道）**：国内域名不再拿 fake-ip，分流从「按域名规则」变成
「按真实 IP 匹配」。所以：

- `RULE-SET,xxx`（domain 型）对国内域名**不再命中**
- `GEOIP,CN` / ipcidr 型 rule-set 仍正常
- 结果就是国内流量按 IP 判定走 DIRECT —— 这正是我们想要的

**去广告不受影响**：拦广告用的是 DNS 层
`nameserver-policy: rule-set:RFU-ads: rcode://success`，
命中就返回零记录空应答，与 fake-ip 完全无关。
实测广告域名的 A 和 AAAA 都是空、`curl` 报 `err=6`（无法解析），
而 `www.baidu.com` 正常。

**一个容易忽略的泄漏面**：客户端如果自己用 DoH/DoT，或用了运营商下发的
IPv6 DNS，这套就没用了。必须把终端的 **IPv6 DNS 也指向内网 DNS**，
否则境外域名会从 IPv6 DNS 拿到真实 AAAA，绕过整套设计。

### 4.12 以为「路由器自己走代理」不影响 Tailscale 打洞

**症状**：`tailscale ping` 能通、`status` 显示 `direct`，但**存活时间极短**
（几十秒到几分钟就断，重连无数次），而 `tailscaled` 日志里没有明确错误。

**原因**：`router_self_proxy=1` 时，路由器自己发出的 UDP 全被 TPROXY 交给 mihomo，
mihomo 用**机场节点的 socket** 重新发出去 → 源端口和源 IP 全变：

```
本机 UDP 源 52834  →  STUN 回报 <代理出口IP>:53671   （机场出口，端口被改写）
再发一次  52840  →  STUN 回报 <同一个出口IP>:40383     （端口又变了）
```

映射不稳定 = 对端永远不知道往哪打洞；即使打通了，机场的 NAT 映射也随时回收。

**判据**（一条命令，不用改任何配置）：

```bash
# 本机（不是路由器）跑，看映射端口的稳定性
curl -s "https://www.cloudflare.com/cdn-cgi/trace" | grep '^ip='   # 出口是不是机场
```

或直接用 STUN 客户端对**两个不同目的地**各发一次，比对映射地址：
端口不相同 → 映射随目的地变化或根本没保持 → 打洞不可能稳。

> ⚠️ **别拿 `netcheck` 的 `MappingVariesByDestIP: false` 当免死金牌**。
> 那是 mihomo 的出口 NAT 属性，不是你本机的。本机这一层已经被改写过了。

**修法**：把 Tailscale 网段从 TPROXY 里摘出来，写进 OpenClash 的自定义防火墙钩子
（`/etc/openclash/custom/openclash_custom_firewall_rules.sh`，每次重启自动重插）：

```sh
# 本机出站
nft insert rule inet fw4 mangle_output \
    ip daddr 100.64.0.0/10 counter return comment "tailscale-cgnat-direct"
# 局域网转发（客户端经本机路由时）
nft insert rule inet fw4 mangle_prerouting \
    ip daddr 100.64.0.0/10 counter return comment "tailscale-cgnat-direct-pre"
```

**注意范围**：这条只放行「目标在 100.64.0.0/10」的包，**不影响其它 UDP**。
如果想放行整条 UDP 出站，境外的 QUIC（YouTube 等）就不走代理了，会退到 TCP ——
这是代价，要跟用户说清楚再决定，别默默放宽。

---

## 5 · 可移植性：换了网络环境，哪些要改

> **这一节是给「下次在别的环境重新做一遍」用的。**
> 本文所有 IPv6 地址、网段、MAC 都是**示例**，换环境必然不同。

### 5.1 会变的东西（必须重新取，不能照抄）

| 项目 | 为什么会变 | 怎么取 |
|---|---|---|
| **IPv6 前缀**（如 `240e:xxxx:xxxx:xxxx::/64`） | 运营商 DHCPv6-PD 分配，换运营商/换地区/光猫重置/租期到期都会变 | `ip -6 addr show br-lan \| grep "scope global dynamic"` |
| **前缀长度** | 电信常见 /56，联通 /60，移动 /64 | `ip -6 addr show` 里的 `/NN` |
| **LAN 网关的 link-local**（`fe80::...`） | 由对端路由器 MAC 生成（EUI-64），换设备就变 | `ip -6 route show default \| awk '/default via/ {print $3}'` |
| **IPv4 私网段** | `192.168.2.0/24` 只是本例 | `ip -4 addr show br-lan` |
| **tailnet 名**（`xxx.tailXXXX.ts.net`） | 绑定 Tailscale 账号 | `tailscale status --json \| grep DNSName` |
| **节点 100.x 地址** | 每次登录/重装可能重新分配 | 用 **MagicDNS 短名**，不要硬编码 100.x |
| **光猫/小米的登录算法** | 固件版本不同算法不同 | 见 §8，必须从页面 JS 里现取 |
| **物理拓扑层数** | 换房子/换光猫可能少一层 NAT | 逐层 `traceroute` + 看每台设备的 WAN 口地址 |

### 5.2 不会变的东西（可以照抄）

| 项目 | 值 |
|---|---|
| tailscaled 默认端口 | `41641/udp` |
| DERP region 编号 | `lax=17`、`hkg=20`、`tok=7`、`sin=3`、`sfo=2`、`sea=10`、`dfw=9`（全球固定） |
| `accept_ra` 语义 | `0`=不接受、`1`=接受不转发、`2`=接受且转发（旁路由必须是 2） |
| `src_valid_mark` 冲突 | Tailscale 1.98+ 都会写 1，只要跑 TPROXY 就必须改回 0 |
| mihomo 的 `PROCESS-NAME` 语法 | 进程名精确匹配，Linux 下用 `/proc/*/comm` |
| `fake-ip-filter` 决定 AAAA | 名单内给真实 AAAA，名单外一律空（这是 mihomo 的固定行为） |

### 5.3 换环境后的重新适配清单（按顺序跑）

```bash
# ① 拓扑与地址族
ip -4 addr show | grep "inet "
ip -6 addr show | grep "scope global"
ip route show default
ip -6 route show default

# ② CGNAT 判定（决定走 IPv4 还是 IPv6）
#    看光猫 WAN 侧 IPv4 是否落在 100.64.0.0/10

# ③ OpenClash 干扰面
uci get openclash.@openclash[0].enable_udp_proxy
uci get openclash.@openclash[0].router_self_proxy
uci get openclash.@openclash[0].enable_redirect_dns
sysctl net.ipv4.conf.all.src_valid_mark

# ④ tailscale 自身状态
tailscale version
tailscale netcheck          # 看 UDP / IPv4 / IPv6 / MappingVariesByDestIP
tailscale debug prefs | grep -E "NetfilterMode|RouteAll|CorpDNS|AdvertiseRoutes"
ip route show table 52

# ⑤ 把上面每一步的实际输出，填回本机 home-profile.md（见 SKILL.md §11）
```

### 5.4 环境差异的三种典型分支

| 环境 | 特征 | 该走哪条路 |
|---|---|---|
| **有公网 IPv4 + 单层 NAT** | 光猫 WAN 是公网段，`MappingVariesByDestIP: false` | IPv4 端口映射到软路由 41641，`stun4localport` 应出现 |
| **CGNAT + 有 IPv6** | 光猫 WAN 在 100.64/10，但能下发 PD | IPv6 直连（§3.6），**跳过所有端口映射** |
| **CGNAT + 无 IPv6** | 两个都没有 | 只能接受 DERP 中继；或打 10000 申请公网 IP；或自建国内 DERP |

**第三种情况下唯一还有效的优化**：把 LuCI 换成单页应用面板
（OpenClash 自带 `http://<路由器>:9090/ui/zashboard/` 或 `/ui/metacubexd/`），
一页只有几个请求，比 LuCI 的 30–60 个串行请求快一个数量级。

---

## 6 · 故障速查表

| 症状 | 最可能的原因 | 一条命令验证 |
|---|---|---|
| `tailscale netcheck` 的 `UDP: false` | UDP TPROXY 劫走 STUN | `nft list chain inet fw4 mangle_output` 看有无 41641 规则 |
| `netcheck` 的 `IPv4:` 是机场 IP | `router_self_proxy=1` 代理了 tailscaled | `grep PROCESS-NAME /etc/openclash/config/*.yaml` |
| `tailscale ping` 一直 `via DERP` | 打洞失败 | 看 §1 判定 A/B |
| 全屋断网、路由器自己正常 | `table 52` 灌了 LAN 网段 | `ip route show table 52` |
| 全屋断网、路由器也 ping 不通但 ARP 正常 | `src_valid_mark` 或防火墙 zone | `sysctl net.ipv4.conf.all.src_valid_mark` |
| `tailscale status` 报 `NoState` / `is starting` | 状态文件损坏 | 看日志有无 `profile not found` |
| IPv6 地址有但 `netcheck` 不显示 | tailscaled 没重新 netcheck | `/etc/init.d/tailscale restart` |
| 重启后 IPv6 直连消失 | `accept_ra` 被重置 | `cat /proc/sys/net/ipv6/conf/br-lan/accept_ra` |
| 打洞通了但访问页面很慢 | 走的是 DERP 不是直连 | `tailscale ping` 看 `via` 后面是什么 |
| 境外站全部 5 秒超时 / `000`，国内站正常 | **代理节点自己挂了**，不是 IPv6 也不是规则 | 见下方「节点 A/B」 |
| 开 `ipv6_dns=1` 后代理变慢 | mihomo 对节点域名也解析 AAAA，v6 不通时多等一轮 | 见下方「AAAA 拖累」 |
| **有 `240e:` 地址但 `ping6` 全丢** | **旧 PD 前缀的 SLAAC 地址没清**（换前缀后必现） | `ping6 -S <新前缀地址>` 通就实锤，见 §3.7 ④ |
| **`netcheck` 里 IPv6 带 `(local)` 不带 `(stun)`** | 同上，地址在网卡上但没通 STUN | `tailscale debug netmap` 看 endpoint 标记 |
| **打洞时断时续、`direct` 但存活几十秒到几分钟** | 路由自身 UDP 走代理，映射端口被改写 | `curl -s https://www.cloudflare.com/cdn-cgi/trace \| grep ^ip=` 看是不是机场出口，见 §4.12 |
| **Surge 里 `100.64.0.0/10` 有两条规则** | 前面那条 `DIRECT` 把后面那条废掉 | `grep '100.64.0.0/10'` 数一下行数，见 §8.4 |

### 6.1 节点 A/B（境外全挂时第一步，别急着改配置）

mihomo 日志里出现这种行就是在报节点连不上：

```
[TCP] dial Google (match RuleSet/google) mihomo --> dns.google:443 error:
  pq.aws55.yydjc.top:443 connect error:
    dial tcp [2406:da14:...]:443: i/o timeout
    dial tcp 13.113.148.157:443: i/o timeout
```

**两个 `i/o timeout` 并列 = IPv4 和 IPv6 都不通 = 节点/IP 层面的问题**，与本地配置无关。

验证方法（运行时切换，不改文件，可秒回滚）：

```sh
S=$(awk '/^secret:/{print $2}' /etc/openclash/proxy.yaml | tr -d '"')
# 1. 看组链路：AI → Select → 具体节点
curl -s -H "Authorization: Bearer $S" http://127.0.0.1:9090/proxies/AI     | grep -o '"now":"[^"]*"'
curl -s -H "Authorization: Bearer $S" http://127.0.0.1:9090/proxies/Select | grep -o '"now":"[^"]*"'
# 2. 切一个别的节点
printf '{"name":"<另一个节点名>"}' > /tmp/sw.json
curl -s -X PUT -H "Authorization: Bearer $S" -H "Content-Type: application/json" \
  --data-binary @/tmp/sw.json http://127.0.0.1:9090/proxies/Select -w "%{http_code}\n"
# 3. 复测 + 切回
curl -s -o /dev/null -w "%{http_code}/%{time_total}\n" --max-time 8 https://www.google.com/
```

**注意**：`printf` 拼 JSON 时节点名的 emoji 必须字节精确。稳妥做法是先从
`/proxies/<组>` 的 `"all"` 数组里 `grep` 出原名（带引号），直接拼进 JSON，不要手打 emoji。

### 6.2 `ipv6_dns=1` 对代理的副作用

开了 `ipv6_dns=1` 后顶层 `ipv6: true`（`yml_change.sh:582`），mihomo 连接**代理服务器域名**时
也会解析 AAAA 并尝试 IPv6。若家宽到境外的 IPv6 路径不通，Go 的 Happy Eyeballs
会在 IPv4 之后约 300ms 并发 IPv6，最坏情况是每次建连多等一轮超时。

诊断：

```sh
S=$(awk '/^secret:/{print $2}' /etc/openclash/proxy.yaml | tr -d '"')
curl -s -H "Authorization: Bearer $S" "http://127.0.0.1:9090/dns/query?name=<节点域名>&type=AAAA"
```

有 AAAA 返回就说明会走这条路。影响通常只有几百毫秒，**不值得为此关掉 IPv6**
（关了方法②就废了）；但排障时要记得把它算进延迟账。

---

## 7 · 与 dsh-remote / 其他远程工具的关系

另外还有一套 `dsh-remote`（WebRTC：LAN → P2P → TURN → Relay）。
两者**互不干扰**，但容易混淆：

| | Tailscale | dsh-remote |
|---|---|---|
| 传输 | WireGuard over UDP（或 DERP 的 TCP 443） | WebRTC（UDP） |
| 中继 | 自己的 DERP（海外） | 作者的 TURN（腾讯云，国内） |
| 端口 | 41641/udp | 随机高位 |
| 数据面是否经过 OpenClash | 是（需要 §3.3/§3.4 处理） | 是（TURN 域名已加 `DIRECT`） |
| 打洞失败时 | 回落 DERP（慢） | 回落 TURN（国内，103ms，够用） |

**关键结论**：`dsh-remote` 的 TURN 在**国内**腾讯云，所以它天然不受 CGNAT 影响
（TURN 就是中继，本来就不需要打洞）。而 Tailscale 的 DERP 在海外，
所以「Tailscale 慢、dsh-remote 快」不是配置问题，是**中继位置问题**。

**改 Tailscale 配置时不要动 dsh-remote 的规则**：

```yaml
  - DOMAIN-SUFFIX,r2049.cn,DIRECT      # dsh-remote 的控制面 + TURN，别删
```

```yaml
fake-ip-filter:
  - "+.r2049.cn"                        # 让 TURN 拿到真实 IP，别删
```

### 7.1 ⚠️ 装了 Tailscale 之后，dsh-remote 会掉出 LAN 档（2026-12-12 实测）

**症状**：装了 Tailscale 并登录之后，dsh-remote 明明在同一个局域网里，
连接方式却从「局域网直连」变成「P2P」甚至「Relay」。手机端详情页显示的端点
不再是 `192.168.x.x`，而是公网或 `100.x` 地址。

**根因**（读 `ds-harness-remote/dist/index.js` 确认）：

```js
// 1) 候选地址的打分：真实网卡 450~500，tailscale 接口记 0 分
const interfaceScore = tailscale ? 0 : physicalInterfaceScore(name2);
// 2) 更关键的一步：系统路由优先级会直接影响候选顺序
score: interfaceScore + (isPrivate(ip) ? 1e3 : 0) + (routePreference.get(ip) ?? 0)
```

而 Windows 上 Tailscale 装完会把 `InterfaceMetric` 设成 **5**，
WLAN 默认是 **35** —— 于是 Tailscale 的 `100.x`（在代码里被判为 `cgnat` scope）
优先于真实网卡的 `192.168.x`（`private` scope）被选中：

```js
// LAN 档要求两端都是 private，cgnat 属于「明确非 LAN」
function isExplicitlyNonLanScope(s) { return s === "public" || s === "cgnat" || s === "reserved"; }
```

所以「明明在同一个局域网却显示 P2P」不是 dsh-remote 的 bug，
是它拿去打洞的地址被系统路由表带偏了。

**修法**（不动 Tailscale 功能，只调优先级）：

```powershell
# 真实网卡优先，Tailscale 降到最低
Set-NetIPInterface -InterfaceAlias WLAN      -AddressFamily IPv4 -InterfaceMetric 1
Set-NetIPInterface -InterfaceAlias Tailscale -AddressFamily IPv4 -InterfaceMetric 500
```

**判据**：手机端「设备 → 连接信息」应显示

```
连接方式   局域网直连
候选路径   host · private → host · private
手机端点   192.168.x.x:port
电脑端点   192.168.x.x:port
```

**换环境要重做**：网卡名字（`WLAN` / `Wi-Fi` / `以太网`）和 metric 数值都要重取，
用 `Get-NetIPInterface -AddressFamily IPv4` 先看现状。

> **不是非改不可**：实测另一台设备走 IPv6 时是 `host · public → host · public`、
> 5ms，比 LAN 的 12ms 还快。也就是说 IPv6 直连这条路本来就很好，
> 只有「必须走 IPv4 内网」的场景才需要动 metric。

### 7.2 Alma 的 mobile relay 也有同样的问题，但方向相反

Alma 的移动中继在**手机开着 Surge 时**几乎打不通（几十秒断一次），
关掉 Surge 之后立刻稳定（可连续数分钟）。

原因不是 Surge 本身，而是 Surge 的 TUN 让 Alma 拿不到手机的真实 IPv6 候选，
只能退到 IPv4 打洞。关掉之后手机的全球 IPv6 暴露出来，两端直接可路由，
反而比打洞更稳。

**结论**：「Alma 要不要开 Surge」和「dsh-remote 要不要走 LAN」是两个独立的取舍，
不要试图用同一个配置同时满足 —— 真要在意，就接受其中一个降级。

---

## 8 · 设备专属附录（换设备要重做）

### 8.1 小米路由器（`xiaomi.router.*` 固件）

**登录**（Web 端无 CSRF，直接 POST）：

```
nonce    = "0_" + MAC + "_" + unixtime + "_" + random
password = SHA1( nonce + SHA1(明文密码 + key) )
POST /cgi-bin/luci/api/xqsystem/login
     form: username=admin&password=<上面的password>&logtype=2&nonce=<nonce>
→ {"code":0,"token":"<stok>","url":"/cgi-bin/luci/;stok=<stok>/web/home"}
后续请求: /cgi-bin/luci/;stok=<stok>/api/<path>
```

`key` 硬编码在 `/cgi-bin/luci/web` 的内联 JS 里，**每个固件版本可能不同，必须现取**：
`curl -s http://<路由器IP>/cgi-bin/luci/web | grep -o "key='[a-f0-9]*'"`

**错误的密码格式**会返回 `{"code":1582,"msg":"Invalid nonce"}`（注意不是「密码错误」）。

**可用 API（精简版固件，很多接口 404）**：

| 接口 | 方法 | 说明 |
|---|---|---|
| `xqnetwork/wan_info` | GET | WAN/LAN/IPv6 全部信息（**最有价值**） |
| `xqnetwork/set_wan6` | POST `wanType=native\|off` | 开关 IPv6。空参返 `code:1502 输入不能够为空`，据此确认参数名 |
| `xqnetwork/dmz` | GET | DMZ 状态 |
| `xqnetwork/portforward` | POST | 端口转发列表 |
| `xqnetwork/add_redirect` | POST | 加转发规则 |
| `xqnetwork/delete_redirect` | POST | 删规则 |

**⚠️ 三个致命坑**：

1. **`proto` 必须传数字字符串**：`'1'`=TCP，`'2'`=UDP。
   传 `'udp'` 会被静默当成 `1`（TCP），**不报错**，你以为配对了其实配成了 TCP。
2. **`delete_redirect` 不按 `name` 定位，它删列表第一条。**
   用 `name=不存在的规则名` 去删，会把**第一条真实规则**删掉。
   本项目就是因此误删了 `tailscale-udp`。→ **这套 API 只增不删，改规则用「先记录、后重建」。**
3. **小米 LAN 侧没有 UPnP IGD**（SSDP 探测无响应），
   所以 `tailscale netcheck` 的 `PortMapping:` 恒为空是正常的，不是故障。

### 8.2 电信光猫（`TEWA-*` / 天翼网关）

- `:80` 是 LuCI 风格页面，`login.js` 里 `checkPassword()` 只校验长度 ≥5，**明文提交**（字段 `psd`）
- `:8080` 是天翼宽带家庭网关，`POST login.cgi`，密码要 **base64(utf8 明文)**
- 默认账号 `useradmin`，密码在机身贴纸
- **登录失败 3 次会锁 1 分钟**（`LoginFailThreeflag` / `disablePass`）
- 贴纸密码可能被装维通过 ITMS 远程改过，此时 `useradmin` 进不去，
  需要宽带账号 + 服务密码，或找装维要超管账号
- 端口映射菜单位置：应用 → 高级 NAT 配置 → 虚拟主机配置
- 字段：应用名称 / 协议 / 外部端口 / 内部端口 / **内部 IP = 下一跳设备的 WAN 口地址**（不是软路由地址）
- WAN 名称要选「上网」连接（含 `INTERNET` / `VID_41`），**不要选 TR069 / VOIP / IPTV**

**判断是不是 CGNAT**：这个页面上 WAN 侧 IPv4 若在 `100.64.0.0/10`，就是 CGNAT。

### 8.3 Surge（iOS）的 Tailscale 策略

```ini
[Proxy]
Home Tailnet = tailscale, section-name=home

[Tailscale home]
auth-key = tskey-auth-xxxxx        # 或 interactive-login = true
hostname = iphone-surge
magic-dns-short-name = true        # 6.1.0+
exit-node = none
underlying-proxy = DIRECT          # ★ 必须 DIRECT（默认就是），改成代理会强制 DERP-only
derp-only = false                  # ★ 必须 false，true 就永远不打洞
mtu = 1280
# listen-port = 41641              # 6.1.0+；只在「家里有公网 IPv4 + 固定端口映射」时才需要
# allow-peer-access = true         # 只影响「别人主动连我」，与打洞无关，见 §4.2

[Rule]
IP-CIDR,100.64.0.0/10,Home Tailnet,no-resolve
DOMAIN-SUFFIX,<你的tailnet>.ts.net,Home Tailnet
```

**两个「一改就废掉打洞」的参数**（文档里容易漏，实测有效）：

| 参数 | 误设后果 | 正确值 |
|---|---|---|
| `underlying-proxy = <某代理>` | Surge 停用 direct 物理 UDP socket，**强制只走 DERP** | `DIRECT`（默认） |
| `derp-only = true` | 直接放弃打洞 | `false`（默认） |

**`listen-port` 什么时候有用、什么时候是废操作**：

- ✅ 有用：家里有公网 IPv4，在光猫/路由器上把该端口 UDP 映射到设备
- ❌ 无用：手机在蜂窝网上，运营商 CGNAT 不会给你保留端口 —— 常见情况就是这种，
  所以**不设 listen-port**（设了也不会生效，只是看着像配对了）

**IPv6 场景下这两个参数全部无关**：IPv6 地址全球可路由，双方同时出站就能打通，
不需要固定端口、不需要映射、也不需要 `allow-peer-access`。

**关键坑**：`auto-add-magic-dns-rule`（默认 true）只自动路由 MagicDNS 后缀与各 peer 的 /32，
**不覆盖子网路由**。所以要么显式加 `IP-CIDR,<内网网段>,Home Tailnet,no-resolve`，
要么直接访问节点的 tailnet IP（`100.x`），后者更稳。

规则模式必须是**规则模式**，全局模式下规则不生效。

### 8.4 同一条 CIDR 写了两遍，前面那条不动声色地把后面那条废掉（2026-12-12 真实事故）

Surge 的 `[Rule]` **自上而下，先命中先走**。真实清单里同时存在：

```ini
IP-CIDR,100.64.0.0/10,DIRECT,no-resolve        # ← 前
IP-CIDR,100.64.0.0/10,TailscaleNet,no-resolve  # ← 后，永远不生效
```

后果：**所有发往 tailnet 的包都被判成 DIRECT 直接扔出去**，根本不进 Tailscale 隧道。
表面上「规则我加了」，实际上隧道形同虚设，`tailscale ping` 会走到 DERP 或者干脆不通。

**判据**：`grep '100.64.0.0/10' <profile>` 输出多于一行 → 必有一条是死规则。
删掉 `DIRECT` 那条，只留指向 `tailscale`/`TailscaleNet` 策略的那条。

> ⚠️ **不要给 `100.64.0.0/10` 加 DIRECT**。
> 这个网段就是 tailnet 本身，`DIRECT` 等于告诉 Surge「这些包不走隧道」。
> 需要直连的是 **Alma/herdr 这类应用自己的中继域名**（如 `DOMAIN-SUFFIX,alma.now,DIRECT`），
> 那两个是完全不同的事，别混在一起。

---

## 9 · 一页纸总结

```
① 先查光猫 WAN IPv4 是不是 100.64/10
   是 → CGNAT，IPv4 打洞死路，跳到 ③
   否 → 走 ②

② 有公网 IPv4：
   光猫 UDP 41641 → 下一跳WAN口
   小米 UDP 41641 → 软路由
   软路由 --port=41641
   验收: tailscale debug restun 出现 stun4localport

③ 有 IPv6：
   小米 set_wan6=native
   软路由 accept_ra=2
   tailscale netcheck 出现 "IPv6: yes"
   验收: tailscale ping 显示 via [240e:...]

④ 无论走哪条，OpenClash 这一侧必须做两件事：
   PROCESS-NAME,tailscaled,DIRECT      （否则公布机场 IP）
   nft insert rule inet fw4 mangle_output \
       meta l4proto udp udp sport 41641 counter return   （否则 STUN 全 timeout）

   走 IPv6 还要加第三件：
   fake-ip-filter 加 "rule-set:cn"      （否则国内也拿不到 AAAA，见 §4.11）

⑤ 绝对不做：
   --accept-routes（table 52 事故）
   Windows 当子网路由器
   在 openclash_mangle 加绕过规则（那是 forward 链）
   给 DERP IP 段加 DIRECT
   只开 ipv6_dns 就以为国内有 AAAA（§4.11）

⑥ 持久化三件套：sysctl.d / rc.local / cron watchdog

⑦ IPv6 直连的副作用：数据面完全绕过 OpenClash，
   所以境外域名必须从 DNS 层掐掉 AAAA，否则会走 IPv6 直连逃逸分流。
```
