# prod Caddy + WAF 升級計劃（33.8 / demo3-server）

- 狀態：**已完成升級並切回 `SecRuleEngine On`（2026-12-13）；持續觀察**
- 建立日期：2026-12-12
- 目標主機：`prod` = `mixmedia@192.168.33.8:22`（sshx profile `prod`）
- 目標目錄：`$CADDY_DIR = /home/mixmedia/tools/demo3-server`
- 關聯：
  - `docs/plans/2026-12-12-waf-observability-and-ruleset-tuning.md`（repo 側日誌/調參設計）
  - `docs/plans/2026-12-12-prod-waf-logging-rollout.md`（prod 日誌零停機上線）
  - `docs/plans/2026-12-11-coraza-crs-upgrade.md`（A/B 分階段策略與版本矩陣）

---

## 1. 現狀（2026-12-12 實查）

| 項目 | 現值 | 證據 |
|---|---|---|
| Caddy | **2.8.4** | `docker exec caddy caddy version` |
| coraza-caddy | **v2.0.0**（coraza 3.3.2） | `caddy list-modules --versions` |
| DNS provider（image） | `dns.providers.tencentcloud v0.2.1` | 同上 |
| CRS | **4.9.0-dev / d33dad8**（`nightly`） | `git -C coraza/coreruleset describe --tags` |
| 站台 | 121 個 site 檔，全部走 `std_site` → `waf` | `grep -rl 'import std_site'` |
| 憑證 | 139 張；**最早到期 2027-01-07**（renewal window 已開） | `openssl x509 -enddate` |
| 憑證/資料目錄 | `caddy/data`、`caddy/config` 屬 `1000:1000` | `ls -ln` |
| 容器使用者 | `www-data` uid/gid 1000；新舊 image 一致 | `docker exec caddy id` |
| admin API | 開啟（`localhost:2019`），可 `caddy reload` | 已實測 |
| 設定版控 | **無 git**（只有 `coraza/coreruleset` 是 clone） | `git status` |
| 磁碟 | 85GB 可用（81% 已用） | `df -h /` |
| 現有日誌 | access 只留 5xx（`level ERROR`）；無 audit log | `docker logs` 24h 統計 |
| compose | Docker Compose 2.40.3；`docker compose config -q` 通過 | — |

### 1.1 目標版本

| 組件 | 現在 | 目標 |
|---|---|---|
| Caddy | 2.8.4 | **2.11.9** |
| coraza-caddy | v2.0.0 | **v2.6.2** |
| Coraza | 3.3.2 | **3.8.1** |
| CRS | 4.9.0-dev | **4.31.0** |
| DNS provider | tencentcloud v0.2.1 | **tencentcloud v0.4.3（image 移除 dnspodcn）**，見 §3.1 |
| 日誌 | 只有 5xx + docker 30MB | access + audit JSONL（另計劃） |

---

## 2. 已完成的預檢（在 prod 上用 throwaway container，不動現有服務）

| # | 測試 | 結果 |
|---|---|---|
| 1 | `docker pull mmhk/php-docker:caddy-2.11.9-with-waf` | 成功；**新 manifest digest `sha256:821ad75…`**（amd64 + arm64） |
| 2 | 新 image 模組 | `http.handlers.waf v2.6.2`、`dns.providers.tencentcloud v0.4.3`（**dnspodcn 已移除**） |
| 3 | 新 image + prod Caddyfile（原樣） | provider 錯誤已消失；只剩 `versions http/1.1` 的 provision 錯誤 |
| 4 | 修正 `oc.demo2`：`versions http/1.1` → `1.1` | `Valid configuration` |
| 5 | 舊引擎 2.8.4 + CRS 4.31.0 + prod 原設定 | `Valid configuration`（A 階段可行） |
| 6 | 新引擎 2.11.9 + CRS 4.31.0 + 修正後設定 | `Valid configuration`；另有 warning：`200003 unclosed quotes` |
| 7 | 憑證狀態 | 139 張；最早 2027-01-07；`caddy/data` 屬 1000:1000（新 image 可寫） |
| 8 | 新 image 於 prod 的模組實查 | `dns.providers.tencentcloud v0.4.3` + `http.handlers.waf v2.6.2` |

> 測試目錄 `/tmp/prodtest` 已清除；新 image 已存在 prod 的 Docker image cache。
> 舊 image digest（dnspodcn）：`sha256:a019873…`；新 image digest：`sha256:821ad75…`。

---

## 3. 升級前必須處理的三件事（皆已實證）

### 3.1 DNS provider（已解決：image 改回官方 tencentcloud）

- **已完成（2026-12-13）：** image 改用官方 `github.com/caddy-dns/tencentcloud@v0.4.3`，移除 `dnspodcn`；prod 設定完全不動。
  - 官方 plugin 要求 Caddy `v2.10.2` / `libdns v1.1.0`，與 2.11.9 相容（已 build + push 驗證）。
  - 新 manifest digest：`sha256:821ad75…`；舊 digest `sha256:a019873…` 保留作回滾。
  - 詳細計劃：`docs/plans/2026-12-12-caddy-tencentcloud-provider-switch.md`。
  - 因為 provider 與 prod 現行相同，**憑證續期窗口不再是阻塞**；image 切換後仍觀察 24h ACME 日誌。
- 已排除：把 prod 改成 `acme_dns dnspodcn`（避免在 renewal 窗口更換簽發路徑）。

> 原本剩下的阻塞只有兩個：`oc.demo2` 的 `versions http/1.1`（§3.2）與 `coraza.conf-recommended` 的 200003 引號（§3.3）。

### 3.2 `versions http/1.1` 在新引擎不合法（阻塞）

`caddy/sites/oc.demo2.mixmedia.com.caddyfile:41`

```caddyfile
transport http {
    versions http/1.1     # 2.11 只接受 1.1 / 2 / h2c / 3
}
```

改成：

```caddyfile
    versions 1.1
```

（2.8.4 也接受 `1.1`，可先改、先 reload，降低升級當天變數。）

### 3.3 `coraza.conf-recommended` 的 200003 少結尾引號（warning，建議修）

prod 檔案（md5 `d5f413dce85906e886f7b91483a7ae5b`）：

```text
"id:'200003',phase:2,t:none,log,deny,status:400, \
 msg:'Multipart request body failed strict validation."
```

3.8.1 會印 `unclosed quotes in action line`（validate 仍過，但屬規則解析異常）。修成：

```text
 msg:'Multipart request body failed strict validation.'"
```

只改這一行，**不要**整份換成 repo 版本（兩邊 `SecResponseBody*` 等設定不同，屬另一個變更）。

---

## 4. 執行順序（建議）

```
P0 前置/備份
 └→ P1 零行為變更修正 + 日誌上線（reload）
     └→ P2 A 階段：CRS 4.31.0（舊引擎，DetectionOnly → On）
         └→ P3 B 階段：Caddy 2.11.9 image（重建容器）
             └→ P4 驗收/觀察/收尾
```

> 先做 A 再 B 的理由：A 已在舊引擎上 `validate` 通過，且只改 bind mount 的規則；B 只引入「引擎」一個變數。日誌在 A 之前上線，才有觀察期資料。

---

## 5. 任務清單

### Phase 0 — 前置（只讀 + 備份）

- [ ] 0.1 備份設定：
      ```sh
      cd $CADDY_DIR
      tar czf /tmp/demo3-config-$(date +%Y%m%d).tgz caddy/Caddyfile caddy/sites coraza/coraza.conf-recommended docker-compose.yml
      sha256sum /tmp/demo3-config-*.tgz
      cp caddy/Caddyfile caddy/Caddyfile.bak-20261212
      cp coraza/coraza.conf-recommended coraza/coraza.conf-recommended.bak-20261212
      ```
- [ ] 0.2 記錄基線（WAF 命中、5xx、憑證到期）：
      ```sh
      docker logs caddy --since 24h 2>&1 | grep -c 'Coraza:'
      docker logs caddy --since 24h 2>&1 | grep -c 'handled request'
      docker image inspect mmhk/php-docker:caddy-2.8.4-with-waf -f '{{.Id}} {{.Created}}'
      ```
- [ ] 0.3 確認新 image 可用：`docker manifest inspect mmhk/php-docker:caddy-2.11.9-with-waf`（已驗證）。
- [ ] 0.4 確認承載：image 改回 tencentcloud（見 `2026-12-12-caddy-tencentcloud-provider-switch.md`）；prod 設定不動。
- [ ] 0.5 檢查 renewal 是否正在進行：`docker logs caddy --since 48h | grep -iE 'acme|renew|challenge'`；必要時先讓本輪續期完成。

### Phase 1 — 低風險修正 + 日誌（可先上，零停機）

- [ ] 1.1 修 §3.2 `versions 1.1`。
- [ ] 1.2 修 §3.3 的 200003 引號。
- [ ] 1.3 依 `2026-12-12-prod-waf-logging-rollout.md` 上 access/audit log、`X-Transaction-Id`、`SecRuleEngine {$WAF_RULE_ENGINE:On}`。
- [ ] 1.4 `docker exec caddy caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile`（舊引擎）。
- [ ] 1.5 `docker exec caddy caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile`。
- [ ] 1.6 冒煙：3 個站台 200/302；`coraza/logs/access.log`、`audit.jsonl` 有內容；`docker logs` 無規則編譯錯誤。
- [ ] 1.7 用新 image 對「修正後的 prod 設定」做 throwaway `validate`（重跑 §2 的方法），必須 `Valid configuration`。

### Phase 2 — A 階段：CRS 4.31.0（舊引擎）

- [ ] 2.1 `git -C coraza/coreruleset fetch origin --tags`；確認 `v4.31.0`。
- [ ] 2.2 `git -C coraza/coreruleset checkout v4.31.0`（detached HEAD 屬預期）。
- [ ] 2.3 驗證：`grep -m1 'OWASP CRS ver' coraza/coreruleset/crs-setup.conf.example` = 4.31.0；`ls coraza/coreruleset/rules/*.conf | wc -l` = 27。
- [ ] 2.4 `docker exec caddy caddy validate ...`（舊引擎 + 新規則）。
- [ ] 2.5 切觀察模式（零停機，利用 env 覆寫）：
      ```sh
      docker exec -e WAF_RULE_ENGINE=DetectionOnly caddy caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile
      ```
      確認 adapted config 內為 `SecRuleEngine DetectionOnly`（可 `caddy adapt | grep`）。
- [ ] 2.6 觀察 24h：audit 命中 Top 規則、與基線比較；對新增命中逐條判定（保留/例外）。
- [ ] 2.7 切回 `On`：
      ```sh
      docker exec caddy caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile
      ```
      （不帶 `-e` 即用預設 `On`。）
- [ ] 2.8 payload 回歸：SQLi、XSS、XML 屬性 XSS、LFI、RCE 均 403。
- [ ] 2.9 若出現規則級問題：`git -C coraza/coreruleset checkout d33dad8` + reload 回滾。

### Phase 3 — B 階段：Caddy 2.11.9 / coraza-caddy v2.6.2

- [ ] 3.1 改 repo `Dockerfile`：`--with github.com/caddy-dns/tencentcloud@v0.4.3`，移除 dnspodcn；本地 `docker build`；`caddy list-modules` 確認 **tencentcloud v0.4.3 + waf v2.6.2**。
- [ ] 3.2 `docker buildx build --platform linux/amd64,linux/arm64 --push -t mmhk/php-docker:caddy-2.11.9-with-waf .`；記錄新 digest。
- [ ] 3.3 `docker pull` 新 image 到 prod；再次用 prod 設定（原 `tencentcloud`、不改）做 throwaway `validate` → 必須 `Valid configuration`。
- [ ] 3.4 選低峰窗口，備份 compose：
      ```sh
      cp docker-compose.yml docker-compose.yml.bak-20261212
      sed -i 's|caddy-2.8.4-with-waf|caddy-2.11.9-with-waf|' docker-compose.yml
      ```
- [ ] 3.5 `docker compose up -d caddy`（重建容器，秒級中斷）。
- [ ] 3.6 冒煙：
      - `docker exec caddy caddy version` = `v2.11.9`
      - `caddy list-modules --versions | grep -E 'waf|dns.providers'`
      - `docker ps` caddy `Up`；`docker logs caddy --since 5m` 無 panic/規則編譯錯誤
      - 3 個站台（demo2 / goutal / cliq）HTTPS 200/302
      - `/test/php80/...`（若可用）PHP-FPM 正常
      - SQLi / XML 屬性 XSS 仍 403
      - `oc.demo2` 的 `reverse_proxy`（`versions 1.1`）正常
- [ ] 3.7 憑證檢查：現有 139 張憑證正常提供；`docker logs` 無 ACME challenge 錯誤；觀察 24h 內 renewal 是否成功。
- [ ] 3.8 若失敗：`cp docker-compose.yml.bak-20261212 docker-compose.yml && docker compose up -d caddy`。

### Phase 4 — 收尾

- [ ] 4.1 `SecRuleEngine` 保持 `On`；audit/access log 持續。
- [ ] 4.2 記錄最終版本、image digest、`caddy validate` 輸出、payload 結果。
- [ ] 4.3 舊 image `caddy-2.8.4-with-waf` 保留（回滾用），不刪。
- [ ] 4.4 把 prod 的 `Caddyfile` 片段與 compose 差異存回 repo `docs/examples/`（去敏）。
- [ ] 4.5 更新兩份計劃的執行記錄（本文件 §9）。

---

## 6. 驗收標準

1. `caddy version` = `v2.11.9`；`http.handlers.waf` = `v2.6.2`；DNS provider 至少含 prod 使用的 `tencentcloud`。
2. CRS `v4.31.0`，`rules/*.conf` = 27，`crs-setup.conf.example` 版本字串一致。
3. `docker ps` caddy `Up`；`docker logs` 無 panic、無規則編譯錯誤、無大量 5xx。
4. 抽查 ≥3 站台 200/302；PHP-FPM 站台正常；`forward_auth`/`/private/*` 正常。
5. SQLi / XSS / XML 屬性 / LFI / RCE payload 在 `On` 下 403。
6. 139 張憑證正常提供；升級後 24h 內無 ACME 失敗；最早到期那張的續期成功（或維持可續期狀態）。
7. access/audit log 持續寫入；`unique_id` 可關聯。
8. 回滾步驟已實測或至少文件化（image tag、Caddyfile 備份、CRS tag）。

---

## 7. 回滾

```sh
cd /home/mixmedia/tools/demo3-server

# 1) 引擎回滾
cp docker-compose.yml.bak-20261212 docker-compose.yml
docker compose up -d caddy

# 2) 規則回滾
git -C coraza/coreruleset checkout d33dad8
docker exec caddy caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile

# 3) 設定回滾
cp caddy/Caddyfile.bak-20261212 caddy/Caddyfile
cp coraza/coraza.conf-recommended.bak-20261212 coraza/coraza.conf-recommended
docker exec caddy caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile
```

- 引擎與規則可獨立回滾，互不依賴。
- 引擎回滾會重建容器；規則/設定回滾可用 reload（零停機），除非新引擎已無法啟動。

---

## 8. 風險

| 風險 | 影響 | 緩解 |
|---|---|---|
| DNS provider 切換 + 憑證續期窗口 | 139 張憑證續期失敗 | 採方案 A 保留 tencentcloud；不在窗口內切 provider；升級後 24h 盯 ACME log |
| CRS 4.31 規則變更 | 誤攔增加 | DetectionOnly 24h + audit 分析 + exclusions；payload 回歸 |
| 2.11 FastCGI/encoded-slash 行為變化 | PHP 站台異常 | `validate` + 3 站台 + `/test/php*` 冒煙；失敗即回滾 |
| `versions http/1.1` 未修 | 新引擎啟動失敗 | Phase 1 先修並用舊引擎 reload 驗證 |
| 容器重建造成短暫中斷 | 數秒 5xx/斷線 | 低峰窗口；`restart: always`；失敗立即回滾 |
| image 重建（加 tencentcloud） | digest 變更、需重新推送 | 更新記錄；prod pull 前先在本地驗證模組清單 |
| 日誌體積 | 磁碟壓力（81% 已用） | 另計劃的輪替/保留策略；先上日誌再觀察 |
| prod 設定無版控 | 誤改無法 diff | 每次變更前 tar 備份；片段存回 repo |

---

## 9. 待確認

1. **DNS provider 已定案**：image 用官方 `tencentcloud@v0.4.3`、移除 dnspodcn；prod Caddyfile 不動（見 `2026-12-12-caddy-tencentcloud-provider-switch.md`）。
2. 升級窗口：Phase 2（CRS）與 Phase 3（image）是否分開兩天？建議 A 觀察 24h 後再做 B。
3. DetectionOnly 觀察 24h 是否可接受（期間 WAF 只記不攔）？
4. 是否先做 `2026-12-12-prod-waf-logging-rollout.md`（零停機）再開始 A？
5. 憑證續期：是否先確認 `mm-chat-meta` 等最早到期憑證已完成本輪續期，再做 B？
6. 是否接受 `{args.0}` → `{args[0]}` 的 deprecation 清理（非阻塞，可另開）？

---

## 10. 執行記錄

- 2026-12-12：完成 prod 預檢（pull 新 image、三組 validate 測試、憑證盤點）；未變更 prod 設定。測試檔案已清除（`/tmp/prodtest`）。
- 2026-12-13：Phase 1（日誌 + 低風險修正）完成：
  - source 修改 + 備份：`Caddyfile.bak-20261213`、`oc.demo2...bak-20261213`、`coraza.conf-recommended.bak-20261213`。
  - `versions 1.1`、200003 引號、access/audit log、`X-Transaction-Id` 全部上線。
  - `caddy validate` → `Valid configuration`；`caddy reload` 成功，容器未重建。
  - 外部 SQLi → 403，`audit.jsonl` 有 JSONL（含 `messages[]`），access log 可用 `X-Transaction-Id` 對上。
  - 詳細記錄見 `2026-12-12-prod-waf-logging-rollout.md` §9。
  - 待辦：logrotate（需 root）、Phase 2（CRS 4.31.0）、Phase 3（image 2.11.9）。
- 2026-12-13：Phase 2 + 3 合併窗口完成（CRS 4.31.0 + Caddy 2.11.9）：
  - 備份：`docker-compose.yml.bak-20261213`；CRS 原 commit `d33dad8`（nightly）。
  - `git fetch --tags` → `checkout v4.31.0`（`af4996c05`，detached HEAD，`rules/*.conf` = 27）。
  - compose image：`caddy-2.8.4-with-waf` → `caddy-2.11.9-with-waf`；`docker compose up -d caddy` 重建。
  - 實查：`caddy version` = 2.11.9、`http.handlers.waf v2.6.2`、`dns.providers.tencentcloud v0.4.3`；容器 `restarts=0`。
  - 新 image + prod 原設定 + CRS 4.31.0 的 throwaway `validate` → `Valid configuration`。
  - 冒煙（外部請求）：
    - 瀏覽器 UA：`demo2` root 404、`cliq` 502、`goutal` 500（後兩者為既有應用錯誤）。
    - 瀏覽器 UA + SQLi → 403（942100 + 949110），日誌 `ver "OWASP_CRS/4.31.0"`。
    - `curl` UA 仍被 999100 攔（預期，既有自訂規則）。
    - `audit.jsonl` 持續寫入，access log 可關聯。
  - 觀察模式：`docker exec -e WAF_RULE_ENGINE=DetectionOnly caddy caddy reload` → admin config 顯示 `SecRuleEngine DetectionOnly`；SQLi 不再 403（404），audit 仍記錄 999100/942100。
  - **注意**：`DetectionOnly` 只存在於 reload 後的執行中 config；容器若重啟會回到預設 `On`（安全側）。
  - 待辦：觀察 24h → 切回 `On`（`docker exec caddy caddy reload ...`，不帶 `-e`）；之後憑證續期與 traffic 再觀察。
- 2026-12-13：切回攔截模式（`On`）：
  - 觀察窗（約 26 分鐘、75 筆 audit）分析：
    - 規則命中：949110=39、930130=37、999100=36、930110=9、920440=8、930100=3、942100=2。
    - 樣本都是 `/web.config`、ASP.NET 路徑穿越、SQLi、`curl`/bot UA，**未見明顯誤報**。
  - `docker exec caddy caddy reload ...`（不帶 `-e`）→ admin config `SecRuleEngine On`；容器 `Up`（未重建）。
  - 冒煙：瀏覽器 UA 的 `GET /` → 404（正常），SQLi → 403，LFI → 403；`WAF rule violation detected` 與 audit 持續寫入。
  - 目前狀態：Caddy 2.11.9 + CRS 4.31.0 + `On` + access/audit log + logrotate。
- 2026-12-13：`999100` 調整（**封鎖搜尋引擎爬蟲**，非放行）：
  - 資料：445 筆 audit（約 50 分鐘），999100 命中 139 筆，其中 121 筆是搜尋引擎/預覽抓取器（meta-webindexer 107、Baiduspider 14）。
  - 決策：依需求**封鎖** search engine crawler，而不是放行（原本曾短暫加入 `999099` 白名單，已移除）。
  - 變更（prod `Caddyfile`，備份 `Caddyfile.bak-20261213-fp`、`Caddyfile.bak-20261213-crawler`）：
    - 移除 `999099` 白名單。
    - 收窄並擴充 `999100` 正則：`(?i)(bot|crawl|spider|slurp|headless|curl/|wget/|python[-a-z]*/|java/[0-9]|meta-webindexer|meta-externalagent|facebookexternalhit|epochal-search)`
    - `bot`/`spider` 已覆蓋 Googlebot、bingbot、YandexBot、DuckDuckBot、Baiduspider、Bytespider、GPTBot 等；額外列出不含 `bot`/`spider` 的 meta 與 epochal。
  - 驗證（外部請求）：
    - meta-webindexer / facebookexternalhit / Baiduspider / Googlebot / bingbot → **403**
    - 一般瀏覽器 UA → 404（不受影響）
    - `curl/8.13` → 403
    - `caddy validate` → `Valid configuration`；`SecRuleEngine On`；容器未重建。
  - 影響：搜尋引擎將無法索引這些站台（刻意為之）。`@bots`（`*bot*`）仍會在 Caddy 層先擋 `bot` 類 UA，與 WAF 結果一致。
  - 930130 / 920440 在此窗口全部是 `.env`、`web.config`、備份檔掃描，屬真實攻擊，**不加例外**。
- 2026-12-13：移除結尾的 `* { root * /var/www; import std_site }` catch-all：
  - 原因：未知 Host 會落到此 block，以 `file_server` 直接服務 `/var/www`（可能讀到其他站台檔案），且 `*` 會觸發無效的 ACME 憑證申請（`subject '*' does not qualify...`，每 60 秒重試）。
  - 曾嘗試 `* { respond 404 }`，但 `*` 被視為內部名稱而需要 local CA（`/data/caddy/pki/.../root.crt` 權限不足），`validate` / `reload` 失敗；已還原並改為**直接移除 block**。
  - 現況：
    - 未知 Host 的 HTTP → 308 導向 HTTPS；HTTPS 因無對應 SNI 憑證而 handshake 失敗（不會再服務 `/var/www`）。
    - 已知站台不受影響（`demo2` 一般瀏覽器 UA → 404）。
    - `identifier "*"` 的憑證重試已停止（reload 後 60 秒內 0 次）。
  - 備份：`Caddyfile.bak-20261213-default404`。
