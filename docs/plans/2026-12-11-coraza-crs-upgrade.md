# Coraza WAF 规则 + Caddy 引擎升级计划（方案 B）

- 状态：**方案 B 已选定（Caddy 2.11.9 + coraza-caddy v2.6.2 + CRS 4.31.0）；DNS provider 由外部 agent 适配中，等待反馈；执行窗口待定（尚未执行任何变更）**
- 创建日期：2026-12-11
- 更新日期：2026-12-11（评审后由“只升规则”改为“引擎 + 规则一起升”）
- 涉及环境：`prod`（ssh profile `prod` = `mixmedia@192.168.33.8`）
- 涉及仓库：`MMHK/php-docker` 分支 `caddy-2.8.4-with-waf`（本目录）
- 关联路径：`/home/mixmedia/tools/demo3-server/coraza`（prod 上独立的规则目录，bind mount 到 Caddy 容器 `/etc/coraza`）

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
2. **镜像里不含规则**（`Dockerfile` 只 `COPY Caddyfile`/`errors.html`），规则升级与引擎升级可以分开验证，但本次方案 B 两者一起做。
3. prod 的 `corazeruleset` 目录**不是**本仓库的 submodule，而是另一次独立 clone（同为 `d33dad8`）。因此有**两处**需要同步：镜像仓库的 submodule 指针 + prod 的 clone。
4. 本机 Windows checkout 的文件是 **CRLF**（`crs-setup.conf.example` 本地 34129 字节 / 831 个 CRLF，上游/ prod 33298 字节纯 LF）。**禁止**把本地文件上传覆盖 prod，必须在服务器上自行 checkout。
5. Caddy 配置 `admin off`，没有 admin API，只能 `docker restart caddy`（秒级中断）。
6. **引擎升级必须重建镜像并推送**；Caddy 2.11.9 最低要求 Go 1.26，官方 builder 镜像 `caddy:2.11.9-builder-alpine` 自带 Go 1.27.5。
7. **DNS provider 由另一个 agent 负责适配 Caddy 2.11.9**：自研 `mmhk/caddy-dnspodcn`（及其 `mmhk/dnspodcn` provider）目前仍使用旧版 libdns v0.x 结构体 API，在 libdns v1 下编译失败；该适配**不在本计划范围内**，等待反馈。本计划先用官方 `caddy-dns/tencentcloud` 或移除该插件完成引擎/规则验证，最终镜像再按反馈选择 provider。

---

## 2. 目标与非目标

**目标**

- 把 Caddy 从 **2.8.4 → 2.11.9**，coraza-caddy 从 **v2.0.0 → v2.6.2**（coraza 3.3.2 → 3.8.1）。
- 把 CRS 从 **4.9.0-dev → 4.31.0**，关闭 §1.3 列出的已知绕过/CVE（含 GHSA-6jp8）。
- 升级过程可控：可观测、可回滚、不产生长时间误拦；DNS 证书签发不中断。
- 升级后两处规则（prod clone / 镜像仓库 submodule）版本一致，Dockerfile/AGENTS.md 同步更新。

**非目标**

- 不改业务路由、不调整站点列表、不动 TLS/ACME 的域名策略（但 DNS provider 模块可能需要替换）。
- 不重写自定义规则 999100/999101（其误报问题单列为可选项，见 §3.5）。
- 不在本次做与 WAF/引擎无关的 Caddy 新功能改造。

---

## 3. 方案与决策

### 3.1 方案 B（已选定）：Caddy 2.11.9 + coraza-caddy v2.6.2 + CRS 4.31.0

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
- `coraza-caddy@v2.6.2` + 自研 `mmhk/caddy-dnspodcn`：**失败**（libdns v1 API 不兼容；该 fork 正由另一个 agent 适配 2.11.9，等待反馈）。
- `coraza-caddy@v2.6.2` + 官方 `caddy-dns/dnspod`：**失败**（其 `libdns/dnspod@v0.0.3` 仍用旧 API）。

详细命令与报错见 §8.3。

**改动面**

- `Dockerfile`：基础镜像 `caddy:2.8.4-builder-alpine` → `caddy:2.11.9-builder-alpine`，运行时 `caddy:2.8.4-alpine` → `caddy:2.11.9-alpine`；`coraza-caddy@v2.0.0` → `@v2.6.2`；DNS provider 按 §3.2 处理。
- `docker-compose.yml` / prod compose：镜像 tag 改为新 tag（例：`mmhk/php-docker:caddy-2.11.9-with-waf`）。
- prod 的 `coraza/coreruleset`：切到 `v4.31.0`。
- 本仓库 `coraza/coreruleset` submodule：同步到 `v4.31.0`。
- `AGENTS.md`、`readme.md`：更新引擎/CRS 版本描述。

**优点**

- 一次性拿到 Caddy 2.11 的安全修复、coraza 3.8.1、以及 CRS 4.31.0 的默认开启 XML 属性检查。
- Caddy 2.11.8/2.11.9 修复了多项 **FastCGI/PHP 安全与回归问题**（GHSA-q34h-28rj-5hjm、GHSA-9cr8-wmhh-39pm、encoded-slash/Host 处理等），与本镜像直接相关。
- 不再需要为 4.25 LTS 单独启用 `tx.crs_xml_attr_inspect`，少一个 LTS 偏离项。
- 后续规则升级仍可继续走 bind mount，不需要每次重建镜像。

**风险**

- Caddy 2.8.4 → 2.11.9 跨多个 minor，需做 Caddyfile/运行时回归（尤其是 `php_fastcgi` / FastCGI 行为）。
- DNS provider 由外部 agent 适配 2.11.9，本计划暂不阻塞；但最终镜像必须使用可用的 provider（等待反馈）。
- 重建/推送镜像 + prod 换 tag，回滚面比“只升规则”大。

### 3.2 DNS provider（外部处理中，暂不阻塞）

**现状：** 自研 `github.com/mmhk/caddy-dnspodcn` 尚未适配 libdns v1，在 Caddy 2.11.9 下编译失败，根因是其 provider `github.com/mmhk/dnspodcn` 仍按 libdns v0.x 的 `libdns.Record` 结构体字段（`rec.Name` / `rec.Type` / `rec.Value` / `rec.TTL` / `rec.ID`）编程。该 fork 正由另一个 agent 修正适配 **Caddy 2.11.9**，**本计划等待其反馈**，不再把它当作阻塞项。

在反馈到达前，本计划用以下方式继续验证引擎/规则：

- 官方 `caddy-dns/tencentcloud`（已实测可构建）；或
- 暂时从 Dockerfile 移除 DNS provider（仅用于本地验证）。

最终生产镜像使用哪个 provider，由反馈决定。若最终仍需 `dnspodcn`，按下方路径 2 处理；若 prod 实际使用腾讯云，按路径 1 换官方模块。

**路径 1（备选，若 prod 确实使用腾讯云 DNSPod）：换官方 `caddy-dns/tencentcloud`**

- 模块名：`dns.providers.tencentcloud`（官方 README 明确支持腾讯云 DNSPod）。
- 构建已验证：`xcaddy build --with github.com/caddy-dns/tencentcloud --with github.com/corazawaf/coraza-caddy@v2.6.2` 成功。
- Caddyfile 配置从 `dns dnspodcn {env.DNSPOD_APP_ID} {env.DNSPOD_APP_TOKEN}` 迁移为：
  ```caddyfile
  tls {
      dns tencentcloud {
          secret_id {env.TENCENTCLOUD_SECRET_ID}
          secret_key {env.TENCENTCLOUD_SECRET_KEY}
      }
  }
  ```
  或全局：
  ```caddyfile
  {
      acme_dns tencentcloud {
          secret_id {env.TENCENTCLOUD_SECRET_ID}
          secret_key {env.TENCENTCLOUD_SECRET_KEY}
      }
  }
  ```
- 需要确认 prod 当前的 `acme_dns`/`dns` 究竟写的是 `tencentcloud` 还是 `dnspodcn`；现有计划文本写的是 `acme_dns tencentcloud`，但镜像里编的是 `dnspodcn`，两者需要对齐。

**路径 2（正在由另一个 agent 处理）：把 `mmhk/dnspodcn` 移植到 libdns v1**

- 同步更新 `mmhk/caddy-dnspodcn` 的 `go.mod`：Caddy 2.11.9 + libdns v1。
- 把 `provider.go` 的 `rec.Name/Type/Value/TTL/ID` 改成 libdns v1 的 record API（TXT/CNAME 等类型化 record，或 `libdns.RR` 适配层）。
- 该工作**已由另一个 agent 接手**，本计划等待其反馈；本计划不重复实现，也不把它列为阻塞。

**路径 3（若 `dnspodcn` 实际未被使用）：直接从 Dockerfile 移除**

- 如果 prod 的证书签发走的是别的方式（已有证书、HTTP challenge、或另一个 DNS 模块），最快是删掉 `--with github.com/mmhk/caddy-dnspodcn`。
- 必须先确认，不能凭镜像里有就假设在用。

**决策建议：** 等待 `dnspodcn` 适配反馈；同时做 Phase 0.6 的只读盘点，确认 prod 实际 DNS provider。若反馈可用，直接使用修好的 fork；若 prod 实际是腾讯云且不想等，可走路径 1 换官方模块。无论哪条，Caddyfile 的模块名/环境变量都要在 prod 侧对齐。

### 3.3 备选：只升规则（原方案 A，LTS 4.25.2）

如果引擎升级窗口来不及，仍可退回“只升规则”：

- prod `coraza/coreruleset` 切到 `v4.25.2`；镜像仓库 submodule 同步。
- 引擎保持 `coraza-caddy v2.0.0` / Caddy 2.8.4 / coraza 3.3.2。
- **重要修正：** 4.25.2 的 GHSA-6jp8 XML 属性检查默认关闭（`tx.crs_xml_attr_inspect=0`，901180/901181 gate）。若选 A，必须在 Caddyfile `directives` 中显式启用：
  ```caddyfile
  SecAction "id:900511,phase:1,pass,nolog,setvar:tx.crs_xml_attr_inspect=1"
  ```
  否则“关闭 1.3 表内全部绕过”的目标不成立。实测：4.25.2 默认对 XML 属性 XSS 返回 200，4.31.0 默认返回 403，4.25.2+900511 返回 403。
- 4.25.2 的 CHANGES 中也看不到 4.28 的 GHSA-f5qm（unix-shell-evasion ReDoS）回移；若要求覆盖 4.28 全部安全项，应选 4.31.0。

### 3.4 不采用：4.31.0 + 旧引擎（原方案 C）

- 实测 4.31.0 规则可以在 coraza-caddy v2.0.0 / coraza 3.3.2 上 `caddy validate` 通过，也能正常拦截 SQLi/XML 属性 XSS。
- 但它把“未测的新规则 + 未测的旧引擎”两个变量叠在一起，且 4.31.0 的 `allowed_methods` / `allowed_http_versions` 改为 pipe 格式（`|GET| |POST|`），旧配置若覆盖这些变量会全站被 911100/920430 拦。
- 既然本次已经决定升级 Caddy，**不再走这条**；仅作为 B 失败时的最后兜底。

### 3.5 可选：修正 999100 误拦

- 现状：`@rx (?i)(bot|crawl|spider|slurp|headless|curl|wget|python|java)` 会拦 Facebook 官方抓取 `meta-webindexer`、任何 UA 含 `java` 的客户端。
- 可选改法：白名单放行 `facebookexternalhit|meta-webindexer`，或把 `java` 改为 `java/`（后跟版本）。**属于行为变更，需业务方确认**。
- 可与本次升级同窗口，也可单独做；不要和规则/引擎变更混在同一次重启里。

---

## 4. 任务清单

> 以下命令在 prod 上执行时，统一格式（在仓库根 `F:\TestProject\docker\demo2-server-upgrade` 下运行）：
> `node .opencode/skills/ssh-cli/scripts/cli.js exec -e prod -- "<远程命令>"`
>
> 按 AGENTS.md：主 agent 只做只读调研与计划；所有落地变更由 sub agent 执行，sudo 需求按“脚本上传协议”处理（本计划除 `docker restart`/`docker compose up` 外**不需要 root**，`mixmedia` 在 docker 组内）。

### Phase 0 — 备份、取证与 DNS provider 盘点（只读 + 本地留档）

- [ ] 0.1 记录 prod 现状快照：`git -C .../coreruleset rev-parse HEAD`、`git status --porcelain`、`ls rules | wc -l`、`docker exec caddy caddy list-modules --versions | grep -E 'waf|dns.providers'`、`docker image inspect ...`，写入 `docs/plans/` 附录或本次执行记录。
- [ ] 0.2 备份 prod 规则目录：`tar czf /home/mixmedia/temp/coraza-coreruleset-20261211.tar.gz -C /home/mixmedia/tools/demo3-server/coraza coreruleset`，并记录 `sha256sum`。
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
      grep -nE 'acme_dns|dns |dnspodcn|tencentcloud' /home/mixmedia/tools/demo3-server/caddy/Caddyfile
      docker compose -f /home/mixmedia/tools/demo3-server/docker-compose.yml config | grep -nE 'image:|DNSPOD|TENCENT'
      ```
      只记录变量名/模块名，**不要打印密钥值**。输出用于确认：prod 实际用的是 `dnspodcn` 还是 `tencentcloud`。`dnspodcn` 的 v2.11.9 适配由另一个 agent 处理，本步只做记录，不阻塞后续验证。
- [ ] 0.7 记录当前镜像 tag/digest 与 compose 文件副本，确保可以按 tag 回滚。

### Phase 1 — 引擎与镜像升级（方案 B）

- [ ] 1.1 用缓存卷做一次“可编译性”验证，避免每次重复下载 Go module：
      ```sh
      docker volume create xcaddy-cache
      docker run --rm -v xcaddy-cache:/cache \
        -e GOMODCACHE=/cache/gomod -e GOCACHE=/cache/go-build \
        caddy:2.11.9-builder-alpine \
        sh -c "xcaddy build \
          --with github.com/caddy-dns/tencentcloud \
          --with github.com/corazawaf/coraza-caddy@v2.6.2"
      ```
      本步先用官方 `caddy-dns/tencentcloud` 验证除 `dnspodcn` 外的所有组件。`dnspodcn` 的适配由另一个 agent 处理，等待反馈后再决定最终 provider；不要在本计划里重复实现。
- [ ] 1.2 修改 `Dockerfile`：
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
      DNS provider 行暂用官方 `caddy-dns/tencentcloud`；等待 `dnspodcn` 反馈后，再改为修好的 fork 或保持官方模块。
- [ ] 1.3 本地构建并打新 tag（不覆盖旧镜像）：
      ```sh
      docker build -t mmhk/php-docker:caddy-2.11.9-with-waf .
      docker compose up -d php caddy
      ```
      验证 `http://localhost:8081/`、PHP 代理、恶意 payload 与 `docker logs`。
- [ ] 1.4 Caddy 2.11.9 兼容性回归（本地）：
      - `caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile`
      - `php_fastcgi` / `handle_errors` / `templates` / `encode` / `header` / `admin off` / `route` 逐项确认。
      - 检查 Caddy 2.11 的 release notes 是否有影响本配置的破坏性变更。
- [ ] 1.5 推送新镜像（需人类确认），记录 digest；旧镜像 `mmhk/php-docker:caddy-2.8.4-with-waf` 保留用于回滚。
- [ ] 1.6 prod 灰度换镜像：备份 compose → 改 image tag → `docker compose up -d caddy` → `docker ps`/`docker logs`/站点冒烟。失败则改回旧 tag 并 `docker compose up -d caddy`。
- [ ] 1.7 证书检查：确认现有证书仍正常提供；如触发 ACME 续期，检查 DNS challenge 是否成功（尤其更换 provider 后）。

### Phase 2 — 规则升级到 4.31.0

- [ ] 2.1 在 prod 克隆中拉取 tag：`git fetch origin --tags`，确认 `v4.31.0` 存在。
- [ ] 2.2 切版本：`git checkout v4.31.0`（工作树干净，无冲突）。
- [ ] 2.3 校验版本：`grep -m1 'OWASP CRS ver' crs-setup.conf.example` 应为 `4.31.0`；`git describe --tags` 应为 `v4.31.0`；`git status` 干净；`ls rules/*.conf | wc -l` 应为 27。
- [ ] 2.4 语法预检（只读，不重启）：`docker exec caddy caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile`。
- [ ] 2.5 切换为观察模式：把 prod Caddyfile 中 `(waf)` 片段内的 `SecRuleEngine On` 改为 `SecRuleEngine DetectionOnly`（`coraza.conf-recommended` 里的设置会被这里覆盖）。
- [ ] 2.6 重启：`docker restart caddy`，随后 `docker ps --filter name=caddy` 确认 Up，`docker logs caddy --since 5m | grep -i -E 'coraza|error|panic'` 确认没有规则编译失败（Coraza 规则编译失败会导致 Caddy 起不来，这是最关键的冒烟点）。
- [ ] 2.7 回归站点：抽查 3 个 `caddy/sites/*.caddyfile` 中站点返回 200/302，`curl -sI https://<site>/` 无 5xx。

### Phase 3 — 观察与切回拦截（建议 24–48h）

- [ ] 3.1 采集 DetectionOnly 期间命中：`docker logs caddy --since 24h | grep 'Coraza:'`，按规则 ID 聚合，与 0.4 的基线对比。
- [ ] 3.2 对新增高频命中逐条判断：确属攻击 → 保留；误报 → 用 `SecRuleUpdateTargetById` / `SecRuleRemoveById` 加例外（例外面写在 Caddyfile directives 或 `REQUEST-900-EXCLUSION-RULES-BEFORE-CRS.conf`，**不要**直接改 `rules/`，以免下次切 tag 冲突）。
- [ ] 3.3 确认无误报后，把 `SecRuleEngine` 改回 `On`，`docker restart caddy`，再次执行 2.6/2.7 冒烟。
- [ ] 3.4 用已知 payload 验证：
      ```sh
      # SQLi
      curl -s -o /dev/null -w '%{http_code}' 'https://<site>/?id=1%27%20OR%20%271%27=%271'   # 期望 403
      # GHSA-6jp8：XML 属性值 XSS
      curl -s -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/xml' \
        --data '<foo bar="javascript:alert(1)">x</foo>' https://<site>/                          # 期望 403
      ```
- [ ] 3.5 观察 XML 属性检查默认开启后的误报（4.31.0 不再有 900510 gate）；如业务有合法的 XML 属性内容，用例外规则处理，不要整体关闭。

### Phase 4 — 镜像仓库同步

- [ ] 4.1 本仓库 `git submodule update --remote` 之前先确认目标：`git -C coraza/coreruleset fetch --tags && git -C coraza/coreruleset checkout v4.31.0`（**不要**用 `--remote`，它会跟 main 走）。
- [ ] 4.2 更新 `AGENTS.md` 中引擎/CRS 版本描述（`caddy-2.8.4-with-waf`、`coraza-caddy@v2.0.0`、`4.9.0-dev nightly` 等），以及 `Dockerfile`、`docker-compose.yml`、`readme.md` 中的版本/tag。
- [ ] 4.3 提交：`git add coraza/coreruleset AGENTS.md Dockerfile docker-compose.yml readme.md` + commit（conventional commit，例：`build(coraza): 升级 Caddy 2.11.9 / coraza-caddy v2.6.2 / CRS v4.31.0`），推送分支 `caddy-2.8.4-with-waf`（需人类确认是否推送，分支名也可另开新分支）。
- [ ] 4.4 本地回归：`git submodule update --init --recursive`，`docker compose up -d php caddy`，`curl -sI http://localhost:8081/` + 恶意 payload + XML 属性 payload 验证。
      - 提醒：本地 checkout 是 CRLF，只用于构建测试，**不与 prod 文件互传**。

### Phase 5（可选）— 现网 WAF 配置清理

- [ ] 5.1 删除 900700 死配置（`dos_*` 变量无读取方）。
- [ ] 5.2 移除或改造 `load_owasp_crs`（当前用绝对路径 Include，load 进来的 4.25.0 实际未使用）。
- [ ] 5.3 加 audit log（`SecAuditEngine RelevantOnly` + `SecAuditLog ...`，注意容器内目录可写/轮替）。
- [ ] 5.4 999100 白名单 + 正则收窄（需业务确认放行清单）。
- [ ] 5.5 合并 `std_site` 的 `@bots` 与 WAF 层 UA 拦截，只留一处。
- [ ] 5.6 以上每步都单独重启 + 冒烟，不与其他变更混在一个窗口。

---

## 5. 验收标准

1. 新镜像 tag 正确，`caddy version` = 2.11.9，`caddy list-modules --versions` 中 `http.handlers.waf` = v2.6.2，且 DNS provider 模块为最终反馈确认的模块。
2. prod `coraza/coreruleset` 为 `v4.31.0`，`git status` 干净，`crs-setup.conf.example` 头部版本号一致。
3. `docker ps` 中 `caddy` 状态 `Up`，`docker logs` 无 Coraza 规则编译错误 / panic / 反复重启。
4. `SecRuleEngine` 回到 `On` 后，站点正常访问（抽查 ≥3 个站点 200/302），SQLi payload 返回 403，XML 属性 XSS payload 返回 403（验证 GHSA-6jp8）。
5. 升级后 24h 内新增误报（与非基线规则 ID 相关）为 0，或每条都有明确例外/放行说明。
6. 证书签发/续期正常，或至少现有证书在升级窗口内不受影响。
7. 镜像仓库分支的 submodule 指针 = prod 实际使用版本，`AGENTS.md`/`Dockerfile`/compose 描述已更新。
8. 备份文件、旧镜像 tag、回滚命令已记录在 §10「Review 记录」中。

---

## 6. 风险与回滚

| 风险 | 影响 | 缓解 | 回滚 |
|---|---|---|---|
| `mmhk/caddy-dnspodcn` 尚未适配 Caddy 2.11.9/libdns v1（外部 agent 处理中） | 若最终必须用它，镜像构建会失败 | 等待反馈；期间用官方 `caddy-dns/tencentcloud` 或移除插件完成其余验证 | 保留旧镜像，不切 tag |
| Caddy 2.8.4 → 2.11.9 行为变化 | 配置/路由/证书异常 | 本地 compose + `caddy validate` + prod 灰度；逐项回归 | 旧镜像 tag + `docker compose up -d caddy` |
| DNS provider 切换导致 ACME 失败 | 证书续期失败/站点不可用 | 先在 staging/临时域名验证；保留现有证书；检查 challenge 日志 | 切回旧镜像/旧 provider |
| 新规则与 coraza 3.8.1 行为差异 | 误拦业务 | 先 `DetectionOnly` 观察 24–48h | 改回 `On` 前不产生实际拦截 |
| 4.31 XML 属性检查默认开启 | XML 业务误报 | DetectionOnly 观察；按业务加例外 | `SecRuleEngine DetectionOnly` 或回退规则 tag |
| 4.31 破坏性变更（allowed_methods 格式） | 全站被 911100/920430 拦 | 整目录切 tag，使用新的 `crs-setup.conf.example`；验证 POST/GET | 回退到 d33dad8 |
| 规则加载失败 | Caddy 无法启动（WAF 编译期失败） | 先 `caddy validate`；重启后立即查日志 | `git checkout d33dad8...` + `docker restart caddy` |
| prod 文件被 Windows CRLF 覆盖 | 规则文件被污染、diff 混乱 | 只在服务器 checkout，禁止 upload 覆盖 | `git checkout -- .` 恢复 |
| 重启造成秒级中断 | 个别请求失败 | 低峰期执行；重启前记录 `docker ps` | 无需 |
| 镜像仓库 submodule 指针漂移 | 本地测试环境与 prod 不一致 | Phase 4 强制同步并写入 AGENTS.md | `git checkout` 回退 submodule |

**回滚命令（prod）**

```sh
# 1) 规则回滚
cd /home/mixmedia/tools/demo3-server/coraza/coreruleset
git checkout d33dad89052ecc531641b047efcaae339c254362
docker restart caddy

# 2) 镜像回滚（若已换 tag）
cd /home/mixmedia/tools/demo3-server
# 把 docker-compose.yml 的 caddy image 改回 mmhk/php-docker:caddy-2.8.4-with-waf
docker compose up -d caddy

# 3) Caddyfile 回滚
cp /home/mixmedia/tools/demo3-server/caddy/Caddyfile.bak-20261211 \
   /home/mixmedia/tools/demo3-server/caddy/Caddyfile
docker restart caddy
```

---

## 7. 待确认问题（阻塞执行）

1. **DNS provider 最终用哪个？** `mmhk/caddy-dnspodcn` 的 Caddy 2.11.9 适配已由另一个 agent 处理，等待反馈。期间先用官方 `caddy-dns/tencentcloud` 做验证；若反馈可用，再切回/保留 fork。
2. **是否仍需要 `caddy-dnspodcn`？** 若 prod 实际使用腾讯云 `tencentcloud`，官方模块可直接替代；若只是历史遗留，可从 Dockerfile 移除。请结合 Phase 0.6 的输出确认。
3. **新镜像 tag 与推送**：`mmhk/php-docker:caddy-2.11.9-with-waf` 是否可用？是否允许推送到 registry？
4. **升级窗口**：需要低峰期执行 `docker compose up -d caddy` 和后续 `docker restart caddy`，请指定时间。
5. **观察期时长**：24h 还是 48h？观察期内是否允许保留 `DetectionOnly`（期间等于 WAF 只记不拦）。
6. **Phase 4 是否允许推送到 `origin`（GitHub MMHK/php-docker）？** 还是只本地提交。
7. **是否采纳 §9 的配置改进**？建议至少做 P1 的 #1（删 900700 死配置）、#5（加 audit log），以及 #2 的 999100 白名单（需业务确认放行清单）。

---

## 8. 附录

### 8.1 现网 WAF 配置范例

- **[`docs/examples/prod-waf-block.caddyfile`](../examples/prod-waf-block.caddyfile)** — prod `Caddyfile` 第 89–142 行的 `(waf)` 片段，**逐字提取**（保留 tab 与 LF）。
  - 校验方式：`sed -n '89,142p' Caddyfile | md5sum` = `1f2abb053040b6cbfc94185f7db5e658`，与本地范例文件的 block 部分一致（54 行）。
  - 内容包含 `@external_clients` 匹配器、`load_owasp_crs`、三条 `Include`、`SecRuleEngine On`、900700（DoS 变量）、999100/999101 自定义规则。
  - 该文件用于对照与 review，**不是**建议配置；改进建议见 §9。

### 8.2 本次调研的关键证据

```text
# prod, 2026-12-11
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

> 该失败在 Caddy 2.11.9 / libdns v1 下仍然存在；适配工作已交给另一个 agent，本计划不重复实现，等待反馈。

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
- **DNS provider：** `mmhk/caddy-dnspodcn` 的 Caddy 2.11.9 适配由另一个 agent 处理，本计划等待反馈；期间不把它当作阻塞，先用官方 `caddy-dns/tencentcloud` 或移除插件完成其余验证。
- **缓存：** 后续构建统一使用 Docker volume `xcaddy-cache`，避免重复下载 Go module；第二次同卷构建约 11s。
- 已确认 `caddy validate`：4.25.2 / 4.31.0 均可在旧引擎上加载；4.31.0 + 旧引擎也做了运行时验证（SQLi/XML 属性均能拦），但本次仍按方案 B 升引擎。

（执行与验收结果在此继续追加；本计划是唯一事实来源）
