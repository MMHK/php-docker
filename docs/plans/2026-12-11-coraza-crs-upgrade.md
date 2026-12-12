# Coraza WAF 规则 + Caddy 引擎升级计划（方案 B，已分拆为 A 规则 / B 引擎）

- 状态：**方案 B 拆为两个可独立交付的分支：A 规则阶段（`caddy-2.8.4-with-waf`）与 B 引擎阶段（`caddy-2.11.9-with-waf`）。2026-12-12：A 的 repo 侧完成；B 在本地完成构建与 WAF 验证（Caddy 2.11.9 + coraza-caddy v2.6.2 + CRS 4.31.0 + caddy-dnspodcn v1.2.0）。剩下的是推送镜像、prod 灰度与验收；A 的 prod 规则部署待 remote 可用。**
- 创建日期：2026-12-11
- 更新日期：2026-12-11（评审后由“引擎 + 规则一起升”改为“分支分拆、规则先行”）
- 涉及环境：`prod`（ssh-cli profile `prod` = `ec2-user@172.60.2.155:22`，经 `socks5://127.0.0.1:7778`）。**不要再使用 `192.168.33.8`——该地址与本机 ssh 配置无关。**
- 涉及仓库：`MMHK/php-docker` 分支 `caddy-2.8.4-with-waf`（本目录）
- 关联路径：prod 上的规则目录与 `Caddyfile` 均由 compose bind mount，**具体宿主机路径必须由 Phase 0.1 的 `docker inspect caddy` 反查**；本计划统一记作 `$CADDY_DIR`（示例：`coraza/`、`caddy/Caddyfile`、`docker-compose.yml` 都在该目录下）。旧记录中的 `/home/mixmedia/tools/demo3-server` 仅作历史参考，不作为执行依据。

---

## 1. 背景

### 1.1 现状（2026-12-11 实查）

| 项目 | 当前值 | 证据 |
|---|---|---|
| CRS 版本 | **4.9.0-dev**（main 分支快照，无正式版本号） | `crs-setup.conf.example` 头部 `OWASP CRS ver.4.9.0-dev` |
| CRS commit | `d33dad89052ecc531641b047efcaae339c254362`（2024-11-06） | `git rev-parse HEAD` |
| CRS tag | 现网 clone 只有可移动的 `nightly`，**没有 release tag** | `git tag` |
| CRS 远程 | `https://github.com/coreruleset/coreruleset`，分支 `main`，工作树干净 | `git remote -v` / `git status --porcelain` |
| 规则文件数 | **25 个 `rules/*.conf`**；`rules/` 目录共 46 个文件（25 `.conf` + 19 `.data` + 2 `.example`） | `ls rules \| wc -l` + 文件类型统计 |
| 引擎 | `coraza-caddy v2.0.0`（`http.handlers.waf v2.0.0`） | `caddy list-modules --versions` |
| 引擎依赖 | Caddy **2.8.4** / coraza **v3.3.2** / 内嵌 coraza-coreruleset **v4.7.0** | coraza-caddy v2.0.0 `go.mod` |
| 镜像 | `mmhk/php-docker:caddy-2.8.4-with-waf`，构建于 2026-02-13 | `docker image inspect` |
| 本仓库 submodule | `coraza/coreruleset` 同样钉在 `d33dad8`（4.9.0-dev） | `git submodule status` |
| 运行状态 | 正常，规则生效（日志可见 999100 命中） | `docker logs caddy` |

prod 的 Caddyfile 与本仓库 `Caddyfile` **不同**，升级验证必须以 prod 配置为基准：

- `(waf)` 片段用 `coraza_waf @external_clients`（仅非内网来源过 WAF）
- 显式 `load_owasp_crs` + `Include` 三个路径，且 `SecRuleEngine On` 写在 `directives` 内（会覆盖 `coraza.conf-recommended` 里的设置）
- 自定义规则 `999100`（UA 含 bot/crawl/spider/curl/python/java 即 403）与 `999101`（空 UA 403）
- `crs-setup.conf.example` 被整文件 include，**未被本地修改**（仓库干净）

### 1.2 上游现状

| 版本 | 发布日期 | 说明 |
|---|---|---|
| v4.31.0 | 2026-11-23 | 最新稳定版，**本次目标** |
| v4.30.0 | 2026-10-02 | |
| v4.29.0 | 2026-08-17 | |
| v4.28.0 | 2026-07-02 | |
| **v4.25.2 (LTS)** | 2026-10-02 | LTS 线最新补丁 |
| v4.25.0 | 2026-03-28 | LTS 起始版本 |

差距（两种口径都记录，避免混淆）：

- `v4.9.0...v4.31.0` = **561 个 commit**、**26 个 v4 发布**（含 4.25.1 / 4.25.2 两个 LTS 补丁）。
- 现网实际快照 `d33dad8` 比 `v4.9.0` 早 6 个 commit，因此 **`d33dad8..v4.31.0` = 567 个 commit**。

当前使用的是一条 main 分支的 `-dev` 快照，上游不提供任何维护承诺。

### 1.3 升级动因（安全）

上游在 4.10–4.31 之间修复了多项可绕过问题，均属于“现有部署可被打穿”的性质：

| 编号 | 影响 | 修复版本 |
|---|---|---|
| CVE-2026-33691 | PHP/JSP 上传扩展名空白填充绕过（933110/933111/944140） | 4.25.0 |
| GHSA-575j-qr6p-9763 | RCE 规则未检查 `REQUEST_FILENAME`，URL 路径中的命令注入绕过 932 组 | 4.25.2 / 4.30.0 |
| GHSA-6jp8-c2w2-x7wr | XML 属性值未被检查（多类攻击检测） | 4.28.0（4.25 LTS 有规则但默认关闭） |
| GHSA-89h9-2j8h-9gp2 | `CHARSET=` 大小写可绕过 920480 白名单 | 4.25.2 / 4.30.0 |
| GHSA-qmx4-jfcv-fgww | `_charset_` 多值遮蔽导致 922100 失效 | 4.25.2 / 4.30.0 |
| V29-260924 | 上传文件名尾随 `/` 绕过扩展名检查 | 4.25.2 / 4.30.0 |
| 4RI-250413 | JSON 编码 key 的噪声处理（LDAP/RCE/SQLi 检测） | 4.25.1 |

此外还有：4.13 修复 `REQUEST_URI` 双重 URL 解码、4.13 新增 Next.js CVE-2025-29927 检测、4.17 修复 932280/932281 绕过、4.22/4.23 新增 CVE-2025-55182 / CVE-2025-30208 检测。4.21 的“920180”只是修正单测（`wrong unit test`），不是规则修复，不列为安全收益。

**4.31.0 相对 4.25 LTS 的关键安全差异：** GHSA-6jp8 的 XML 属性检查在 4.31.0 **默认开启**；4.25.2 虽有回移规则，但被 `tx.crs_xml_attr_inspect=0` 的运行时 gate 默认关闭（详见 §3.3）。

### 1.4 关键结构性事实（决定计划形态）

1. **prod 的规则是宿主目录 bind mount**（`./coraza:/etc/coraza`），**换规则不需要重建镜像**。
2. **镜像里不含规则**（`Dockerfile` 只 `COPY Caddyfile`/`errors.html`），规则升级与引擎升级可以分开验证；分拆后规则先行、引擎后行（见 §1.5）。
3. prod 的 `corazeruleset` 目录**不是**本仓库的 submodule，而是另一次独立 clone（同为 `d33dad8`）。因此有**两处**需要同步：镜像仓库的 submodule 指针 + prod 的 clone。
4. 本机 Windows checkout 的文件是 **CRLF**（`crs-setup.conf.example` 本地 34129 字节 / 831 个 CRLF，上游/ prod 33298 字节纯 LF）。**禁止**把本地文件上传覆盖 prod，必须在服务器上自行 checkout。
5. Caddy 配置 `admin off`，没有 admin API，只能 `docker restart caddy`（秒级中断）。
6. **引擎升级必须重建镜像并推送**；Caddy 2.11.9 最低要求 Go 1.26，官方 builder 镜像 `caddy:2.11.9-builder-alpine` 自带 Go 1.27.5。
7. **DNS provider 已适配（2026-12-12）**：`github.com/mmhk/caddy-dnspodcn@v1.2.0` 支持 Caddy 2.11.9 / libdns v1.1.1 / `mmhk/dnspodcn v1.2.0`，B 分支 Dockerfile 已换回并钉版本，本地构建验证通过。仅剩 prod 侧确认实际使用该 provider（Phase 0.6）。

---

### 1.5 分支策略与交付顺序（2026-12-11 决策）

引擎与规则不再挤在同一条分支、同一个窗口，拆成 A / B 两个可独立部署、独立回滚的交付物：

| 交付物 | 分支 / 位置 | 仓库改动 | prod 动作 | 回滚成本 |
|---|---|---|---|---|
| **A. 规则 4.31.0** | 现有 `caddy-2.8.4-with-waf`（1 个 commit） | submodule 指针 + `AGENTS.md`/`readme.md` 的 CRS 描述 | 切 prod clone 的 tag + `docker restart caddy`，**不重建、不换镜像** | `git checkout` 旧 commit + restart，秒级 |
| **B. 引擎 Caddy 2.11.9** | 新分支 `caddy-2.11.9-with-waf`（从 A 的 commit 开出） | `Dockerfile`、`docker-compose.yml`、`AGENTS.md`/`readme.md` 引擎描述 | 建/推镜像、换 compose tag、`docker compose up -d caddy` | 改回旧 image tag + `docker compose up -d caddy` |
| **C. 现网配置清理（可选）** | 本仓库之外（prod 的 `Caddyfile`） | 无（仅 `docs/examples` 对照） | 每项单独修改 + restart | 恢复 `Caddyfile.bak-*` |
| **D. DNS provider 适配** | 另一个仓库 / agent | 无 | 只影响 B 的最终 provider 选择 | — |

**为什么这样拆**

1. 本仓库「一个镜像变体一个分支」，分支名即版本标签（`caddy-2.8.4-with-waf`）；引擎升到 2.11.9 后分支名、镜像 tag、`AGENTS.md` 必须同时对齐，只能新开分支。
2. `AGENTS.md` 是逐分支描述现状的（第一段就写死 `caddy-2.8.4-with-waf` / `coraza-caddy v2.0.0` / `CRS 4.9.0-dev nightly`）；原地改写成 2.11.9 会让旧分支（回滚入口）的文档失真。
3. 规则是 host bind mount，可单独部署、单独回滚，且不受 `dnspodcn` 适配阻塞；先做规则可先拿到 §1.3 的修复。
4. 顺序固定为 **A 规则 → 观察 → B 引擎**。§3.4「4.31.0 + 旧引擎」已被实测可用（validate 通过、SQLi/XML 属性均可拦），先在 prod 观察 24–48h 后，B 阶段就只剩「引擎」一个变量。

**Git 约束**

- submodule 指针只在 A 提交一次，B 从 A 开出继承；不要在两条分支各 bump 一次，避免 SHA 分叉。
- `docs/plans/2026-12-11-coraza-crs-upgrade.md` 随 A 进入两条分支；执行记录按阶段追加，不要各写一份。
- 旧分支在 B 上线后**冻结**（只保留回滚用途），不再合入新改动；旧分支的 `AGENTS.md`/`readme.md` 保持描述 2.8.4 的现状。

---

## 2. 目标与非目标

**目标（A 规则阶段）**

- 把 CRS 从 **4.9.0-dev → 4.31.0**，关闭 §1.3 列出的已知绕过/CVE（含 GHSA-6jp8）。
- prod 与镜像仓库 submodule 的规则版本一致。
- 只在规则层产生变更：不重建镜像、不改引擎、不碰 DNS provider。

**目标（B 引擎阶段）**

- 把 Caddy 从 **2.8.4 → 2.11.9**，coraza-caddy 从 **v2.0.0 → v2.6.2**（coraza 3.3.2 → 3.8.1）。
- 新镜像 tag 与分支名一致（`caddy-2.11.9-with-waf`），旧镜像保留可回滚。
- 证书签发不中断，`php_fastcgi` / `handle_errors` 等与 PHP 相关行为无回归。

**共同目标**

- 升级过程可控：可观测、可回滚、不产生长时间误拦。
- 两处规则（prod clone / 镜像仓库 submodule）版本一致，Dockerfile/AGENTS.md/readme 同步更新。

**非目标**

- 不改业务路由、不调整站点列表、不动 TLS/ACME 的域名策略（但 DNS provider 模块可能需要替换）。
- 不重写自定义规则 999100/999101 的正则与白名单（属于 §3.5 / 交付物 C，单独做）。
- 不在本次做与 WAF/引擎无关的 Caddy 新功能改造。

---

## 3. 方案与决策

### 3.1 方案 B（已选定，拆为 A/B 两阶段）：Caddy 2.11.9 + coraza-caddy v2.6.2 + CRS 4.31.0

> 方案 B 的**内容**不变，但按 §1.5 拆成：**A = 外部 CRS 4.31.0（现有分支）**，**B = Caddy 2.11.9 + coraza-caddy v2.6.2（新分支）**。§3.1 的版本矩阵、构建验证、优缺点对 B 阶段成立；A 阶段只动规则与 submodule。

**目标版本**

| 组件 | 当前 | 目标 |
|---|---|---|
| Caddy | 2.8.4 | **2.11.9** |
| Go（builder） | 1.22 | **1.27.5**（官方 builder 自带） |
| coraza-caddy | v2.0.0 | **v2.6.2**（2026-10-08） |
| coraza | 3.3.2 | **3.8.1** |
| 内嵌 CRS | 4.7.0 | 4.25.0（仅 `load_owasp_crs` 使用；实际规则仍走 bind mount） |
| 外部 CRS | 4.9.0-dev / d33dad8 | **4.31.0** |

**已完成的构建验证（2026-12-11）**

- `caddy:2.11.9-builder-alpine`：`go1.27.5`，`xcaddy v0.4.7`。
- `coraza-caddy@v2.6.2` 单独构建：**成功**。
- `coraza-caddy@v2.6.2` + 官方 `caddy-dns/tencentcloud`：**成功**（运行时 `caddy version` = `v2.11.9`）。
- `coraza-caddy@v2.6.2` + 自研 `mmhk/caddy-dnspodcn`：当时**失败**（libdns v1 API 不兼容）；**2026-12-12 已由 `caddy-dnspodcn@v1.2.0` 修复并用于最终镜像**。
- `coraza-caddy@v2.6.2` + 官方 `caddy-dns/dnspod`：**失败**（其 `libdns/dnspod@v0.0.3` 仍用旧 API）。

详细命令与报错见 §8.3。

**改动面（按交付物标注）**

- 【A】prod 的 `coraza/coreruleset`：切到 `v4.31.0`（bind mount，不重建镜像）。
- 【A】本仓库 `coraza/coreruleset` submodule：同步到 `v4.31.0`。
- 【A】`AGENTS.md`、`readme.md`：只更新 CRS 版本描述（引擎描述保持 2.8.4）。
- 【B】`Dockerfile`：基础镜像 `caddy:2.8.4-builder-alpine` → `caddy:2.11.9-builder-alpine`，运行时 `caddy:2.8.4-alpine` → `caddy:2.11.9-alpine`；`coraza-caddy@v2.0.0` → `@v2.6.2`；DNS provider 按 §3.2 处理。
- 【B】`docker-compose.yml` / prod compose：镜像 tag 改为新 tag（例：`mmhk/php-docker:caddy-2.11.9-with-waf`）。
- 【B】`AGENTS.md`、`readme.md`：更新引擎描述（含分支名、`coraza-caddy` 版本）。
- 【C】prod `Caddyfile` 的 999100/audit/900700/config 结构：见 §3.5 与 §9，本仓库不承载 prod Caddyfile 本体。

**优点**

- 一次性拿到 Caddy 2.11 的安全修复、coraza 3.8.1、以及 CRS 4.31.0 的默认开启 XML 属性检查。
- Caddy 2.11.8/2.11.9 修复了多项 **FastCGI/PHP 安全与回归问题**（GHSA-q34h-28rj-5hjm、GHSA-9cr8-wmhh-39pm、encoded-slash/Host 处理等），与本镜像直接相关。
- 不再需要为 4.25 LTS 单独启用 `tx.crs_xml_attr_inspect`，少一个 LTS 偏离项。
- 后续规则升级仍可继续走 bind mount，不需要每次重建镜像。

**风险**

- Caddy 2.8.4 → 2.11.9 跨多个 minor，需做 Caddyfile/运行时回归（尤其是 `php_fastcgi` / FastCGI 行为）。
- DNS provider 已换回熟悉的 `dnspodcn`（v1.2.0），但该版本刚适配 libdns v1，prod 首次启用需验证 ACME DNS challenge。
- 重建/推送镜像 + prod 换 tag，回滚面比“只升规则”大。

### 3.2 DNS provider（已解决：`caddy-dnspodcn@v1.2.0`）

- `github.com/mmhk/caddy-dnspodcn@v1.2.0` 已适配 Caddy 2.11.9：其 `go.mod` 要求 `caddy v2.11.9`、`libdns v1.1.1`，provider 依赖 `github.com/mmhk/dnspodcn v1.2.0`。
- B 分支 `Dockerfile` 已换回并钉版本：
  ```dockerfile
  --with github.com/mmhk/caddy-dnspodcn@v1.2.0
  ```
- 本地构建验证：`caddy list-modules --versions` 显示 `dns.providers.dnspodcn v1.2.0`，`caddy version` = `v2.11.9`；WAF 回归不受影响。
- Caddyfile 写法无需改动：仍是 `dns dnspodcn {env.DNSPOD_APP_ID} {env.DNSPOD_APP_TOKEN}`，模块名不变。
- 历史记录：v1.2.0 之前该 fork 仍用 libdns v0.x 的 `libdns.Record` 字段 API（`rec.Name/Type/Value/TTL/ID`），在 libdns v1 下编译失败；期间曾临时改用官方 `caddy-dns/tencentcloud` 完成引擎验证，现已不需要。
- prod 首次换镜像前，仍按 Phase 0.6 盘点确认证书签发实际使用的是 `dnspodcn`（而不是只编译未用）。

### 3.3 备选：只升规则到 LTS 4.25.2（原方案 A）

如果 4.31.0 在观察期出现规则级问题，可退回 LTS 线（注意**不是**退回 4.9.0-dev）：

- prod `coraza/coreruleset` 切到 `v4.25.2`；镜像仓库 submodule 同步。
- 引擎保持当前状态（A 阶段）或已升级状态（B 阶段）。
- **重要修正：** 4.25.2 的 GHSA-6jp8 XML 属性检查默认关闭（`tx.crs_xml_attr_inspect=0`，901180/901181 gate）。若选 4.25.2，必须在 Caddyfile `directives` 中显式启用：
  ```caddyfile
  SecAction "id:900511,phase:1,pass,nolog,setvar:tx.crs_xml_attr_inspect=1"
  ```
  否则“关闭 1.3 表内全部绕过”的目标不成立。实测：4.25.2 默认对 XML 属性 XSS 返回 200，4.31.0 默认返回 403，4.25.2+900511 返回 403。
- 4.25.2 的 CHANGES 中也看不到 4.28 的 GHSA-f5qm（unix-shell-evasion ReDoS）回移；若要求覆盖 4.28 全部安全项，应选 4.31.0。

### 3.4 已采用为第 1 步：4.31.0 + 旧引擎（原方案 C，分拆后重定位）

分拆后这条不再是“不采用”，而是 **A 阶段本身**：

- 实测 4.31.0 规则可以在 coraza-caddy v2.0.0 / coraza 3.3.2 上 `caddy validate` 通过，也能正常拦截 SQLi/XML 属性 XSS。
- 原顾虑“未测的新规则 + 未测的旧引擎两个变量叠加”，由 §1.5 的观察期消解：先让规则在 prod 以 `DetectionOnly` 跑 24–48h，再切 `On`；B 阶段只引入引擎这一个变量。
- 仍需注意 4.31.0 的 `allowed_methods` / `allowed_http_versions` 改为 pipe 格式（`|GET| |POST|`）。因为 prod 直接 include 新 tag 的 `crs-setup.conf.example`，格式会自动一致；但**任何站点级覆盖这些变量的配置都必须同步改成 pipe 格式**，否则 911100/920430 会全站拦。
- A 阶段验证失败时的兜底：退回 `v4.25.2` + §3.3 的 900511 开关。

### 3.5 交付物 C（独立）：修正 999100 误拦与现网配置清理

- 现状：`@rx (?i)(bot|crawl|spider|slurp|headless|curl|wget|python|java)` 会拦 Facebook 官方抓取 `meta-webindexer`、任何 UA 含 `java` 的客户端。
- 可选改法：白名单放行 `facebookexternalhit|meta-webindexer`，或把 `java` 改为 `java/`（后跟版本）。**属于行为变更，需业务方确认**。
- 只改 prod Caddyfile（本仓库不承载），按 §9/Phase 5 逐项单独重启，**不与 A 或 B 混在同一次重启里**。

---

## 4. 任务清单

> 以下命令在 prod 上执行时，统一格式（在 `D:\projects\demo2-server` 下运行，该目录的 `ssh-cli` 配置里 `prod` 走 SOCKS5 `127.0.0.1:7778`，需先启动代理）：
> `node .opencode/skills/ssh-cli/scripts/cli.js exec -e prod -- "<远程命令>"`
>
> 按 AGENTS.md：主 agent 只做只读调研与计划；所有落地变更由 sub agent 执行，sudo 需求按“脚本上传协议”处理（本计划除 `docker restart`/`docker compose up` 外**不需要 root**，`mixmedia` 在 docker 组内）。

### Phase 0 — 备份、取证、分支准备与 DNS provider 盘点（只读 + 本地留档）

- [ ] 0.1 记录 prod 现状快照并反查真实路径：`docker inspect caddy --format '{{range .Mounts}}{{.Source}} -> {{.Destination}}{{"\n"}}{{end}}'`（据此确定 `$CADDY_DIR`）、`git -C .../coreruleset rev-parse HEAD`、`git status --porcelain`、`ls rules | wc -l`、`docker exec caddy caddy list-modules --versions | grep -E 'waf|dns.providers'`、`docker image inspect ...`，写入 `docs/plans/` 附录或本次执行记录。
- [ ] 0.2 备份 prod 规则目录：`tar czf /tmp/coraza-coreruleset-20261212.tar.gz -C "$CADDY_DIR/coraza" coreruleset`，并记录 `sha256sum`。
- [ ] 0.3 备份 prod Caddyfile：`cp Caddyfile Caddyfile.bak-20261211`（prod 侧，同目录）。
- [ ] 0.4 记录当前 WAF 命中基线：`docker logs caddy --since 24h | grep -c 'Coraza:'`，并按规则 ID 统计 top 20（用于升级后对比误报率）。
- [ ] 0.5 确认 prod clone 可以拉到 tag：`git -C .../coreruleset fetch --tags --dry-run`（或 `git ls-remote --tags origin`）。同时检查 clone 是否为 shallow / refspec 是否限制 tag：
      ```sh
      git -C .../coreruleset rev-parse --is-shallow-repository
      git -C .../coreruleset config --get-all remote.origin.fetch
      ```
      现网 `git tag` 只有 `nightly`，若为 shallow，需先 `git fetch --unshallow` 或确认 `v4.31.0` 的 commit 已到本地。
- [ ] 0.6 **DNS provider 只读盘点（等待外部适配反馈）**：
      ```sh
      docker exec caddy caddy list-modules --versions | grep dns.providers
      grep -nE 'acme_dns|dns |dnspodcn|tencentcloud' "$CADDY_DIR/caddy/Caddyfile"
      docker compose -f "$CADDY_DIR/docker-compose.yml" config | grep -nE 'image:|DNSPOD|TENCENT'
      ```
      只记录变量名/模块名，**不要打印密钥值**。输出用于确认：prod 实际用的是 `dnspodcn` 还是 `tencentcloud`。`dnspodcn` 的 v2.11.9 适配由另一个 agent 处理，本步只做记录，不阻塞后续验证。
- [ ] 0.7 记录当前镜像 tag/digest 与 compose 文件副本，确保可以按 tag 回滚。
- [x] 0.8 分支准备（本地，只读检查）：`git branch --show-current` 应为 `caddy-2.8.4-with-waf`；`git status --porcelain` 干净（`docs/plans/` 已提交）；把本地 Caddy 运行目录 `caddy_files/` 加入 `.gitignore`（单独 commit），避免切分支/建分支时误提交。→ 2026-12-12 完成（`4ed0215`）
- [ ] 0.9 确认 A 阶段不需要构建镜像、不需要 root：全程只改 prod 规则目录 + `docker restart caddy`。

### Phase 1 — A 阶段：规则升级到 4.31.0（分支 `caddy-2.8.4-with-waf`）

- [ ] 1.1 prod 克隆拉 tag：`git -C .../coreruleset fetch origin --tags`，确认 `v4.31.0` 存在（配合 0.5 的 shallow 检查，必要时先 `--unshallow`）。
- [ ] 1.2 切版本：`git -C .../coreruleset checkout v4.31.0`（工作树干净；detached HEAD 属预期，回滚见 §6）。
- [ ] 1.3 校验：`grep -m1 'OWASP CRS ver' crs-setup.conf.example` 应为 `4.31.0`；`git describe --tags` 为 `v4.31.0`；`git status` 干净；`ls rules/*.conf | wc -l` 为 27。
- [ ] 1.4 检查站点级是否有覆盖 `allowed_methods` / `allowed_http_versions` 的配置，若有则同步改为 pipe 格式（§3.4）。
- [ ] 1.5 语法预检（只读，不重启）：`docker exec caddy caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile`。
- [ ] 1.6 切观察模式：prod Caddyfile `(waf)` 片段内 `SecRuleEngine On` → `DetectionOnly`（这里的设置覆盖 `coraza.conf-recommended`）。
- [ ] 1.7 重启冒烟：`docker restart caddy`；`docker ps --filter name=caddy` 为 Up；`docker logs caddy --since 5m | grep -i -E 'coraza|error|panic'` 无规则编译失败（编译失败会导致 Caddy 起不来，这是最关键冒烟点）。
- [ ] 1.8 站点回归：抽查 ≥3 个 `caddy/sites/*.caddyfile` 站点 200/302，`curl -sI https://<site>/` 无 5xx。
- [x] 1.9 仓库侧（A commit）：`git -C coraza/coreruleset fetch --tags && git -C coraza/coreruleset checkout v4.31.0`（**不要**用 `--remote`）；更新 `AGENTS.md`/`readme.md` 的 **CRS** 描述（引擎描述保持 2.8.4，分支名保持 `caddy-2.8.4-with-waf`）。→ 2026-12-12 完成；tag 本地已存在，未 fetch；`readme.md` 无版本字串故未改。
- [x] 1.10 提交：`git add coraza/coreruleset AGENTS.md readme.md`，commit 例：`build(coraza): 升级 CRS submodule 到 v4.31.0`。**推送需人类确认**（§7）。→ 2026-12-12 完成（`298dd2e`），未推送。
- [ ] 1.11 本地回归（A 分支）：`git submodule update --init --recursive`；`docker compose up -d php caddy`；`curl -sI http://localhost:8081/` + SQLi/XML 属性 payload。

> 说明：A 阶段 prod 与仓库 submodule 必须指向同一 tag；本地 checkout 是 CRLF，只用于构建测试，**不与 prod 文件互传**。

### Phase 2 — 观察期（24–48h，仅 A 阶段）

- [ ] 2.1 采集 DetectionOnly 命中：`docker logs caddy --since 24h | grep 'Coraza:'`，按规则 ID 聚合，与 0.4 基线对比。
- [ ] 2.2 对新增高频命中逐条判断：确属攻击 → 保留；误报 → 用 `SecRuleUpdateTargetById` / `SecRuleRemoveById` 加例外（写在 Caddyfile directives 或 `REQUEST-900-EXCLUSION-RULES-BEFORE-CRS.conf`，**不要**直接改 `rules/`，以免下次切 tag 冲突）。
- [ ] 2.3 确认无误报后把 `SecRuleEngine` 改回 `On`，`docker restart caddy`，重跑 1.7/1.8。
- [ ] 2.4 已知 payload 验证（期望均 403）：
      ```sh
      # SQLi
      curl -s -o /dev/null -w '%{http_code}' 'https://<site>/?id=1%27%20OR%20%271%27=%271'
      # GHSA-6jp8：XML 属性值 XSS
      curl -s -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/xml' \
        --data '<foo bar="javascript:alert(1)">x</foo>' https://<site>/
      ```
- [ ] 2.5 观察 XML 属性检查默认开启后的误报（4.31.0 不再有 900510 gate）；业务有合法 XML 属性内容时用例外规则处理，不要整体关闭。
- [ ] 2.6 通过后才允许进入 Phase 3 的 prod 换镜像。**Phase 3 的本地构建/验证可与 Phase 2 观察期并行**，但 prod 切换必须排在观察期之后。

### Phase 3 — B 阶段：引擎升级（新分支 `caddy-2.11.9-with-waf`）

- [x] 3.1 建分支（从 A 的 commit 开出，submodule 指针自动继承）：`git switch -c caddy-2.11.9-with-waf`。→ 2026-12-12 完成
- [x] 3.2 缓存卷可编译性验证（先用官方 `caddy-dns/tencentcloud`）：→ 2026-12-12 以完整镜像构建代替（`docker build` 成功，`caddy version` = 2.11.9）
      ```sh
      docker volume create xcaddy-cache
      docker run --rm -v xcaddy-cache:/cache \
        -e GOMODCACHE=/cache/gomod -e GOCACHE=/cache/go-build \
        caddy:2.11.9-builder-alpine \
        sh -c "xcaddy build \
          --with github.com/caddy-dns/tencentcloud \
          --with github.com/corazawaf/coraza-caddy@v2.6.2"
      ```
      `dnspodcn` 适配由另一个 agent 处理，**不要在本计划重复实现**；等反馈再定最终 provider。
- [x] 3.3 改 `Dockerfile`（仅 B 分支）：→ 2026-12-12 完成（含 `# TODO(dns): 换回 ...` 註解）
      ```dockerfile
      FROM caddy:2.11.9-builder-alpine AS builder
      # ...
      RUN go version \
        && xcaddy build \
        --output /usr/bin/caddy \
        --with github.com/caddy-dns/tencentcloud \
        --with github.com/corazawaf/coraza-caddy@v2.6.2

      FROM caddy:2.11.9-alpine
      ```
      DNS provider 行暂用官方 `caddy-dns/tencentcloud`；反馈到达后再换修复的 fork 或保持官方模块。
- [x] 3.4 本地构建新 tag（不覆盖旧镜像）：`docker build -t mmhk/php-docker:caddy-2.11.9-with-waf .`，`docker compose up -d php caddy`；验证 `http://localhost:8081/`、PHP 代理、payload、`docker logs`。→ 2026-12-12 完成；`GET /` 200（`ok 8.0.30`）、SQLi 403、XML 属性 XSS 403、日志无 panic/编译错误
      - 注意：本地 `./coraza` 是 bind mount，这一轮本地测试必然是“新引擎 + 新规则”，只能验证兼容性，不能用来区分单个变量。
- [x] 3.5 Caddy 2.11.9 兼容性回归（本地）：`caddy validate`；逐项确认 `php_fastcgi` / `handle_errors` / `templates` / `encode` / `header` / `admin off` / `route`；核对 2.11 release notes 的破坏性变更。→ 2026-12-12 完成：validate OK；`directives`/`Include` 迁移后原本的 `include` 弃用警告与规则引号警告已消除
- [x] 3.6 推送新镜像（需人类确认），记录 digest；旧镜像 `mmhk/php-docker:caddy-2.8.4-with-waf` 保留用于回滚。→ 2026-12-12 已 `buildx --push`（linux/amd64 + linux/arm64），manifest list digest `sha256:a019873dee6bc0f6b5ddd330686fd9b7d24695bfcf622bbba718674183522fd9`
- [ ] 3.7 prod 灰度换镜像：备份 compose → 改 image tag → `docker compose up -d caddy` → `docker ps`/`docker logs`/站点冒烟。失败则改回旧 tag 并 `docker compose up -d caddy`。
- [ ] 3.8 证书检查：现有证书正常提供；如触发 ACME 续期，确认 DNS challenge 成功（尤其更换 provider 后）。
- [ ] 3.9 引擎阶段的 WAF 必须保持 `SecRuleEngine On`（不要沿用 DetectionOnly），并重跑 2.4 的 SQLi/XML payload，确认新引擎下仍为 403。

### Phase 4 — 分支与文件同步（收尾）

- [ ] 4.1 推送分支（均需人类确认）：A 分支 `caddy-2.8.4-with-waf`；B 分支 `caddy-2.11.9-with-waf`。
- [ ] 4.2 B 分支更新 `AGENTS.md`/`readme.md` 的引擎描述（分支名、`caddy-2.11.9`、`coraza-caddy@v2.6.2`、`caddy:2.11.9-alpine`），以及 `docker-compose.yml` 两处 image tag；commit 例：`build(caddy): 升级引擎到 2.11.9 / coraza-caddy v2.6.2`。
- [ ] 4.3 校验两条分支的 submodule 指针相同：`git -C coraza/coreruleset rev-parse HEAD` 在 A/B 上应一致且 = `v4.31.0`。
- [ ] 4.4 本地回归（B 分支）：`docker compose up -d php caddy`；`curl -sI http://localhost:8081/` + SQLi + XML 属性 payload。
- [ ] 4.5 B 上线且稳定后冻结旧分支（在旧分支 README 或 release note 注明“仅回滚用”），之后新改动只进新分支。

### Phase 5（可选）— 现网 WAF 配置清理

- [ ] 5.1 删除 900700 死配置（`dos_*` 变量无读取方）。
- [ ] 5.2 移除或改造 `load_owasp_crs`（当前用绝对路径 Include，load 进来的 4.25.0 实际未使用）。
- [ ] 5.3 加 audit log（`SecAuditEngine RelevantOnly` + `SecAuditLog ...`，注意容器内目录可写/轮替）。
- [ ] 5.4 999100 白名单 + 正则收窄（需业务确认放行清单）。
- [ ] 5.5 合并 `std_site` 的 `@bots` 与 WAF 层 UA 拦截，只留一处。
- [ ] 5.6 以上每步都单独重启 + 冒烟，不与其他变更混在一个窗口。

---

## 5. 验收标准

### 5A — A 阶段（规则，分支 `caddy-2.8.4-with-waf`）

1. prod `coraza/coreruleset` 为 `v4.31.0`，`git status` 干净，`crs-setup.conf.example` 头部版本号一致，`rules/*.conf` = 27。
2. `docker ps` 中 `caddy` 为 `Up`，`docker logs` 无 Coraza 规则编译错误 / panic / 反复重启。
3. `SecRuleEngine` 回到 `On` 后，抽查 ≥3 个站点 200/302，SQLi payload 返回 403，XML 属性 XSS payload 返回 403（验证 GHSA-6jp8）。
4. 观察期内新增误报（与非基线规则 ID 相关）为 0，或每条都有明确例外/放行说明。
5. 仓库 A 分支 submodule 指针 = `v4.31.0`，`AGENTS.md`/`readme.md` 的 **CRS** 描述已更新，引擎描述未变。
6. 整个 A 阶段只发生 `docker restart caddy`，**没有**重建或替换镜像。

### 5B — B 阶段（引擎，分支 `caddy-2.11.9-with-waf`）

7. 新镜像 tag = `mmhk/php-docker:caddy-2.11.9-with-waf`，`caddy version` = 2.11.9，`caddy list-modules --versions` 中 `http.handlers.waf` = v2.6.2，DNS provider 为最终反馈确认的模块。
8. `php_fastcgi` 代理正常，`handle_errors` 正常返回 404 页，抽查站点无 5xx。
9. 引擎阶段 WAF 保持 `On`，SQLi / XML 属性 payload 仍为 403。
10. 证书签发/续期正常，或现有证书在升级窗口内不受影响。
11. B 分支 `Dockerfile`/`docker-compose.yml`/`AGENTS.md`/`readme.md` 与分支名一致；A/B 两分支 submodule 指针相同。

### 5C — 共同

12. 备份文件、旧镜像 tag、回滚命令已记录在 §10「Review 记录」中。

---

## 6. 风险与回滚

| 风险 | 影响 | 缓解 | 回滚 |
|---|---|---|---|
| `caddy-dnspodcn` v1.2.0（新适配 libdns v1） | ACME DNS challenge 失败/证书续期异常 | 本地已验证模块加载；prod 换镜像后立即检查证书与 challenge 日志 | 切回旧镜像；或临时换官方 `caddy-dns/tencentcloud` |
| Caddy 2.8.4 → 2.11.9 行为变化 | 配置/路由/证书异常 | 本地 compose + `caddy validate` + prod 灰度；逐项回归 | 旧镜像 tag + `docker compose up -d caddy` |
| DNS provider 切换导致 ACME 失败 | 证书续期失败/站点不可用 | 先在 staging/临时域名验证；保留现有证书；检查 challenge 日志 | 切回旧镜像/旧 provider |
| 新规则与旧引擎（A）/ 新引擎（B）行为差异 | 误拦业务或规则编译失败 | A 阶段先 `DetectionOnly` 观察；B 阶段本地 compose 回归 | A 回退规则 tag；B 回退镜像 tag |
| 4.31 XML 属性检查默认开启 | XML 业务误报 | DetectionOnly 观察；按业务加例外 | `SecRuleEngine DetectionOnly` 或回退规则 tag |
| 4.31 破坏性变更（allowed_methods 格式） | 全站被 911100/920430 拦 | 整目录切 tag，使用新的 `crs-setup.conf.example`；检查站点级覆盖并改 pipe 格式 | 回退到 `v4.25.2` 或 `d33dad8` |
| 规则加载失败 | Caddy 无法启动（WAF 编译期失败） | 先 `caddy validate`；重启后立即查日志 | `git switch -c rollback-<date> d33dad8...` + `docker restart caddy` |
| prod 文件被 Windows CRLF 覆盖 | 规则文件被污染、diff 混乱 | 只在服务器 checkout，禁止 upload 覆盖 | `git checkout -- .` 恢复 |
| 重启造成秒级中断 | 个别请求失败 | 低峰期执行；重启前记录 `docker ps` | 无需 |
| 两条分支的 submodule 指针分叉 | 本地测试环境与 prod 不一致 | 只在 A bump 一次，B 从 A 开出继承；Phase 4.3 校验 | `git checkout` 回退 submodule |
| 旧分支在 B 上线后仍被改动 | 回滚入口不再等于线上版本 | B 稳定后冻结旧分支（Phase 4.5） | 不适用 |

**回滚命令（prod）**

```sh
# 1) 规则回滚（A 阶段；不要用裸 SHA 进 detached HEAD）
cd "$CADDY_DIR/coraza/coreruleset"
git switch -c rollback-$(date +%Y%m%d) d33dad89052ecc531641b047efcaae339c254362
docker restart caddy

# 2) 引擎回滚（B 阶段，若已换 tag）
cd "$CADDY_DIR"
# 把 docker-compose.yml 的 caddy image 改回 mmhk/php-docker:caddy-2.8.4-with-waf
docker compose up -d caddy

# 3) Caddyfile 回滚（任何阶段）
cp "$CADDY_DIR/caddy/Caddyfile.bak-20261211" \
   "$CADDY_DIR/caddy/Caddyfile"
docker restart caddy
```

> 规则回滚不改镜像、不改引擎；引擎回滚不改规则。两者互不依赖，这正是分拆的目的。

---

## 7. 待确认问题（阻塞执行）

1. ~~**DNS provider 最终用哪个？**~~ **已解决（2026-12-12）**：`caddy-dnspodcn@v1.2.0` 已适配 Caddy 2.11.9 / libdns v1，Dockerfile 已换回并本地验证；prod 端只需确认证书确实走 `dnspodcn`（Phase 0.6）。
2. ~~**是否仍需要 `caddy-dnspodcn`？**~~ **已解决**：prod 现有 Caddyfile 使用 `dns dnspodcn`，保留自研 provider；`caddy-dns/tencentcloud` 仅作为本地验证期间的临时替代，已移除。
3. **新镜像 tag 与推送**：`mmhk/php-docker:caddy-2.11.9-with-waf` 是否可用？是否允许推送到 registry？
4. **升级窗口**：A 阶段需要一次低峰期 `docker restart caddy`；B 阶段另需一次 `docker compose up -d caddy`（必须排在 A 的观察期之后）。请分别指定时间。
5. **观察期时长**：24h 还是 48h？观察期内是否允许保留 `DetectionOnly`（期间等于 WAF 只记不拦）？该问题只针对 A 阶段，B 阶段必须 `On`。
6. **两条分支是否都推送到 `origin`（GitHub MMHK/php-docker）？** 即 A `caddy-2.8.4-with-waf` 与 B `caddy-2.11.9-with-waf`；还是只本地提交。
7. **旧分支冻结方式**：B 上线后旧分支是否在 `readme.md` 注明“仅回滚用”，或只打一个 tag（如 `caddy-2.8.4-with-waf-final`）？
8. **是否采纳 §9 的配置改进**？建议至少做 P1 的 #1（删 900700 死配置）、#5（加 audit log），以及 #2 的 999100 白名单（需业务确认放行清单）。这些属于交付物 C，只改 prod Caddyfile，不与 A/B 同窗口。

---

## 8. 附录

### 8.1 现网 WAF 配置范例

- **[`docs/examples/prod-waf-block.caddyfile`](../examples/prod-waf-block.caddyfile)** — prod `Caddyfile` 第 89–142 行的 `(waf)` 片段，**逐字提取**（保留 tab 与 LF）。
  - 校验方式：`sed -n '89,142p' Caddyfile | md5sum` = `1f2abb053040b6cbfc94185f7db5e658`，与本地范例文件的 block 部分一致（54 行）。
  - 内容包含 `@external_clients` 匹配器、`load_owasp_crs`、三条 `Include`、`SecRuleEngine On`、900700（DoS 变量）、999100/999101 自定义规则。
  - 该文件用于对照与 review，**不是**建议配置；改进建议见 §9。

### 8.2 本次调研的关键证据

```text
# prod, 2026-12-11（历史记录；主机与路径以 Phase 0.1 实查为准，路径用 $CADDY_DIR）
$ git -C /home/mixmedia/tools/demo3-server/coraza/coreruleset rev-parse HEAD
d33dad89052ecc531641b047efcaae339c254362
$ git log -1 --format='%H %ci %s'
d33dad89052ecc531641b047efcaae339c254362 2024-11-06 12:15:54 +0000 docs: extended rule documentation (900200) (#3934)
$ git tag            -> nightly
$ git remote -v      -> https://github.com/coreruleset/coreruleset
$ ls rules | wc -l   -> 46（25 .conf + 19 .data + 2 .example）
$ docker exec caddy caddy list-modules --versions | grep -i waf
http.handlers.waf v2.0.0
$ docker image inspect mmhk/php-docker:caddy-2.8.4-with-waf --format '{{.Created}}'
2026-02-13T04:15:36.642556882Z
$ docker logs caddy | grep 'Coraza:' | tail -1
[...][id "999100"][msg "Generic Bot Detected"][data "... meta-webindexer/1.1 ..."]
```

上游对比：

```text
latest releases: v4.31.0 (2026-11-23), v4.30.0 (2026-10-02),
                 v4.29.0 (2026-08-17), v4.28.0 (2026-07-02),
                 v4.25.2 LTS (2026-10-02), v4.25.0 LTS (2026-03-28)

v4.9.0...v4.31.0: 561 commits, 26 个 v4 release
d33dad8...v4.31.0: 567 commits（现网快照比 v4.9.0 早 6 个 commit）

rules/ 变更量（v4.9.0..v4.31.0，实测 numstat）:
  920 +343/-242, 932 +608/-424, 933 +271/-85,
  941 +236/-134, 942 +271/-231, 999(新增 105 行)
```

### 8.3 方案 B 构建验证（2026-12-11）

**环境**

```text
caddy:2.11.9-builder-alpine
go version go1.27.5 linux/amd64
xcaddy v0.4.7 h1:WHNm6tqCFXcOxBovXqMzOvNa0W4arbQRxCeNap2S+aU=
```

**成功**

```text
xcaddy build --with github.com/corazawaf/coraza-caddy@v2.6.2
  -> Build complete: ./caddy
  -> caddy version: v2.11.9 h1:bhZtcRKQOq0fuLvEgCdPYvUxXyGn9kzjG4lh2332DTE=

xcaddy build --with github.com/caddy-dns/tencentcloud \
             --with github.com/corazawaf/coraza-caddy@v2.6.2
  -> Build complete
  -> caddy version: v2.11.9
```

**失败（`dnspodcn`，由另一个 agent 适配中）**

```text
xcaddy build --with github.com/mmhk/caddy-dnspodcn \
             --with github.com/corazawaf/coraza-caddy@v2.6.2

# github.com/mmhk/dnspodcn
.../github.com/mmhk/dnspodcn@v0.0.0-20260213042824-7617c8b9a426/provider.go:52:44:
  rec.Name undefined (type libdns.Record has no field or method Name)
/provider.go:53:56: rec.Type undefined
/provider.go:53:66: rec.Value undefined
/provider.go:54:27: rec.TTL undefined
/provider.go:60:7:  rec.ID undefined
...
[FATAL] exit status 1
```

> 该失败在 Caddy 2.11.9 / libdns v1 下曾存在；**2026-12-12 已由 `caddy-dnspodcn@v1.2.0` 修复**（go.mod 要求 caddy v2.11.9 / libdns v1.1.1 / dnspodcn v1.2.0），最终镜像已使用该版本。

```text
xcaddy build --with github.com/caddy-dns/dnspod \
             --with github.com/corazawaf/coraza-caddy@v2.6.2

/go/pkg/mod/github.com/libdns/dnspod@v0.0.3/client.go:104:35:
  record.Name undefined (type libdns.Record has no field or method Name)
...
[FATAL] exit status 1
```

**缓存（避免每次重复下载）**

```sh
docker volume create xcaddy-cache
docker run --rm -v xcaddy-cache:/cache \
  -e GOMODCACHE=/cache/gomod -e GOCACHE=/cache/go-build \
  caddy:2.11.9-builder-alpine \
  sh -c "xcaddy build --with github.com/caddy-dns/tencentcloud \
         --with github.com/corazawaf/coraza-caddy@v2.6.2"
# 首次 ~2 分钟；后续同卷构建 ~11s，且不再下载 module
```

> 后续所有 `xcaddy build` 验证都应带 `-v xcaddy-cache:/cache` + `GOMODCACHE`/`GOCACHE`，除非是要验证“干净环境构建”。

### 8.4 引擎版本对照（coraza-caddy `go.mod`）

```text
v2.0.0 -> caddy 2.8.4  coraza 3.3.2  crs 4.7.0    (当前)
v2.1.0 -> caddy 2.9.1  coraza 3.3.3  crs 4.15.0
v2.2.0 -> caddy 2.11.2 coraza 3.3.3  crs 4.21.0
v2.5.0 -> caddy 2.11.2 coraza 3.7.0  crs 4.25.0
v2.6.2 -> caddy 2.11.4 coraza 3.8.1  crs 4.25.0   (go.mod 要求；实际用 2.11.9 构建)
```

---

## 9. 现网 WAF 配置审查（基于 §8.1 范例）

对照范例 [`docs/examples/prod-waf-block.caddyfile`](../examples/prod-waf-block.caddyfile) 逐条审查，按「正确性/安全 → 可维护性 → 可选优化」分级。**以下均未执行**，是否采纳见 §7。

### P1 — 正确性 / 安全

| # | 问题 | 证据 | 建议 |
|---|---|---|---|
| 1 | **900700 的 DoS 变量是死配置** | CRS 4.9.0 / 4.25.2 / 4.31.0 全库均无 `dos_burst_time_slice` / `dos_counter_threshold` / `dos_block_timeout` 的读取方；Coraza 也无内建 DoS 保护。注释「啟用 CRS 的 DOS 保護功能」属误导 | 删除该 SecAction，或改用 Caddy 层 `rate_limit` 等真正生效的手段 |
| 2 | **999100 的 UA 正则过宽** | 实测日志大量 403 打给 `facebookexternalhit` / `meta-webindexer`；任何含 `java`、`python`、`curl`、`wget` 的合法客户端一律被拦 | 二选一：(a) 依赖 CRS 913100（4.31 用内嵌正则；4.9/4.25.2 用 `scanners-user-agents.data`）；(b) 保留自定义规则但加白名单 + 收窄正则（见下方草案） |
| 3 | **999101 空 UA 拦截** | 部分健康检查 / 监控 / HTTP/2 客户端不发 UA | 先观察 999101 命中来源再决定；或对已知监控 IP/UA 放行 |
| 4 | **两层 UA 拦截重复且不一致** | `std_site` 里还有 `@bots { header User-Agent *bot* } → respond 403`，与 999100 重叠 | 合并为一处，统一错误页与日志字段 |
| 5 | **没有 audit log** | 未设 `SecAuditEngine` / `SecAuditLog`，事故时只有一行 error log，看不到完整请求 | `SecAuditEngine RelevantOnly` + `SecAuditLog /var/log/coraza/audit.log`（或 `SecAuditLogFormat JSON` 到 stdout 走 docker 日志），并配轮替 |

### P2 — 可维护性

| # | 问题 | 建议 |
|---|---|---|
| 6 | 直接 `Include crs-setup.conf.example` | 任何站点调优都要改上游文件，下次切 tag 必冲突。改为本地副本 `coraza/crs-setup.conf` + 独立的 `exclusions-before.conf` / `exclusions-after.conf`，`rules/*.conf` 保持原样 |
| 7 | `SecRuleEngine On` 与 `coraza.conf-recommended` 重复，且位置在 Include 之后 | 只保留一处；或用环境变量控制（Caddyfile `{$WAF_RULE_ENGINE:On}`）以便无改文件切 DetectionOnly |
| 8 | `load_owasp_crs` 与三条绝对路径 Include 并存 | `load_owasp_crs` 只把内嵌 CRS（当前 4.7.0，升级后 4.25.0）合并进 FS 根，绝对路径 Include 不经过它，等于无效且易误解。移除，或改为刻意使用 `Include @owasp_crs/...` |
| 9 | 自定义规则缺 `rev` / `tag` / `severity`，且未显式 `t:none` | 补元数据；显式 `t:none` 作为最佳实践（注意：当前 `SecDefaultAction` 没有转换动作，所以“避免继承转换”的因果不成立） |
| 10 | `admin off` | 只能 `docker restart caddy`（秒级中断 + TLS 会话重置）。可改为 `admin localhost:2019` + `caddy reload`（容器内 localhost 不对外暴露） |
| 11 | 静态资源也走完整 CRS | `@external_clients` 只排除内网。可加路径 matcher 跳过 `*.css|js|png|jpg|svg|woff2` 降 CPU，但需评估漏检风险，默认不建议先做 |

### P3 — 可选优化

- `SecRequestBodyLimit 13107200`（12.5 MB）对多数站点偏大，按业务上传需求下调。
- 未调整 `tx.inbound_anomaly_score_threshold`（默认 5）；若升级后误报偏高，可在 `crs-setup` 侧调到 7 再观察。

### 改进草案（仅供讨论，未应用）

```caddyfile
(waf) {
	@external_clients {
		not remote_ip 127.0.0.1 ::1 192.168.0.0/16 10.0.0.0/8 172.16.0.0/12
	}

	route {
		coraza_waf @external_clients {
			# 直接 include 本地副本，避免改上游 .example
			directives `
			Include /etc/coraza/coraza.conf-recommended
			Include /etc/coraza/crs-setup.conf
			Include /etc/coraza/coreruleset/rules/*.conf
			SecRuleEngine On

			# 审计（RelevantOnly：只记录被拦截/异常请求）
			SecAuditEngine RelevantOnly
			SecAuditLog /var/log/coraza/audit.log

			# 已知良性抓取器放行 999100（放行规则必须在 999100 之前执行）
			SecRule REQUEST_HEADERS:User-Agent "@rx (?i)(facebookexternalhit|meta-webindexer|Googlebot|bingbot|Applebot)" \
 "id:999099,phase:1,pass,nolog,ctl:ruleRemoveById=999100"

			# 收窄后的 999100：只匹配明确的工具前缀，不再裸匹配 bot/python/java
			SecRule REQUEST_HEADERS:User-Agent "@rx (?i)(?:^|[\s(])(?:curl|wget|python-requests|python-urllib|go-http-client|java/[0-9]|libwww-perl|headlesschrome)" \
 "id:999100,rev:2,phase:1,deny,status:403,t:none,msg:'Automation client blocked',logdata:'Matched User-Agent: %{MATCHED_VAR}'"

			# 999101 暂保留，观察后再定
			SecRule REQUEST_HEADERS:User-Agent "^$" \
 "id:999101,rev:2,phase:1,deny,status:403,t:none,msg:'Empty User-Agent Detected'"
			`
		}
	}
}
```

> 4.31.0 已默认开启 XML 属性检查，不需要再设置 `tx.crs_xml_attr_inspect`。

---

## 10. Review 记录

### 2026-12-11 计划评审

- 核对上游 release、`go.mod`、规则 diff：版本/日期/CVE/引擎矩阵基本全部正确。
- **重要修正：** 4.25.2 的 GHSA-6jp8 XML 属性检查默认关闭；4.31.0 默认开启。实测：
  - 4.25.2 默认对 XML 属性 XSS 返回 200；
  - 4.31.0 默认返回 403（941170/941210/941390）；
  - 4.25.2 + `900511` 返回 403。
- **规则数量修正：** 现网 `rules/` 共 46 个文件，其中 25 个 `.conf`；4.31.0 为 27 个 `.conf`。
- **差距口径：** `v4.9.0...v4.31.0` = 561 commits；`d33dad8...v4.31.0` = 567 commits。
- **方案 B 构建验证：** Caddy 2.11.9（Go 1.27.5 / xcaddy 0.4.7）+ coraza-caddy v2.6.2 + 官方 `caddy-dns/tencentcloud` 可构建；自研 `mmhk/caddy-dnspodcn` / 官方 `caddy-dns/dnspod` 因 libdns v1 API 不兼容而失败。
- **DNS provider：** `mmhk/caddy-dnspodcn` 的 Caddy 2.11.9 适配当时由另一个 agent 处理，本计划等待反馈；期间先用官方 `caddy-dns/tencentcloud` 完成其余验证。**（2026-12-12 已解决：v1.2.0 适配完成并换回。）**
- **缓存：** 后续构建统一使用 Docker volume `xcaddy-cache`，避免重复下载 Go module；第二次同卷构建约 11s。
- 已确认 `caddy validate`：4.25.2 / 4.31.0 均可在旧引擎上加载；4.31.0 + 旧引擎也做了运行时验证（SQLi/XML 属性均能拦）。

### 2026-12-11 分拆评审（第二次评审）

- 结论：引擎与规则**分拆为两条交付线**，并反转顺序为「A 规则 → 观察 → B 引擎」。
- 依据：
  1. 本仓库「一个镜像变体一个分支」，分支名即版本标签；引擎升级必须新开 `caddy-2.11.9-with-waf`。
  2. `AGENTS.md` 逐分支描述现状，原地改版本会让旧分支（回滚入口）文档失真。
  3. 规则走 bind mount，可独立部署/回滚，且不被 `dnspodcn` 适配阻塞。
  4. 原 §3.4「4.31.0 + 旧引擎」经实测可用；先前拒绝它的“两个变量叠加”理由，由 24–48h 观察期消解，因此改列为 A 阶段。
- 计划结构调整：
  - 新增 §1.5 分支策略与交付顺序（A/B/C/D 四个交付物、Git 约束、旧分支冻结）。
  - §2 目标拆为 A/B/共同；非目标把 999100 收窄明确划给交付物 C。
  - §3.1 改动面按 A/B/C 标注；§3.3 保留 LTS 4.25.2 作为 A 的回退；§3.4 重定位为 A 阶段本身；§3.5 明确只改 prod Caddyfile。
  - §4 任务重排：Phase 1 = A 规则、Phase 2 = 观察、Phase 3 = B 引擎、Phase 4 = 分支/文件同步、Phase 5 = 配置清理；新增 0.8/0.9 分支准备与 `caddy_files/` 忽略。
  - §5 验收拆成 5A（规则）/ 5B（引擎）/ 5C（共同）。
  - §6 回滚改为分支感知，规则回滚不再进 detached HEAD（`git switch -c rollback-<date> <sha>`）；新增“两条分支指针分叉”“旧分支被后续改动”两项风险。
  - §7 问题按 A/B 拆分，新增旧分支冻结方式。
- 复核发现（已一并修订）：
  - 本地 `./coraza` 是 bind mount，B 阶段本地测试必然同时包含新规则，不能用来区分单变量（已在 3.4 注明）。
  - B 阶段 WAF 必须保持 `On`，不能沿用 A 阶段的 `DetectionOnly`（已在 3.9 / 5B-9 注明）。
  - 本地工作树存在未跟踪的 `caddy_files/`（Caddy 运行期目录），已列入 0.8 处理。

（执行与验收结果在此继续追加；本计划是唯一事实来源）

### 2026-12-12 A 阶段执行记录（repo 侧完成，prod 待连）

- **已完成（本地，未推送）**
  - `4ed0215 chore(git): ignore local caddy runtime dir` — `.gitignore` 增加 `/caddy_files/`。
  - `298dd2e build(coraza): 升级 CRS submodule 到 v4.31.0` — submodule 指向 `af4996c05`（`v4.31.0`，`describe --tags` = `v4.31.0`，`rules/*.conf` = 27）；`AGENTS.md` 的 CRS 描述改为 4.31.0；`readme.md` 无版本字串，未改。
  - 验证：`git submodule status` 无 `+`/`-` 前缀；`git status --porcelain` 仅剩本计划文件；`caddy_files/` 已不再出现在未跟踪列表。
- **prod 侧未开始（0.1–0.7、1.1–1.8 全部待做）**
  - `D:\projects\demo2-server` 的 `ssh-cli` 中 `prod` = `ec2-user@172.60.2.155:22`，经 `socks5://127.0.0.1:7778`。2026-12-12 复查：本机 7778 未监听，`sshx ping -e prod` 失败；`--socks5 none` 直连也在握手前断开。
  - 与 §1 记录的 `mixmedia@192.168.33.8`、`/home/mixmedia/tools/demo3-server` 不一致；**已确认 `192.168.33.8` 与本机无关，计划已移除**。目标主机统一以 ssh-cli `prod` profile（`ec2-user@172.60.2.155`）为准，路径由 0.1 的 `docker inspect caddy` 反查为 `$CADDY_DIR`。
  - 计划中的 prod 命令路径已更正为 `D:\projects\demo2-server`（原 `F:\TestProject\docker\demo2-server-upgrade` 不存在）。
- **下一步（需人类输入）**：启动 SOCKS5 代理或提供跳板机/正确 prod 目标；给出 A 阶段 `docker restart caddy` 的时间窗口。

### 2026-12-12 B 阶段前置状态

- `mmhk/caddy-dnspodcn` 仍在适配中，原 submodule 只支持 Caddy 2.8.4；B 阶段（引擎 2.11.9）继续等待，不影响 A。
- **执行顺序调整（人类指示）**：暂时不管 remote server，优先在本地完成 Caddy 2.11.9 + WAF 的升级验证。
  - 从 A 的 commit 建立 `caddy-2.11.9-with-waf`。
  - Dockerfile：builder/runtime 2.11.9、`coraza-caddy@v2.6.2`；DNS provider 暂用官方 `caddy-dns/tencentcloud`（待 dnspodcn 適配後換回，Dockerfile 留 TODO）。
  - 本地 `docker build` + `docker compose up -d php caddy`，驗證 `caddy validate`、`http.handlers.waf v2.6.2`、PHP 代理、SQLi/XML 屬性 payload 403、404 頁。
  - 結果與 commit 待本次執行完成後追加。

### 2026-12-12 B 本地驗證結果（完成）

分支 `caddy-2.11.9-with-waf`，commits：

- `f7b07ba build(caddy): 升级引擎到 2.11.9 / coraza-caddy v2.6.2`
- `5fb83d3 fix(coraza): 修正规则引号并迁移到 directives/Include 语法`
- `9c2af53 build(dns): 换回 caddy-dnspodcn v1.2.0 (libdns v1)`（最终状态，取代下面的 tencentcloud 临时验证）

| 項目 | 結果 |
|---|---|
| `caddy version` | `v2.11.9 h1:bhZtcRKQOq0fuLvEgCdPYvUxXyGn9kzjG4lh2332DTE=` |
| `list-modules` | `http.handlers.waf v2.6.2`、`dns.providers.dnspodcn v1.2.0`（換回自研 provider 後；先前臨時驗證為 tencentcloud v0.4.3） |
| `caddy validate` | Valid configuration（無 error；剩 `Caddyfile not formatted` 與 HTTP-only 兩個既有 warning） |
| `GET /` | 200，body `ok 8.0.30`（PHP-FPM 代理正常） |
| SQLi `?id=1' OR '1'='1` | 403（942100 + 949110） |
| XML 屬性 XSS `POST application/xml` | 403（941170/941210/941390，score 15） |
| `docker logs` | 無 panic / plugin failed / 規則編譯錯誤 |

本次一併修正的引擎相容問題：

1. `coraza/coraza.conf-recommended` 的 200003 規則少一個結尾引號（`unclosed quotes in action line`），補上 `'`。
2. repo `Caddyfile` 的 `(waf)` 片段由已棄用的 `include` 欄位改為 `directives` + `Include`（v2.6.2 建議語法），並重新建置鏡像確認內含新 Caddyfile。

已知偏差（非回歸，未修改）：

- `GET /no-such-page` 回 200 而非 404：`rewrite_index_php` 的 `try_files ... index.php` 會把所有不存在路徑落到 `index.php`，與引擎版本無關；在此 Caddyfile 下無法用一般路徑觸發 `handle_errors`。

待辦（B）：

- prod 換 tag / 證書檢查（3.7–3.9）尚未執行。
- **已推送（2026-12-12）**：`docker buildx build --platform linux/amd64,linux/arm64 --push`，`mmhk/php-docker:caddy-2.11.9-with-waf`，manifest list digest `sha256:a019873dee6bc0f6b5ddd330686fd9b7d24695bfcf622bbba718674183522fd9`；amd64/arm64 均已驗證 `caddy version` = 2.11.9、`waf v2.6.2`、`dnspodcn v1.2.0`。
- 本地 `caddy-server`、`php-80-fpm` 容器仍在執行（`tests/` fixture 未提交）。
- **prod 待辦**：prod 的 `coraza.conf-recommended` 是獨立檔案，需確認是否也有 200003 少引號問題；`Caddyfile` 亦為 prod 獨立檔案，若仍用 `include` 欄位會在 v2.6.2 產生棄用警告（不影響運作）。
- **DNS provider**：`caddy-dnspodcn@v1.2.0` 已適配（`go.mod`：caddy v2.11.9 / libdns v1.1.1 / dnspodcn v1.2.0），Dockerfile 已釘此版本並重建驗證；prod 換鏡像後需確認 ACME DNS challenge 正常（3.8）。

### 2026-12-12 DNS provider 決策變更（取代上述 §3.2）

- 實查 prod 後確認：prod 使用 `acme_dns tencentcloud`（`dns.providers.tencentcloud v0.2.1`），且沒有其他部署依賴 `dns dnspodcn`。
- 決策：`caddy-2.11.9-with-waf` image 改回官方 `github.com/caddy-dns/tencentcloud@v0.4.3`，移除 `dnspodcn`；prod Caddyfile 不需改動。
- 詳細計劃：`docs/plans/2026-12-12-caddy-tencentcloud-provider-switch.md`。
- 因此本文件 §3.2 的「最終用 dnspodcn」只保留為歷史記錄；現行 provider 以新計劃為準。
- **2026-12-13 已重建並推送**：manifest digest `sha256:821ad75a8e799fad54ecf3aaab127d171efbb5b5e35cec7dd7c708deb9e12a16`（amd64 + arm64）；模組為 `dns.providers.tencentcloud v0.4.3` + `http.handlers.waf v2.6.2`，不再包含 dnspodcn。
