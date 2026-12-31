---
name: openclash-router
description: 通过 SSH 操作 OpenWrt/iStoreOS 路由器上的 OpenClash —— 改配置、加节点、调分流规则、切换运行模式、配 DNS、排查代理不通、清理内存、管理订阅。只要用户提到软路由、路由器、旁路由、OpenClash、Clash、Mihomo、机场节点、订阅、分流、DNS 泄露、代理连不上，或让你看/改家里的网络设备配置，就应该使用这个技能——即使用户没有明说"OpenClash"或"路由器"。它负责环境准备（自动装依赖）、建立免密 SSH 连接、安全改配置与回滚。
---

# OpenClash 路由器操作

通过 SSH 管理装了 **OpenClash** 的 **OpenWrt / iStoreOS** 路由器。

### 实测基线（2026-12-29；升级后请重新 `probe`，不要照抄）

| 项 | 当前读数 |
|---|---|
| 系统 / 防火墙 | iStoreOS 25.12.7 · 内核 6.12.122 · `fw4`（nftables） |
| 网络角色 | 旁路由（`network.wan.disabled=1`） |
| 插件 / 内核 | OpenClash 启用 · `core_type=Meta` · `smart_enable=0` · `Mihomo Meta alpha-g6256b43`（非 Smart） |
| 运行模式 | `fake-ip` + `rule` · 源配置 `/etc/openclash/config/proxy.yaml` · API 端口 `9090` |
| 关键 UCI | `router_self_proxy=1` · `enable_redirect_dns=1` · `lan_ac_mode` 空 · `ipv6_enable=0` · `ipv6_dns=0` · `dhcp.dnsmasq.filter_aaaa=0` · `filter_aaaa_dns=0` · `enable_geoip_dat=1` |
| 自定义防火墙钩子 | `/etc/openclash/custom/openclash_custom_firewall_rules.sh` 仅 `exit 0`（无额外规则） |
| 覆写模块 | 仅 `default` 一条且 `enable=0` |

> 上表是**观测快照**，不是要照着设的目标值；动手前仍以 `$OC probe` 与 `uci get` 的当场读数为准。

---

## 0 · 三条底线（先记住这个）

1. **改的是用户的路由器，不是这个仓库。** 改错了用户全家断网，
   且 `git revert` 救不了路由器 —— 回滚只能靠路由器上的备份文件。
2. **没有用户的明确命令，不改任何东西。** 用户的澄清、补充、"可以改 false"
   都**不是执行授权**；只有「干 / 改吧 / 按这个来」才算。歧义就问，别猜。
3. **回复里永远不要出现密码。**

> 深层原因：本仓库只是**工具**，真正要改的是路由器上的运行状态。
> 仓库的 CI 全绿不代表路由器改对了；`git revert` 也回滚不了路由器。

### ⚠️ 接手「别的 AI / 别人改坏了」的现场（高频真实场景）

用户常这么说：「**之前那个 AI 把我的 OpenClash 搞坏了，显示在运行但上不了网**」。

这类现场有三条铁律，违反任何一条都会白干甚至更糟：

1. **先取证，再动手。** 第一时间找**备份**做 diff —— 而不是靠日志猜、靠现象猜。
   路由器上通常有历史备份（`/etc/config/openclash.bak-*`），diff 一次就能把
   「谁改了什么」全部列出来。**没有 diff 就没有结论。**
2. **不要怀疑用户说没坏的东西。** 用户说「节点没问题」就是没问题。
   别去批量测节点、别去改节点，先把**配置层**的差异查清楚。
3. **别用「切换可用节点」掩盖问题。** 切节点能让网络暂时通，但那是**绕过**不是**修复**，
   真正的配置损坏依然在，下次重启/订阅更新照样复发。

> 本技能 §10 就是为此写的完整排错流程 —— 接手损坏现场时**先读它**。

---

## 0.5 · 经验回流（踩过的坑必须回到仓库）

**本地记一笔不算沉淀，写进本仓库才算。** 每次实操解决的问题都是这个技能的增量 ——
只留在对话记录或本地笔记里，下一个用它的 agent 照样会再踩一遍，
技能本身一行都没长。这是本仓库唯一的进化方式。

### 什么时候必须回灌

出现下面任一项，就**在收尾汇报时主动提出回灌**（不必等用户开口）：

| 触发了什么 | 回灌到哪 |
|-----------|---------|
| 环境坑（工具/路径/编码/权限/组件依赖/平台差异） | §4 环境坑 |
| 照文档做会做错 —— 流程有缺口 | §1 标准流程 或 §2 铁律 |
| 摸清某字段/选项的真实语义（文档没写、或写了但不对） | §3 + 对应章节 |
| 定位出一类故障的判据（症状 → 根因） | §10 排错流程 |
| 攒出可复用的任务配方（加节点/换订阅/清内存…） | §5 常见任务要点 |
| 发现某判据会误报、假判负 | 该判据所在小节，写清「假信号长什么样」 |
| **用户纠正了我的做法** | 说明文档没写清 → 改对应章节 |

> 最后一条最容易被放过：用户说「你这样不对」时，先别急着认错收工 ——
> **文档里缺了哪一句才导致我这么做？** 补上那一句，这个纠正才不止生效一次。

### 怎么写（三条硬要求）

1. **写症状原文，不写结论。** 贴真实报错、真实路径、真实命令输出。
   「会报错」没用；「报 `C:\...\PortableGit\etc\...` 不是当前生效配置」才能让人一眼认出来。
2. **给判据，不给形容词。** 「可能有问题」→「错误信息含 `PortableGit` 就是这个坑」。
   判据要能区分**真故障**和**假信号** —— 这是最有价值的一层。
3. **写清误判方向。** 这个坑会把人引向哪里？（例：误判成「路由器没备份」→ 去动设备）
   说清误判方向，才拦得住下一个人。

### 不该回灌的

- 一次性内容：密码、token、某台设备的临时 IP/端口、临时备份文件名
- 没验证的猜测（「可能是 DNS 问题」）—— 验证过再写，或显式标 `待验证`
- 与主任务无关的仓库治理（CI 美化、目录整理）—— 本仓库刻意保持薄，见 §9

### 收尾四步（固定动作）

```bash
# ① 改 SKILL.md 对应章节
#    README 最多加一句 + 指向 SKILL.md（仓库纪律见 §9）
# ② 跑仓库闸门
python tests/check_secrets.py        # 凭据红线
python -m py_compile scripts/oc.py   # 脚本语法
# ③ 提交（commit message 写清：症状 / 原因 / 危害 / 修法）
git add -A && git commit
# ④ 推送 —— 单独问用户确认（push 是独立确认项，见 §1 末）
git push origin main
```

> **本地笔记 ≠ 回灌。** 本地记录只是草稿，仓库里的才是别人的起点。
> 收尾汇报必须明确落在两种说法之一：「这条已回灌到 §X」或「这条建议回灌，要推吗」。
> **不许只在本地记一笔就完事** —— 那等于让这个坑继续留给下一个人。

---

## 1 · 标准流程（改配置就这么几步）

```bash
OC="python $SKILL/scripts/oc.py"     # $SKILL = 本技能目录

# ① 只读侦查（随时可做，不需授权）
$OC doctor          # 环境自检（首次会引导配置连接）
$OC probe           # 状态总览：系统/内存/模式/端口/配置/防火墙/日志

#    拿到现状后，给用户「改什么 / 改成什么 / 怎么回滚」的表格，等确认

# ② 改前检查 + 拉源文件（一定改源文件，不是运行配置 —— 见 §2 铁律 1）
#    ⚠️ Windows / Git Bash 先执行 §4「客户端侧」那条 export，
#       否则下面的 /etc/... 会被改写成 C:\...\PortableGit\etc\... → safety 假判负、pull 报文件不存在
$OC safety --config /etc/openclash/config/proxy.yaml   # 有备份? 目标对? 核心在跑?
$OC pull /etc/openclash/config/proxy.yaml ./work/proxy.yaml

# ③ 本地编辑（Python 精确匹配，保留缩进/注释；不要用 sed）

# ④ 部署前检查 + 内核校验（两个闸门，都要过）
#    为什么两个：实测 clash -t 只抓 YAML 语法错，**不查存在性/完整性**：
#      · 文件不存在  → 照样报 "test is successful"
#      · 50638 字节截断到 1000 字节 → 照样报 successful
#    所以先 deploy-check 自己查，再用 clash -t 补语法检查。
$OC push ./work/proxy.yaml /tmp/proxy.yaml     # push 会自动核字节数
$OC deploy-check --local ./work/proxy.yaml --remote /tmp/proxy.yaml
#    D1 远端存在非空 / D2 字节数一致 / D3 关键段落齐全 —— 全过才继续
$OC run "/etc/openclash/clash -t -d /etc/openclash -f /tmp/proxy.yaml"
#    “test is successful” 且退出码0 才继续；不过就查官方文档（§3）
#    注：这里验的是**待部署的新文件**（部署前闸门）。OpenClash 官方
#        文档里的同款命令验的是当前 config_path（诊断用），两者互补。

# ⑤ 备份 → 替换 → 重启
$OC run "cp -a /etc/openclash/config/proxy.yaml \
         /etc/openclash/config/proxy.yaml.bak-\$(date +%Y%m%d-%H%M%S)"
$OC push ./work/proxy.yaml /etc/openclash/config/proxy.yaml
$OC run "/etc/init.d/openclash restart"
#    restart 没有「前台」选项，它内部是同步+异步混合（实测 init 源码）：
#      同步完成：Step 1-3 —— 含 yml_change.sh 重新生成运行配置（返回时已完成）
#      后台进行：Step 4 注册核心（procd，不等进程）+ Step 6 等就绪/建防火墙（带 &）
#    ⇒ restart 返回时「配置已写到文件层面」，但「运行时未就绪」→ 必须自己轮询（⑥）

# ⑥ 二级闸门：等就绪 + 三查（restart 返回 ≠ 核心可用）
#    6a 等就绪：就绪判据 = 核心 API 的 /group 返回 200（与 init 脚本同标准）
$OC run 'SEC=$(uci get openclash.@openclash[0].dashboard_password)
         PORT=$(uci get openclash.@openclash[0].cn_port)
         for i in $(seq 1 30); do
           code=$(curl -m 5 -s -o /dev/null -w "%{http_code}" \
                  -H "Authorization: Bearer $SEC" \
                  http://127.0.0.1:$PORT/group)
           [ "$code" = "200" ] && echo "就绪（${i}s）" && break
           sleep 1
         done; [ "$code" = "200" ] || echo "⚠️ 30s 未就绪（HTTP $code）"'

#    6b 查错误日志（重启失败会在这暴露）
$OC run "tail -30 /tmp/openclash.log | grep -E 'level=(error|fatal)' || echo '无 error/fatal'"

#    6c 真实链路（最关键：核心活着 ≠ 流量能出去）
#        前提：router_self_proxy=1（路由器自身流量走代理）。若为 0，此测试只验直连。
$OC run "curl -s -o /dev/null -w '真实链路 HTTP %{http_code} 耗时 %{time_total}s\n' \
         --max-time 10 https://www.gstatic.com/generate_204"
#    6c 期望 204；返回 000/超时 = 代理不通（节点/订阅/规则问题）

# ⑦ 清理临时文件（/tmp 是内存盘，别堆垃圾）
$OC run "rm -f /tmp/proxy.yaml"

# ⑧ 汇报：改了什么 + 备份路径 + 回滚命令
```

**为什么这个顺序**：④ 在 ⑤ 前面 → 语法错不会导致断网；备份在替换前 → 有退路；
⑥ 单独一步 → **restart 返回 ≠ 核心就绪**（它只保证配置已重新生成，
就绪是后台在做的）——文件写对只是前提，运行时真就绪才算成。

**重载方式的选择**（改了什么决定用哪个 —— 依据 OpenClash 官方「热生效 vs 需重启」表）：

| 改了什么 | 用什么重载 | 会重新生成运行配置吗 | 延迟 |
|---------|-----------|------------------|------|
| 源配置 `config/<name>.yaml` | `/etc/init.d/openclash restart` | ✅ 是（跑 `yml_change.sh`） | ~3-5s |
| 端口 / TUN / DNS / 覆写 | 同上（需重启核心） | ✅ | ~3-5s |
| 防火墙规则 | `/etc/init.d/openclash reload` | ❌ 只重建防火墙链 | 即时 |
| **访问控制（黑白名单）** | **需 restart**（重建防火墙链）⚠️ | — | ~5s |
| 代理模式 / 日志级别 / Sniffer / 规则 | 内核 API `PATCH /configs` | ❌ 热改 | 即时 |
| 策略组选择 | 内核 API `PUT /configs` | ❌ 热改 | 即时 |

⚠️ **OpenClash 的 `reload` 只重建防火墙链，不重载配置文件。**
OpenWrt 官方对 `reload` 的通用语义是「重载配置（通常发 SIGHUP）」，
但 OpenClash 的实现是防火墙专用 —— 所以改了源配置**必须用 `restart`**，
否则改动进不去运行配置。

```
改了什么              → 重载方式
─────────────────────────────────────────
源配置 yaml           → restart（必须）
端口/TUN/DNS/覆写     → restart
访问控制黑白名单       → restart
防火墙规则            → reload（即时）
代理模式/日志/Sniffer → API PATCH /configs
策略组选择            → API PUT /configs
```

**push 是独立确认项**：用户说「改吧」只授权本地/设备改动；说「推」才 `git push`。

---

## 2 · 五条铁律

1. **改源文件，不改运行配置。**
   `/etc/openclash/config/<name>.yaml` 是源文件（人工维护、带注释）；
   `/etc/openclash/<name>.yaml` 每次启动由 Ruby 重新生成，改它等于没改。
   路径用 `uci get openclash.@openclash[0].config_path` 确认。

2. **改前备份，把回滚方式告诉用户。** 路由器没有 git ——
   `cp -a` 的备份是唯一退路，用户要能自己退回去。

3. **先校验再替换，改后用二级闸门确认就绪。** 校验有两道，缺一不可：
   `deploy-check`（存在/字节数/关键段落）+ `clash -t`（语法）。
   ⚠️ **`clash -t` 单独用不可信** —— 实测它对**不存在的文件**和**截断的文件**
   都报 `test is successful`（只抓 YAML 语法错）。不通过绝不覆盖；
   `restart` 会立即返回（内部是后台的），必须用 §1 ⑥ 等就绪
   （`/group` 返回 200）+ 查日志 + 真实链路测试才算成功。

4. **防失联。** 改防火墙/DNS/SSH 前想清楚「改坏了怎么连回来」：
   - 改 SSH/dropbear 最后做，别弄断当前会话
   - 重启用 `restart` 别用 `stop`
   - 改防火墙前确认还有一条不经代理的路径

5. **公开仓库，凭据零容忍。** 真实 IP/密码/token 一律占位值
   （`192.0.2.x`、`REPLACE_WITH_*`、`<你的密码>`）。

---

## 3 · 领域知识查官方，禁止凭记忆

配置字段编错会**直接把用户的网络搞挂**。凡涉及「某选项什么意思」「为什么这个
规则不生效」「这个报错啥原因」，**先查官方，不要凭记忆作答**。

**按问题层次选源**（越靠后越底层、越权威，也越难读）：

| 问题属哪个层 | 查哪里 | 为什么是这个 |
|------------|--------|------------|
| **① OpenClash 插件层**<br>UCI/LuCI 选项、防火墙链、覆写模块语法、订阅处理 | [OpenClash 官方知识库](https://github.com/vernesong/OpenClash/blob/master/.github/skills/openclash-user-guide/SKILL.md) | 它讲的是「插件怎么把 UI 选项变成 Mihomo 配置」 |
| **② Mihomo 配置层**<br>字段含义/取值、DNS 策略、分流规则、各代理协议参数 | [Mihomo Wiki](https://wiki.metacubex.one/config/) · [Meta-Docs 仓库](https://github.com/MetaCubeX/Meta-Docs/tree/main/docs/config) | 配置字段的**权威定义**（Meta-Docs 按 config/dns、config/proxies、config/rules… 分类） |
| **③ 内核实底层**<br>「为什么这个字段不生效」、行为细节、边界 | 看当前用的是哪个内核（见下方「先分内核」） | 文档没写清的，源码是唯一真相（见下方定位表） |
| **④ 已知问题/报错** | [OpenClash Issues](https://github.com/vernesong/OpenClash/issues)（插件侧）· [Mihomo Issues](https://github.com/MetaCubeX/mihomo/issues)（内核侧） | 先搜再问；优先看作者/维护者回复与高赞方案 |

> ⚠️ 先判断问题在哪一层 —— 把「插件层」的问题拿去查内核文档、
> 或把「内核行为」问题当成插件 bug，都会绕远路。

### 先确认当前内核（不要凭记忆假设）

OpenClash 可选用上游 Meta 内核，或作者改装的 Smart 内核（多一个 `smart` 策略组 + LightGBM）。
**查文档前先实测当前用的是哪个**：

```bash
$OC run "uci get openclash.@openclash[0].core_type"   # Meta 或 Smart
$OC run "/etc/openclash/clash -v | head -1"           # 版本串含 alpha-smart 才是 Smart
```

当前软路由实测：`core_type=Meta`，`smart_enable=0`，
版本串 `Mihomo Meta alpha-g6256b43 linux arm64 with go1.26.12`（无 `alpha-smart`）。

| | Meta（当前在用） | Smart（作者 fork） |
|---|---|---|
| 仓库 | [MetaCubeX/mihomo](https://github.com/MetaCubeX/mihomo/tree/Alpha) | [vernesong/mihomo](https://github.com/vernesong/mihomo/tree/Alpha)（**fork** 自上游，加 Smart） |
| 特性 | 官方全部功能 | 上游全部 + `smart` 策略组 + LightGBM 模型 |
| 源码关键路径 | 上游同目录 | `component/smart/`（weight/store/lightgbm）· `adapter/outboundgroup/smart.go` |
| Issues | [Mihomo Issues](https://github.com/MetaCubeX/mihomo/issues) 可用 | ❌ **无 Issues 通道**（`has_issues=false`）→ 去 OpenClash Issues |

当前 `Meta` 内核的字段含义、DNS 策略、分流规则、协议参数，一律以上游
[Meta-Docs](https://github.com/MetaCubeX/Meta-Docs/tree/main/docs/config) /
[Mihomo Wiki](https://wiki.metacubex.one/config/) 与 `MetaCubeX/mihomo` 源码为准。
只有当实测 `core_type=Smart` 且版本串含 `alpha-smart` 时，才去查 `vernesong/mihomo` 的
`adapter/outboundgroup/smart.go` 与 `component/smart/`（上游文档没有 `type: smart` 字段）。

### 怎么取用（可照抄）

```bash
# ① 插件层：整份抓下来 grep（比网页里翻快）
curl -sL -o /tmp/oc-guide.md \
  https://raw.githubusercontent.com/vernesong/OpenClash/master/.github/skills/openclash-user-guide/SKILL.md
grep -n "关键词" /tmp/oc-guide.md && sed -n '120,160p' /tmp/oc-guide.md

# ② 配置层：Meta-Docs 是纯 markdown，可直接抓单个字段页
curl -sL -o /tmp/md.md \
  https://raw.githubusercontent.com/MetaCubeX/Meta-Docs/main/docs/config/dns/index.md
grep -n "fake-ip\|nameserver-policy" /tmp/md.md

# ② 配置层：完整配置示例（不知道某段该怎么写时，看这个比看字段表快）
curl -sL -o /tmp/mihomo-config.yaml \
  https://raw.githubusercontent.com/MetaCubeX/mihomo/Alpha/docs/config.yaml

# ③ 内核层：在源码里定位实现（比读全仓快）
#    Meta：https://github.com/search?q=repo%3AMetaCubeX%2Fmihomo+关键词&type=code
#    Smart（仅当实测是 Smart 内核）：https://github.com/search?q=repo%3Avernesong%2Fmihomo+关键词&type=code
```

### ③ 内核实底层 · 关键词 → 源码位置

问题渗到「文档没说清、字段不生效」时，去源码找答案。
**先确认内核**（上方）—— 当前 `Meta` 内核去 `MetaCubeX/mihomo`；仅当实测为 Smart 时去 `vernesong/mihomo`。
常见入口（两边目录结构同源）：

| 想查什么 | 去哪个目录 |
|---------|-----------|
| 配置解析/校验（字段为何报错） | `config/` |
| 规则引擎（DOMAIN/GEOIP/RULE-SET 如何匹配） | `rules/` · `adapter/` |
| DNS（fake-ip、nameserver-policy、fallback 行为） | `dns/` · `component/resolver/` |
| 入口/TUN/透明代理 | `listener/`（含 `sing_tun/`） |
| 代理协议实现（vless/hysteria/tuic…） | `adapter/outbound/` |
| **Smart 策略组 / LightGBM**（仅 Smart 内核） | `adapter/outboundgroup/smart.go` · `component/smart/` |
| 完整配置示例 | [`docs/config.yaml`](https://github.com/MetaCubeX/mihomo/blob/Alpha/docs/config.yaml) |

> 注：`MetaCubeX/mihomo` 的仓库 description 字面显示成别的东西（实测是无关内容），
> **但仓库本体就是内核**（分支用 `Alpha`/`Meta`，主题是 Go）。别被 description 劝退。

**查不到就说查不到**，把链接给用户自己看 —— 禁止编造字段名、选项值、错误解释。

### 先分清「输入」还是「输出」

UCI 里的选项不都是开关。有一类是插件**自己算出来、写回去当状态**的（用于停机还原、幂等判断），
把它当开关写，等于伪造状态。判法只有一条 —— 改之前先 grep 实现：

```bash
$OC run "grep -rn <选项名> /usr/share/openclash/ /etc/init.d/openclash"
```

看它出现在 `uci set <选项名>=<常量>` 的**左边**（输出，别手改）还是右边（输入，可以改）。
已知的输出型：`filter_aaaa_dns`（标记"曾改过 dnsmasq 的 AAAA 过滤"，专条见 §10）、
`dnsmasq_filter_aaaa` / `dnsmasq_server` / `dnsmasq_cachesize`（备份值）、`redirect_dns`。

---

## 4 · 环境坑（iStoreOS 实测，动手前扫一眼）

> 本节开头两条是**客户端侧**（跑 oc.py 的那台机器），其余是**设备侧**（路由器）。
> 客户端侧先排掉，否则会误判成路由器的问题。

### 客户端侧 · Windows / Git Bash 会改写远端绝对路径（最先撞上）

**症状**：`oc.py` 报的路径里冒出 `PortableGit` / `Git\etc`，例如：

```
FAIL  D1 C:\...\PortableGit\etc\openclash\config\proxy.yaml 没有备份（.bak-*）
FAIL  D2 目标 C:\...\PortableGit\etc\openclash\config\proxy.yaml 不是当前生效配置
ERROR: 下载失败：远端文件不存在或不可读 → C:\...\PortableGit\etc\openclash\config\proxy.yaml
```

**原因**：Git Bash（MSYS2）会把**看起来像 POSIX 绝对路径的参数**自动转成 Windows 路径。
`/etc/openclash/config/proxy.yaml` 这种**裸路径参数**必然被改；而整条命令被引号包成
一个字符串时（`$OC run "grep -n xxx /etc/openclash/config/proxy.yaml"`）反而安全
—— 所以典型表现是「`run` 正常，`pull` / `push` / `safety` 全挂」。

**判据**：错误信息里的路径含 `PortableGit` 或 `Git\etc` → 就是本坑，**不是**路由器问题，
也**不是** `safety` 的 D1/D2 真的判负。别因为假判负去动路由器。

**修法**：跑 `oc.py` 前关掉转换（当前 shell 会话内有效）：

```bash
export MSYS2_ARG_CONV_EXCL='*' MSYS_NO_PATHCONV=1
```

之后 `safety --config /etc/...`、`pull /etc/... ./work/x.yaml`、`push ./x.yaml /tmp/x.yaml`
全部正常。PowerShell / cmd 不经过 MSYS，无此问题。

### 客户端侧 · Git Bash 的 `/tmp` 与 Windows Python 的 `/tmp` 不是同一处（2026-12-31 实测）

**症状**：把 `oc.py` 的输出重定向到 `/tmp/x.json`，再用本地 `python` 解析：

```
FileNotFoundError: [Errno 2] No such file or directory: '/tmp/oc_group.json'
```

而同一时刻 `ls -l /tmp/oc_group.json` **明明看得到这个文件**。

**原因（实测三方对读，一条定死）**：同一路径字符串在三处解析成三个地方：

| 谁解析 | `/tmp/_path_probe.txt` 解析成 | 结果 |
|---|---|---|
| Git Bash（写文件的一方） | `C:\Users\Administrator\.config\alma\scratch\` | 文件在这 |
| Windows Python（读文件的一方） | `C:\tmp\` | `os.path.exists` → **False** |
| `cygpath -w /tmp/x`（桥接） | 真实 Windows 路径 | `os.path.exists` → True |

判据：`python -c "import os;print(os.path.abspath('/tmp/x'))"` 打出 `C:\tmp\x` → 就是本坑。

**误判方向**：容易读成「`oc.py` 没产出 / 远端命令失败了」，于是去重跑、查 SSH、
甚至怀疑内核 API 没返回。**别动路由器** —— 文件在，只是两边路径解析不同。

**修法**（按优先级）：

```bash
# ① 首选：管道直接喂，不落地（最省事，也少一个要清理的临时文件）
$OC run '...' | python -c "import sys,json; ..."

# ② 必须落地时：用 cygpath 换成 Windows 路径再交给 python
python -c "import os,sys;print(os.path.exists(sys.argv[1]))" "$(cygpath -w /tmp/x.json)"

# ③ 或者干脆用工作区相对路径 ./work/x.json，两边解析一致
```

> 注意 `push ./x.yaml /tmp/x.yaml` 里的 `/tmp/x.yaml` 是**远端**路径，不受本坑影响
> —— 本坑只咬**本地**那半边（重定向目标、给本地 python 的路径参数）。

### 设备侧 · SSH 密码登录报认证失败，但 LuCI 同密码能进 —— 先看是否「密码太长」

**症状**：`oc.py` / paramiko / ssh 用 root+密码连 22 一直 `AuthenticationException: Authentication failed`
（dropbear 只回通用失败，不提示原因）；同一密码 `POST /cgi-bin/luci/` 却能登录拿到 session。

**判据（syslog 原文，一条定死）**：

```
dropbear[26039]: Too-long password attempt for 'root' from 192.0.2.13:54327
```

出现 `Too-long password attempt` 就是本坑。同时 `uci get dropbear.@dropbear[0].PasswordAuth` /
`RootPasswordAuth` 都是 `on`、`Port` 是 `22` —— **不是**配置关了、不是密码错、不是密钥丢了。

**原因**：dropbear 把密码长度上限设为 100 字节（上游 2019 年 commit `8b4f60a` "limit password length to 100"）。
实测 103 字符的 root 密码：LuCI 走 libc `crypt()` 不设此限所以能登录，dropbear 直接判 `Too-long` 拒掉。
（`oc.py setup` 最终是公钥登录、不受此限，但它的第一步要先密码连上 —— 也过不去。）

**误判方向**：容易误以为「密钥丢了 / 账号被锁 / RootPasswordAuth 被关 / 密码错了」，
于是反复 `setup`、翻 dropbear 配置、甚至去重置密码。**先抓 syslog 那句再动手。**

**修法**（任选）：
- 把 root 密码缩到 ≤100（如 64 位随机串），再跑 `oc.py setup` 部署公钥（之后不再依赖密码）；
- 或 SSH 进不去时走 §7.1 的 LuCI 备援通道（读/改配置、重启都能做）。
- 抓日志：SSH 不通时走 §7.1 的 ubus `log read`；能串口/本地登录就 `logread | grep 'Too-long'`。

### `apk` 可能永久卡死

某些包的卸载钩子会等不存在的硬件（如 `adb-enablemodem` 跑
`adb wait-for-device`）→ `apk del` 挂起并**阻塞所有 apk 操作**。实测卡 16 小时。

卸载前先看包带不带 init 脚本：

```bash
$OC run "apk info -L <包名> | grep -E '/etc/init.d|pre-deinstall'"
```

带了就先中和 `stop()` 再卸（写个空操作脚本覆盖它）。
卡了就 `kill -9` 掉 apk 及子进程，再 `apk list -I` 验证数据库没坏。
注意 iStoreOS **没有 `timeout` 命令**，卸载放后台跑。

### iStoreOS 组件有隐藏依赖，别乱关

| 组件 | 实际作用 | 关了会怎样 |
|------|---------|-----------|
| `quickstart` | **可视化首页（QuickStart 仪表盘）** | 首页消失 |
| `linkease` | 易有云 + **iStore 应用商店后端** | 商店可能不可用 |
| `startdhns` | iStoreOS 自带内网穿透服务 | 穿透失效（先问用户） |
| `wpad`/`hostapd` | WiFi | 无无线硬件时才可关 |

**禁服务要连带处理 hotplug**（否则插拔 U 盘/网络变动会拉起来）：

```bash
$OC run "mv /etc/hotplug.d/block/09-quickstart /etc/hotplug.d/block/09-quickstart.disabled"
```

### 旁路由的 WAN 告警是正常的

`network.wan.disabled=1` 时启动日志必有
`Can't Settting Only Intranet Allowed Function ... Get IPv4 WAN Interfaces error`
—— **不是故障**，别去修。

### 统计的坑

- `lsmod` 的 `nf_tables` 大小会溢出成天文数字，算模块占用要剔除异常值
- BusyBox `ps` 没有 RSS 字段，读 `/proc/*/status` 的 `VmRSS`
- BusyBox 缺 `diff`/`comm`/`timeout`/`cat -A`，复杂文本处理放本地做

### 比对类判据：先校验输入非空（2026-12-31 实测，差点得出错误结论）

**适用**：任何「A 和 B 是否相同」的判断 —— 比对两份订阅内容、两个节点配置、
两份备份文件的 diff。

**症状（真实踩过）**：想确认两个新订阅是否返回同一份内容：

```bash
U1=$(... 取订阅1 URL ...); H1=$(curl -s -m 20 "$U1" | md5sum | cut -c1-16)
U2=$(... 取订阅2 URL ...); H2=$(curl -s -m 20 "$U2" | md5sum | cut -c1-16)
[ "$H1" = "$H2" ] && echo "两个订阅内容完全相同"
```

命令**正常退出、两个指纹都算出来了、结论也"成立"了** —— 但两个指纹都是：

```
d41d8cd98f00b204
```

**判据（一条定死）**：`d41d8cd98f00b204e9800998ecf8425e` 是**空字符串**的 MD5。
指纹等于它 → 输入是空的 → **这次比对什么都没比**。

**为什么危险**：「两者相同」这个结论**在形式上完全正确**（空 = 空），
报告出去就是一条看似有证据的假阳性。比"命令报错"糟糕得多 ——
报错了你会去查，"成功"了你直接信。

**误判方向**：会引向「这两个订阅是同一份配置」，于是去查机场是不是发错了链接、
怀疑 token 写重了、甚至建议用户删掉一个订阅 —— 而真实情况可能完全相反。

**修法**：比对前**先断言两边输入都非空且量级合理**，任一不满足就判「比对无效」而不是「相同」：

```bash
B1=$(curl -s -m 25 "$U1"); L1=${#B1}
B2=$(curl -s -m 25 "$U2"); L2=${#B2}
if [ "$L1" -lt 100 ] || [ "$L2" -lt 100 ]; then
  echo ">>> 抓取失败（${L1} / ${L2} 字节），比对无意义 <<<"   # 别输出"相同"
else
  echo "订阅1: $L1 字节  指纹 $(echo "$B1" | md5sum | cut -c1-16)"
  echo "订阅2: $L2 字节  指纹 $(echo "$B2" | md5sum | cut -c1-16)"
fi
```

实测修正后的结果：两份订阅 **705053 / 704976 字节、指纹不同** → 内容确实不同
（只是节点命名撞车，都叫 `CF官方优选N`，容易被误读成同一份）。

> ⚠️ **别顺手给失败原因编一个说法。** 当时我推测是「配置文件双空格排版导致
> `grep -A4` 抓不到 url 行」，复核查出 `grep -A4` **能**正常抓到（83 字符）——
> 那个解释是错的，真实原因未能复现。**写进文档的只能是复现过的判据**，
> 没查清就写「原因未确定」，别把猜测当结论回灌。

### BusyBox `ls` 不认 GNU 的 `--time-style`（2026-12-31 实测）

**症状**：想看配置文件的精确修改时间，跑了 GNU 习惯的写法：

```bash
$OC run 'ls -l --time-style=+%H:%M /etc/openclash/config/proxy.yaml'
```

远端**真实**行为是报错并退出 1：

```
ls: unrecognized option: time-style=+%H:%M
BusyBox v1.37.0 ... multi-call binary.
Usage: ls [-1AaCxdLHRFplinshrSXvctu] [-w WIDTH] [FILE]...
（接一大段 usage）
退出码=1
```

⚠️ **但 `oc.py` 把远端 stderr 单独走 `[stderr]` 通道**，stdout 只剩命令回显和
`[exit=1]` 标记。所以一旦丢掉 stderr（`2>/dev/null`，或没注意工具分开收 stdout/stderr），
你看到的 stdout 就是**近乎空白** —— 极易读成「文件不存在」。

**判据**：远端退出码 `1` + stderr 含 `unrecognized option: time-style` → 是**参数不认**，
不是文件不存在、不是路径写错。

**误判方向**：会引向「配置文件没了 / 路径记错了」，于是去 `pull` 备份、
怀疑源配置丢失，甚至往 §10 的「被改坏了」流程里钻 —— 而文件一直好好在那儿。

**修法**（两条都实测通过）：

```bash
$OC run 'ls -l --full-time /etc/openclash/config/proxy.yaml'
# -rw-r--r-- 1 root root 20686 2026-12-30 20:01:46 +0800 ...   ← 秒级 + 时区，退出码 0

$OC run 'ls -l /etc/openclash/config/proxy.yaml'
# -rw-r--r-- 1 root root 20686 Dec 30 20:01 ...                ← 分钟级，但没年份
```

> 排查「源配置 vs 运行配置谁更新」这种时间线问题时优先用 `--full-time`：
> 裸 `ls -l` 的 `Dec 30 20:01` **不带年份**，跨年时会算错谁新谁旧。

### 别碰这些

`r8152-firmware` / `kmod-usb-net-rtl8152`（USB 网卡驱动）·
`dnsmasq-full`、`kmod-nft-tproxy`、`kmod-tun`、`ruby*`（OpenClash 依赖）·
`/etc/dropbear/authorized_keys`（登录凭据）

判断网卡驱动：`ls -l /sys/class/net/eth1/device/driver`

---

## 5 · 常见任务要点

**加节点**：命名用 `emoji + 空格 + 名称`（如 `🇺🇸 RN-01`）；
重命名前先 `$OC run "grep -n '旧名' <源文件>"` 找全所有引用
（定义 + 各分组的 `proxies:` 列表）同步改；用 `filter:` 正则的分组会自动纳入。

**vless 链接转 YAML**：`security=reality` → `reality-opts{public-key,short-id}`；
`sni=` → `servername`；`fp=` → `client-fingerprint`；`type=tcp` → `network: tcp`。

**排查走错代理**：看日志差分，比读配置快 ——
```bash
BEFORE=$($OC run "wc -l < /tmp/openclash.log" | tail -1 | tr -d ' ')
$OC run "curl -s -o /dev/null --max-time 8 https://目标域名/"
$OC run "tail -n +$BEFORE /tmp/openclash.log | grep -i '目标域名'"
```
Fake-IP 模式下 `dig` 无意义（返回假 IP），要看规则命中。

**清理内存**：先出表格（服务/占用/作用/风险）给用户选，别自作主张卸。
`clash` 占 200MB 属正常，别动。

**内核特性查源**：当前 `core_type=Meta`、`smart_enable=0`，字段语义以上游
[Meta-Docs](https://github.com/MetaCubeX/Meta-Docs/tree/main/docs/config) 与 `MetaCubeX/mihomo` 源码为准。
仅当实测切到 `core_type=Smart` 时，`type: smart` / LightGBM / `uselightgbm`
这类作者自制特性才去 [vernesong/mihomo](https://github.com/vernesong/mihomo/tree/Alpha)
（`adapter/outboundgroup/smart.go` · `component/smart/`）与
[Releases](https://github.com/vernesong/mihomo/releases) 查（该仓无 Issues，提问去 OpenClash Issues）。

---

## 6 · 工具箱

所有操作通过 `scripts/oc.py`（黑盒调用，用 `--help` 看用法，**别读源码** ——
约 1020 行会挤占上下文）。

```bash
python <技能目录>/scripts/oc.py where      # 打印技能/脚本/配置绝对路径
```

| 命令 | 用途 |
|------|------|
| `doctor` | 环境自检。**每次会话第一条命令** |
| `setup` | 配置连接（生成密钥、部署公钥、验证） |
| `probe` | OpenClash 状态总览（只读） |
| `safety --config <路径>` | 改前检查：有备份 / 目标是生效配置 / 核心在跑 |
| `deploy-check --local <本地> --remote <远端>` | 部署前完整性检查（`clash -t` 的前置） |
| `run "<cmd>"` | 在路由器执行命令（多个词自动拼一条；多命令用 `;`） |
| `push` / `pull` | 上传 / 下载文件 |
| `where` | 打印技能/脚本/配置绝对路径 |
| `show-config` / `forget` | 查看 / 清除连接配置 |

> SSH 被拒但 LuCI 能登（例如 §4 的 Too-long 密码）：按 **§7.1** 走 LuCI 的 OpenClash CGI 接口（读/改配置、重启），流程与页面编辑器等价。

依赖缺失会自动 `pip install`（依次尝试普通 / `--user` / `--break-system-packages`）。

---

## 7 · 配置连接（仅首次）

`doctor` 报「尚未配置」时，问用户要：**路由器 IP**、**SSH 用户名**（通常 `root`）、**SSH 密码**。

```bash
python "$SKILL/scripts/oc.py" setup --host <IP> --user root --password '<密码>'
```

脚本自动：密码连一次 → 生成 ed25519 密钥 → 部署公钥到
`/etc/dropbear/authorized_keys`（权限 600）→ **用密钥重新验证** → 通过才保存。
之后永久免密。更安全的做法：让用户自己跑无参数的 `setup`（交互式）。

排障：连不上 → `ping <IP>`；认证失败 → **先看 syslog 有没有 `Too-long password attempt`（§4 环境坑）**，不是它才按「密钥丢了，重跑 `setup`」；改过端口 → `--port`。

### 7.1 · SSH 不可用时的 LuCI 备援通道（2026-12-19 实测）

**何时用**：SSH 被拒（如 §4 的 Too-long 密码）/ 只想先看一眼 / SSH 端口不通，但浏览器能打开
`http://<IP>/` 的 LuCI。走 HTTP + LuCI session，不依赖 SSH。原理 = 与页面里 OpenClash 的
「配置编辑器 / 保存 / 重启」按钮同一组接口（`config_file_read` / `config_file_save` / `action`）。

**要点（每条都是踩过的）**：

- **登录**：`POST /cgi-bin/luci/`，表单字段 **`luci_username` 与 `luci_password`**（密码字段带 `luci_` 前缀）。
  成功后持有 cookie `sysauth_http`；再 `GET /cgi-bin/luci/`，页面 HTML 里取 `"sessionid":"<32位hex>"`（给 ubus 用）。
- **读**：`GET /cgi-bin/luci/admin/services/openclash/config_file_read?config_file=<URL编码的绝对路径>` → 返回文件正文。
  - 例：`/etc/openclash/config/proxy.yaml`（源配置）、`/etc/openclash/proxy.yaml`（OpenClash 生成的运行配置）。
  - ⚠️ 只传文件名（`proxy.yaml`）→ `HTTP 403 Invalid config file path`；`/etc/config/dropbear` 也 403（白名单只放 openclash 配置文件）。
  - 系统配置/UCI 项：走 ubus `uci get`；syslog：走 ubus `log read`（见下）。
- **写**：`POST /cgi-bin/luci/admin/services/openclash/config_file_save?config_file=<绝对路径>`，
  `multipart/form-data`，字段名 **`content`**（文件名给 basename）→ JSON
  `{"status":"success","file_info":{...},"backup_created":true}`（OpenClash 自动留一份 .bak；
  也可用同一个接口先写一份 `proxy.yaml.bak-<日期>` 当显式备份）。整份覆盖：**必须在本地改好完整全文再存**
  （读→精确替换→写回；修改处必须有断言，避免误改）。
- **重启**：`GET /cgi-bin/luci/admin/services/openclash/action?action=restart` → `{"status":"success","action":"restart"}`；
  等 ~15s，再按 §1 ⑥ 的判据验证（核心 API / 日志 / 真实链路）。
- **ubus（可选，同一 session）**：`POST /ubus/`，JSON-RPC `{"jsonrpc":"2.0","id":1,"method":"call","params":["<sessionid>","<对象>","<方法>",{...}]}`
  · `system board` / `uci get {config, section:"@dropbear[0]", option:"PasswordAuth"}` 正常；
  · `log read {lines:400,"stream":false}` → `result[1].log[].msg`（syslog，查 `dropbear` 登录失败原文靠它）；
  · `file list {path}` / `file stat {path}` 可用；**`file read` / `file write` 返回 `[6]`（PERMISSION_DENIED）** —— 读文件走上面的 CGI，别在这上面耗。
- **验证已生效**：从运行配置 `/etc/openclash/proxy.yaml` 里取 `secret:`，用 `Authorization: Bearer <secret>`
  请求 `http://<IP>:9090/providers/rules`（看某 provider 的 `ruleCount`/`updatedAt`）或 `/proxies/<组名>`（`all`/`now`）。
- ⚠️ 换 provider 的 `url` 时如果把 `path` 留着不变，内核的旧缓存可能还没过期 → 不立刻重下。
  把 `path` 改成**新文件名**（如 `./rule_provider/apple-full.mrs`）再重启，才会马上抓新文件、规则数立刻变。

**最小骨架（Python requests）**：

```python
import requests, re
BASE = "http://<IP>"; PW = "<你的密码>"
s = requests.Session()
s.post(BASE + "/cgi-bin/luci/", data={"luci_username": "root", "luci_password": PW})
sid = re.search(r'"sessionid":"([0-9a-f]+)"', s.get(BASE + "/cgi-bin/luci/").text).group(1)

def readf(path):
    return s.get(BASE + "/cgi-bin/luci/admin/services/openclash/config_file_read",
                 params={"config_file": path}).text

def savef(path, text):
    return s.post(BASE + "/cgi-bin/luci/admin/services/openclash/config_file_save",
                  params={"config_file": path},
                  files={"content": (path.split("/")[-1], text.encode(), "text/plain")}).json()

orig = readf("/etc/openclash/config/proxy.yaml")      # 本地留一份原文 = 备份
new  = orig.replace('OLD_LINE', 'NEW_LINE')            # 精确替换；断言 count==1
assert orig != new
assert savef("/etc/openclash/config/proxy.yaml", new)["status"] == "success"
s.get(BASE + "/cgi-bin/luci/admin/services/openclash/action", params={"action": "restart"})
# 等 15s → 用运行配置里的 secret 查 :9090/providers/rules 复核
```

**限制**：只能读 openclash 配置类路径（`/etc/openclash/**`）；改 UCI / 装包 / 看内存仍得 SSH 或（后续）另找接口。
**改前先本地留底全文；改完必须复读 + 重启 + 内核 API 复核**，别存完就报成功。

---

## 8 · 退出码（脚本可依赖）

| 码 | 含义 |
|----|------|
| `0` | 成功 |
| `1` / 远端原值 | `run` 透传的远端失败码 |
| `2` | 参数/环境错 |
| `3` | 缺依赖且自动装失败 |
| `4` | 尚未配置 → 跑 `setup` |
| `5` | `OC_CONFIG` 指定的文件不存在 |
| `6` | 认证失败 → 重跑 `setup` |
| `7` | 连不上 → `ping` |
| `8` | `setup` 密钥验证失败（未保存配置） |
| `9` / `10` | push / pull 的文件不存在 |
| `11` | push 后字节数不符（传输被截断） |
| `12` | push 的远端目录不存在 |
| `13` | push 上传本身失败 |
| `124` | 超时 → 加 `--timeout <秒>` |
| `130` | 被 Ctrl+C 中断 |

---

## 9 · 凭据与仓库

```
~/.config/openclash-mgmt/
├── config.json      (600)  连接信息，不含密码
├── id_ed25519       (600)  私钥
├── id_ed25519.pub   (644)  公钥（已部署到路由器）
```

连接配置与私钥放在**仓库外**，因此可以保持权限 600、真实值不进公开仓库 ——
「仓库里放方法论（脱敏），本地放实况（真实）」这个分工的关键。

- 换位置：`OC_CONFIG=...`（显式指定后只认它，不存在报 5）
- 清除：`python "$SKILL/scripts/oc.py" forget -y`
- 本仓库是公开的，真实凭据不进仓库（`OC_CONFIG` 默认在仓库外）
- 修改本仓库文件后：跑 `python tests/check_secrets.py` 再提交；
  **`git push` 需用户单独确认**

### 仓库纪律：README 给人看，SKILL.md 给 agent 看

**两类内容不许混。**

| 内容类型 | 归属 | 例子 |
|---------|------|------|
| 定位、能力介绍、用法示例、判断原则 | `README.md` | 「这是什么」「怎么装」「几条原则」 |
| 配置项对照表、修复命令、nft 证据、判据脚本、排查细节 | `SKILL.md` | UCI 选项表、`uci set ...`、日志分析命令 |

> README 里最多留**一句话说明 + 指向 SKILL.md 的链接**。
> 技术细节堆进 README 会让人读不下去 —— 已因这个原因瘦身过一次（`96787e0`）。

---

## 10 · 接手「被改坏了」的现场（排错流程）

**适用**：用户说「之前那个 AI 把 OpenClash 改坏了」「显示运行中，但上不了网」。
**核心原则：先取证（diff 备份），再定位，最后才改。** 全程只读优先。

### 第 0 步 · 先看清「坏」的真实含义

不要接受「打不开 Google」这种单点描述 —— 它只是**验证手段**，不是故障范围。
先问清楚（或自己测）三件事：

| 问题 | 怎么测 | 说明什么 |
|------|-------|---------|
| 国内直连通不通 | `curl -o /dev/null -w '%{http_code}' https://www.baidu.com` | 200 = WAN 与 IPv4 正常，问题在代理侧 |
| 需要代理的都慢/不通？ | 测 2-3 个不同策略组的站点 | 判断是「全局性」还是「某个组」 |
| 是「完全不通」还是「很慢」？ | 看 `time_total` | 慢 = 大量等待超时，通常指向 DNS / 地址族问题 |

> ⚠️ **别把单个域名当成根因**。Google 不通 ≠ Google 坏了。
> 要问「是不是**所有**需要代理的都不行」，这决定了排查方向。

### 第 1 步 · 找备份做 diff（**最高价值的一步**）

被改坏 ≠ 需要重新推导。路由器上通常留着改动前的备份，**diff 一次全部现形**：

```bash
$OC run "ls -la /etc/config/openclash*"          # 找历史备份（通常带日期）
```

拿到两份文件后在**本地**比对（BusyBox **没有 `diff`**）：

```bash
$OC pull /etc/config/openclash.bak-<日期> ./openclash.old
$OC pull /etc/config/openclash            ./openclash.now
# 本地（Windows/macOS/Linux 都行）：
python -c "
import difflib
a=open('openclash.old',encoding='utf-8',errors='replace').read().splitlines()
b=open('openclash.now',encoding='utf-8',errors='replace').read().splitlines()
print('\n'.join(difflib.unified_diff(a,b,'old','now',lineterm='',n=1)))
"
```

**diff 里区分两类行**：
- 自己刚改的 → 标注出来（否则会误判成"别人改坏的"）
- 其余全部 → 就是**别人的改动清单**，逐项判断影响

> 没有可比对的旧备份时，退而求其次：
> ① 查源配置是否来自 git 仓库（注释/图标里的 repo 地址），去仓库取历史版本；
> ② 查 OpenClash 插件日志 / `logread` 里改动时间点附近的痕迹。

### 第 2 步 · 已知的高危被改项（实测清单）

> [!WARNING]
> **表里的「正常值」是「在健康机器上你会看到的读数」，不是「可以照着设成这个数」。**
> 有若干项是插件自己算出来的结果标记，手写回去等于伪造状态 —— `filter_aaaa_dns` 就是典型：
> 手动设 `1` 会让停机还原时把 dnsmasq 的 `filter_aaaa` 写成空值，**AAAA 过滤失效 ⇒ 首连全部等超时**。
> 改值前先在源码里确认这一项是「输入」还是「输出」：`grep -rn <选项名> /usr/share/openclash/ /etc/init.d/openclash`。
> 排查这类问题时，把它们当**证据**读，不要当**开关**写。

| 被改项 | 正常值 | 改坏的后果 | 特征现象 |
|--------|-------|-----------|---------|
| `filter_aaaa_dns` | **`0`（多数情况）** | 它不是开关，是插件的「我改过 dnsmasq，停机要还原」标记 | 见下方专条 |
| `dnsmasq_filter_aaaa` | 只在标记为 1 时存在 | 是 `filter_aaaa_dns=1` 时对 dnsmasq 原值的备份 | 同上 |
| `core_type` | `Meta` | 内核被换（Meta↔Smart） | 策略组类型/内核行为异常 |
| `smart_enable` | `0`（Meta 内核） | 与 `core_type=Smart` 矛盾 | Smart 特性与当前内核不一致 |
| `enable_geoip_dat` | `1` | 改变 GeoIP 加载方式 | 规则匹配异常 |
| 节点缺 `udp: true` | `udp: true` | **hysteria2 / tuic 等 QUIC 系协议握手失败** | **单个节点**超时，同组其他节点正常 |
| `enable_redirect_dns` | `1` | DNS 劫持改为「防火墙转发」 | **所有 LAN 设备拿不到 fake-ip** |
| `lan_ac_mode` | 空（等价于 `0`，黑名单空=全走代理） | 访问控制切「白名单模式」 | **所有 LAN 设备流量被放行绕过代理** |

> **`udp: true` 这一条最容易漏**：hysteria2 是 QUIC（UDP）协议，
> 少了这一行服务端再好也连不上。判别法：把**同类型节点**放在一起对照，
> 差异行往往就是元凶。**别急着说"节点挂了" —— 先看配置差了什么。**

> ⚠️ **最后两项是一对连体坑**，见下方「DNS 劫持方式与访问控制」专节 ——
> 用户点一下 UI 弹窗就会同时踩到，且**路由器自身测试仍然正常**，极易误判为"已修好"。

#### `filter_aaaa_dns` 专条（2026-12-05 源码复核，此前记反过）

它是**插件的内部标记**，不是用户开关。`/etc/init.d/openclash` 的 `change_dnsmasq()`：

```sh
if [ "$1" -eq 1 ] && [ "$ipv6_dns" -eq 1 ] && [ -n "$(ip6tables -t mangle -L ...)" ]; then
   uci -q set openclash.config.dnsmasq_filter_aaaa="$(uci -q get dhcp.@dnsmasq[0].filter_aaaa)"
   uci -q set dhcp.@dnsmasq[0].filter_aaaa=0     # 关掉 dnsmasq 的 AAAA 过滤
   uci -q set openclash.config.filter_aaaa_dns=1 # 记下"我动过，停机要还原"
else
   uci -q set openclash.config.filter_aaaa_dns=0 # 没动过
fi
```

⇒ **真正的开关是 `ipv6_dns`（内核侧）与 `dhcp.@dnsmasq[0].filter_aaaa`（dnsmasq 侧）**，`filter_aaaa_dns` 只是它们的结果。

| 部署 | 正确状态 |
|---|---|
| 无 IPv6 出口（旁路由常见） | `ipv6_enable=0`、`ipv6_dns=0`、`dhcp.dnsmasq.filter_aaaa=0`、`filter_aaaa_dns=0` |
| 要跑 IPv6 流量 | `ipv6_enable=1` + `ipv6_dns=1` ⇒ 插件自动把 dnsmasq 的 `filter_aaaa` 置 0 并记 `filter_aaaa_dns=1` |

⚠️ **手改 `filter_aaaa_dns=1` 是个坑**：`ipv6_dns=0` 时下次启动会被上面的 `else` 覆盖回 0；而 `restore_dnsmasq()` 会在它等于 1 时执行
`uci set dhcp.@dnsmasq[0].filter_aaaa="$dnsmasq_filter_aaaa"` —— 若此时备份变量是空的，`filter_aaaa` 被设成空值、AAAA 过滤失效，设备拿到 AAAA 又无路可走 ⇒ 首连全部等超时。

> 判据别用「`filter_aaaa_dns` 是不是 1」：先 `uci get openclash.@openclash[0].ipv6_dns`，再 `uci get dhcp.@dnsmasq[0].filter_aaaa`，两个值互相矛盾才是问题。

### 第 2.5 步 · DNS 劫持方式与访问控制（连体坑，实测）

**触发场景**：OpenClash 弹窗提示「fake-ip 模式下，DNS 劫持方式切换为防火墙转发」，
用户点了「是」→ 代理立刻全断。

**为什么断**：这个切换**同时改了两个选项**，而且两者都依赖"名单"，名单默认是空的：

| 选项 | Dnsmasq 转发（正常） | 防火墙转发（点了之后） |
|------|---------------------|----------------------|
| `enable_redirect_dns` | `1` | `2` |
| DNS 劫持范围 | **所有设备** | **仅白名单内的设备** |
| `lan_ac_mode` | `0`（黑名单，空=全走代理） | **`1`（白名单，空=全被排除）** |

**故障的 nft 证据**（`nft list chain inet fw4 openclash`）：

```nft
# ❌ 白名单模式下（名单为空）→ 所有设备被放行，根本不进 clash
ether saddr != @lan_ac_white_macs ip saddr != @lan_ac_white_ips counter packets 756 return

# ✅ 改回黑名单模式后（名单为空）→ 不排除任何设备，全部走代理
ip saddr @lan_ac_black_ips    counter packets 0 return
ether saddr @lan_ac_black_macs counter packets 0 return
```

**致命误判点**：`curl` 在**路由器自身**上测 Google 依然 `HTTP 200` ——
因为路由器自己走 `nat_output` 链，不受 LAN 访问控制限制。
**路由器能上网 ≠ 局域网设备能上网。** 必须看设备侧证据：

```bash
# 关键判据：日志里的源 IP 是否包含 LAN 设备（只有 .168 自己 = 设备没进来）
$OC run 'tail -300 /tmp/openclash.log | grep -oE "192\.168\.2\.[0-9]+:[0-9]+" | cut -d: -f1 | sort | uniq -c | sort -rn | head'
# 以及主链 redirect 的命中计数（0 = 没流量进来）
$OC run 'nft list chain inet fw4 openclash'
```

**修复（不需要按设备分流时）**：

```sh
uci set openclash.config.enable_redirect_dns='1'   # DNS 劫持回 Dnsmasq 转发
uci set openclash.config.lan_ac_mode='0'           # 访问控制回黑名单(空=全走代理)
uci commit openclash
/etc/init.d/openclash restart
```

**若确实要按设备控制谁走代理**（防火墙转发的正当用途），则**必须**先填白名单：

```sh
# IP 与 MAC 两种都支持；填了之后只有名单内设备被劫持/代理
/usr/share/openclash/openclash_client_ac.sh white add <设备IP>
/usr/share/openclash/openclash_client_ac.sh white add "" <设备MAC>
```

> `lan_ac_mode` 语义有源码依据：`/usr/share/openclash/openclash_debug.sh` 里
> `[ "$lan_ac_mode" = "1" ] && echo "White" || echo "Black"`。
> 空名单 + 白名单模式 = 排除所有人；空名单 + 黑名单模式 = 不排除任何人。

### 第 3 步 · 按「问题在哪一层」定界

```
现象：所有代理都慢/不通
  ├─ 全部流量都受影响 → 查全局开关（ipv6 / AAAA 过滤 / 内核类型）
  └─ 只有某个策略组受影响 → 查那个组的选中节点 + 该节点配置（如 udp: true）

现象：日志大量 network is unreachable  → 地址族问题（IPv6 无出口却放行 AAAA）
现象：日志大量 context deadline exceeded → 等待超时（DNS 卡 / 地址族错误 / 节点不通）
```

日志差分定位（比读配置快）：

```bash
$OC run 'BEFORE=$(wc -l < /tmp/openclash.log); curl -s -o /dev/null --max-time 8 https://目标/; tail -n +$BEFORE /tmp/openclash.log'
```

### 第 4 步 · 清理噪音，别被误导

- 反复出现的**同一个** `dial 直连 ... connection refused`（固定目标 IP:端口）
  通常是某设备在重试一个已关闭的服务，**刷屏但不是主因** —— 别围着它改。
- **不要批量测全部节点**：70 个节点并发打 `/delay` 会把 clash 的 API 打爆，
  返回一片 `503/504`，让你误判成"节点大面积失效"。要测就 **单个测、短超时**。

### 第 5 步 · 修改（严格走 §1 标准流程）

```bash
# ① 备份（UCI 与源配置都要）
$OC run "cp -a /etc/config/openclash /etc/config/openclash.bak-<日期>"
$OC run "cp -a /etc/openclash/config/proxy.yaml /etc/openclash/config/proxy.yaml.bak-<日期>"

# ② ⚠️ 判断改哪里：UCI 会被 yml_change.sh 覆盖源配置！
#    yml_change.sh 会用 UCI 的 ipv6_enable / ipv6_dns / core_type 覆盖源文件同名项
#    ⇒ 被 UCI 管理的开关，必须改 UCI（改源文件等于白改）
#    ⇒ 纯节点/策略组字段（如 udp: true），改源文件

# ③ 改源文件时走两道闸门（deploy-check + clash -t），见 §1 ④
# ④ restart（改源配置/内核/端口必须 restart，不能用 reload —— 见 §1）
# ⑤ 二级闸门验证：等就绪 + 查日志 + **真实链路**（核心活着 ≠ 流量能出去）
```

### 第 6 步 · 汇报要包含「改了什么 + 备份路径 + 回滚命令」

回滚是用户唯一的退路，**必须给**：

```bash
cp -a /etc/config/openclash.bak-<日期> /etc/config/openclash && /etc/init.d/openclash restart
```

### 反面教材（真实踩过的坑）

- ❌ 把「Google 打不开」当成根因 → 实际是**全局 AAAA 过滤被关**，所有代理都慢。
- ❌ 用批量 `/delay` 测 70 个节点 → API 被打爆返回一片 503/504
  → **误判「节点大面积失效」**，而用户明确说过节点没问题。
- ❌ 发现某节点 timeout 就想「切到别的节点」→ 那是**绕过**；真因是它缺 `udp: true`。
- ❌ 只改源文件的 `ipv6: false` → 被 `yml_change.sh` 用 UCI 覆盖回去，白改。
- ❌ **在路由器上 `curl` 通了就宣布修好** → 路由器自己走 `nat_output`，
  不受 LAN 访问控制限制。**「路由器能上 Google」不等于「用户的设备能上 Google」**——
  必须查设备侧证据（日志里的 LAN 源 IP + `redirect` 命中计数）。
- ❌ **只修了弹窗改的第一个选项就收工** → 「切防火墙转发」实际连改两项
  （`enable_redirect_dns` + `lan_ac_mode`），只修前一半，设备仍然全被排除。
  **UI 弹窗的副作用往往是复数，改完要逐项核对 UCI 与 nft 规则。**

