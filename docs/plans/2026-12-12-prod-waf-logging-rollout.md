# prod WAF 日誌上線計劃（demo3-server，零停機）

- 狀態：**已上線（2026-12-13）：access/audit log 與 versions/引號修正已套用；logrotate 待 root**
- 建立日期：2026-12-12
- 目標主機：`prod` = `mixmedia@192.168.33.8:22`（sshx profile `prod`）
- 目標目錄：`$CADDY_DIR = /home/mixmedia/tools/demo3-server`
- 關聯：`docs/plans/2026-12-12-waf-observability-and-ruleset-tuning.md`（repo 側設計）、`docs/plans/2026-12-11-coraza-crs-upgrade.md`（引擎/CRS 升級）

---

## 1. 實查現狀（2026-12-12）

| 項目 | 現值 | 證據 |
|---|---|---|
| Caddy | **2.8.4**（image `mmhk/php-docker:caddy-2.8.4-with-waf`，10 個月前建置） | `docker exec caddy caddy version` |
| coraza-caddy | **v2.0.0**（coraza 3.3.2） | `caddy list-modules --versions` |
| CRS | **4.9.0-dev / d33dad8**（`nightly` tag），25 個 `rules/*.conf` | `git -C coraza/coreruleset describe --tags` |
| 站台數 | 121 個 site 檔；全部 `import std_site`（std_site 內 `import waf`） | `grep -rl 'import std_site' caddy/sites | wc -l` |
| 設定版控 | **不是 git repo**；`coraza/coreruleset` 是獨立 clone（非 submodule、非 shallow） | `git status` → not a repository |
| admin API | **開啟**（`localhost:2019`），可 `caddy reload`，不需重啟 | `wget http://127.0.0.1:2019/config/apps/http/servers` 有回應 |
| 容器使用者 | `www-data` uid/gid 1000；`/var/log` 唯讀；`/etc/coraza`、`/var/www`、`/data` 可寫 | `docker exec caddy sh -c 'id; test -w ...'` |
| bind mounts | `./caddy/{data,config,Caddyfile,sites}`、`./coraza`、`/var/www` | `docker inspect caddy -f '{{json .Mounts}}'` |
| docker 日誌 | `json-file`，`max-size=10m`、`max-file=3`（30MB 上限） | `docker inspect caddy` |
| 磁碟 | 85GB 可用（81% 已用） | `df -h /` |
| 現有 access log | **只有 5xx**（`level ERROR` 把 INFO 全濾掉）：24h 9,318 筆 `handled request` | `docker logs caddy --since 24h | grep -c 'handled request'` |
| 現有 WAF 日誌 | 24h 10,877 行 Coraza、7,664 次 Access denied | `docker logs` grep |
| 現有 audit log | 無（`SecAuditLog` 未設） | `coraza.conf-recommended` |

### 1.1 24h 規則命中基準（Top 15）

```text
4741  id 999100  Generic Bot Detected              (含 facebookexternalhit / meta-webindexer)
2923  id 949110  Inbound Anomaly Score Exceeded
2482  id 930130  Restricted File Access Attempt
 333  id 933150  PHP Injection: High-Risk PHP Function Name
 176  id 920440  URL file extension is restricted by policy
  39  id 934130  JavaScript Prototype Pollution
  27  id 942550 / 934100 / 932235
  24  id 942151 / 932260 / 932130
  17  id 920500
   3  id 941390 / 933210
```

> 這組數字就是 Phase 4 調參的起點：`999100` 的 UA 誤攔、`930130` 的檔案路徑誤報，都必須用新的 audit log 逐筆確認，而不是直接放寬。

### 1.2 與 repo 分支的版本差異（會影響設定寫法）

| 項目 | prod（2.8.4 / coraza 3.3.2） | repo（2.11.9 / coraza 3.8.1） | 影響 |
|---|---|---|---|
| `SecAuditLogParts` 的 `K` | **必須有 `K`** 才有 `messages[]`（實測 `ABFHZ` 沒有命中規則） | `K` 可加、無害 | prod 用 `ABKFHZ` |
| `unix_timestamp` | 奈秒（`1797086321448664042`） | 奈秒 | triage 一律 `/1e9` |
| `request.args` | 空物件 | 待驗證 | 用 `uri` + `messages[].data.data` 歸因 |
| `{$ENV:default}` 在 `directives` 內 | 可用（adapt 實測） | 可用 | 兩邊共用 |
| `roll_local_time` | 支援（adapt 實測） | 支援 | 兩邊共用 |
| global `log` + `output discard` | 支援（實測兩個站台寫入同一檔） | 支援 | 多站台唯一安全寫法 |

---

## 2. 決策：prod 用「現有 bind mount + reload」，不改 compose

- 日誌目錄：`$CADDY_DIR/coraza/logs/` → 容器 `/etc/coraza/logs/`。
  - 原因：`./coraza` 已經 bind mount；主機目錄屬於 `mixmedia`（uid 1000），容器 `www-data` 也是 1000 → 可寫。**不需要新增 volume、不需要重建容器、不需要停機**。
  - 對照：repo 本地用 `./logs:/var/log/waf`；prod 的設定片段會用 `/etc/coraza/logs`。兩者只有路徑不同，其餘指令一致。
- 套用方式：`docker exec caddy caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile`（已實測 exit 0、`config is unchanged`）。
- 日誌輪替：access log 由 Caddy 內建 `roll_*`；audit log 由 host `logrotate` + `copytruncate`（不重啟）。

> 先上日誌，再談 2.11.9 鏡像升級。日誌設定在 2.8.4 與 2.11.9 都相容，升級時不必重做。

---

## 3. 變更內容（僅 `caddy/Caddyfile` + 主機目錄 + logrotate）

### 3.1 全域：單一 access log（121 站共用）

```caddyfile
{
	order coraza_waf first
	acme_dns tencentcloud {
		secret_id {env.TENCENTCLOUD_SECRET_ID}
		secret_key {env.TENCENTCLOUD_SECRET_KEY}
	}
	servers {
		protocols h1 h2
	}

	# 新增：所有站台的 access log 集中一個 writer，避免 121 個 writer 同時輪替
	log access {
		output file /etc/coraza/logs/access.log {
			roll_size 50MiB
			roll_keep 10
			roll_keep_for 168h
			roll_local_time
		}
		format json
		include http.log.access
	}
}
```

### 3.2 `(log_file)`：站台只啟用 access logging，不再各自寫檔

```caddyfile
(log_file) {
	log {
		output discard
	}
}
```

> 原本是 `level ERROR` + `output stdout`，等於只留 5xx。改後所有回應都進 `/etc/coraza/logs/access.log`。

### 3.3 `(waf)`：加 audit log，引擎改環境變數可切

只新增／替換這幾行（其餘 999100/999101、900700 本輪不動）：

```caddyfile
		coraza_waf @external_clients {
			load_owasp_crs

			directives `
			Include /etc/coraza/coraza.conf-recommended
			Include /etc/coraza/coreruleset/crs-setup.conf.example
			Include /etc/coraza/coreruleset/rules/*.conf

			# --- audit log（新增）---
			SecAuditEngine RelevantOnly
			SecAuditLogRelevantStatus "^(?:(5|4)(0|1)[0-9])$"
			SecAuditLog /etc/coraza/logs/audit.jsonl
			SecAuditLogType Serial
			SecAuditLogFormat JSON
			SecAuditLogParts ABKFHZ

			# --- 取代原本寫死的 SecRuleEngine On ---
			SecRuleEngine {$WAF_RULE_ENGINE:On}
			`
		}
```

- `ABKFHZ`：`K` 是 prod 舊版 Coraza 取得 `messages[]` 的必要條件（實測）；`C/E/J` 不記 body/上傳。
- `RelevantOnly`：只記有命中規則的交易（含 DetectionOnly 的命中），不會把所有請求寫進 audit。
- **注意**：audit 路徑的父目錄必須先存在，否則 `caddy reload` 會在 Provision 階段失敗（已用 `caddy validate` 重現：`open ...: no such file or directory`）。所以先做 §3.5。

### 3.4 `(production_error_hader)`：WAF 403 也能關聯交易

```caddyfile
(production_error_hader) {
	handle_errors {
		header X-Transaction-Id {http.transaction_id}
		root * /var/www/default
		rewrite * /errors.html
		file_server
		templates
	}
}
```

> 只有錯誤頁會帶這個標頭；正常回應暫時不加（避免不必要的資訊揭露）。之後若要做全量關聯，再在 `std_site` 加 `header X-Transaction-Id ...`。

### 3.5 主機：目錄與輪替

```sh
mkdir -p /home/mixmedia/tools/demo3-server/coraza/logs
chmod 700 /home/mixmedia/tools/demo3-server/coraza/logs
# 容器內 www-data = uid 1000 = mixmedia，無需 chown；若 uid 不同才需要 chown 1000:1000
```

`/etc/logrotate.d/waf`（需 root；每日或 100MB、保留 7 份、copytruncate）：

```text
/home/mixmedia/tools/demo3-server/coraza/logs/audit.jsonl {
    daily
    size 100M
    rotate 7
    missingok
    notifempty
    copytruncate
    compress
    delaycompress
}
```

> access log 由 Caddy 自己輪替（`access-<timestamp>.log.gz`），不要放進 logrotate。

---

## 4. 執行步驟（每一步都可單獨回滾）

### Phase P0 — 前置（只讀 + 建目錄）

- [ ] P0.1 備份：`cp caddy/Caddyfile caddy/Caddyfile.bak-20261212`，記錄 `md5sum`。
- [ ] P0.2 確認 `coraza/coreruleset` 乾淨（`git status --porcelain` 空）。
- [ ] P0.3 `mkdir -p coraza/logs && chmod 700 coraza/logs`。
- [ ] P0.4 記錄基線（已於 §1.1）：`docker logs caddy --since 24h | grep -c 'Coraza:'`、`grep -c 'handled request'`。

### Phase P1 — 改檔與預檢

- [ ] P1.1 套用 §3.1–§3.4 的 Caddyfile 變更。
- [ ] P1.2 `docker exec caddy caddy fmt --overwrite /etc/caddy/Caddyfile`（可選，會改檔案）。
- [ ] P1.3 `docker exec caddy caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile`；必須看到 `Valid configuration`，且沒有 audit 開檔錯誤。
- [ ] P1.4 `docker exec caddy caddy adapt --config /etc/caddy/Caddyfile --adapter caddyfile > /tmp/adapted.json`，用 node 檢查：
       - `logging.logs.access.include` = `["http.log.access"]`
       - 每個站台的 logger writer 是 `discard`
       - `waf.directives` 含 `SecAuditLog /etc/coraza/logs/audit.jsonl` 與 `SecAuditLogParts ABKFHZ`

### Phase P2 — 上線（零停機）

- [ ] P2.1 `docker exec caddy caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile`（exit 0）。
- [ ] P2.2 `docker logs caddy --since 2m | grep -iE 'error|panic'` 無新錯誤（既有 5xx access 日誌不算）。
- [ ] P2.3 確認目錄出現 `access.log`（幾秒內就會有流量）。

### Phase P3 — 驗證

- [ ] P3.1 本機發測試請求（不經過 WAF matcher 的內網來源會 bypass WAF；要測 audit 需從外部或關掉 `@external_clients` 限制？**注意**：`@external_clients` 會排除 192.168/10/172.16，所以從伺服器本機 curl localhost 不會過 WAF。驗證 audit 用 prod 的真實外部流量即可；或臨時把 matcher 改成 `remote_ip 127.0.0.1` 測試，測完還原）。
- [ ] P3.2 檢查 `audit.jsonl`：`wc -l`、第一行用 node 解析，確認有 `transaction.id`、`messages[].data.id`、`is_interrupted`。
- [ ] P3.3 檢查 `access.log`：一行一 JSON，含 `status`、`request.uri`、`request.headers`、`tls.server_name`。
- [ ] P3.4 關聯性：從 `audit.jsonl` 取一個 `transaction.id`，在 WAF 403 的 access 行找 `resp_headers.X-Transaction-Id`（錯誤頁請求才會有）。
- [ ] P3.5 站台回歸：抽查 3 個站（含 demo2、goutal、cliq）回應正常；`docker ps` caddy Up。
- [ ] P3.6 觀察 1h：audit 檔案成長速率（bytes/h）→ 推算 7 天大小；若過大，先降 `RelevantOnly` 的範圍（見 §6）。

### Phase P4 — 收尾

- [ ] P4.1 安裝 logrotate 設定（需 root / sudo）。
- [ ] P4.2 更新 `docs/examples/`：把 prod 實際片段存成 `docs/examples/prod-waf-logging.caddyfile`（不含密鑰）。
- [ ] P4.3 把「prod 現況 = 2.8.4 + 日誌已上線」寫回 `2026-12-11` 計劃的執行記錄。
- [ ] P4.4 下一步才排 2.11.9 鏡像升級（需先推送 image；見 §7）。

---

## 5. 驗收標準

1. `/etc/coraza/logs/access.log` 持續成長，非 5xx 請求也有紀錄；輪替檔會出現。
2. `/etc/coraza/logs/audit.jsonl` 一行一 JSON，`messages[]` 非空，含 `data.id`（規則 ID）。
3. `caddy reload` 後 121 站無 5xx 突增、無 TLS 錯誤、無 WAF 編譯錯誤。
4. `docker logs` 不再出現「audit log 開檔失敗」；Caddy 進程未重啟（`docker ps` 的 Up 時間不變）。
5. 磁碟增量可控：audit ≤ 100MB/日（先用 1h 實測外推），總保留 ≤ 7 日。
6. 不存在任何 `www-data` 無法寫入的情形（`ls -ln coraza/logs` 權限正確）。

---

## 6. 風險與回滾

| 風險 | 影響 | 緩解 | 回滾 |
|---|---|---|---|
| audit 目錄不存在/不可寫 | **reload 失敗，設定維持舊版**（不會停機，但日誌沒上） | P0.3 先建目錄；P1.3 先 validate | 修正目錄後重試 |
| audit 體積過大（掃描器 + 930130/999100） | 磁碟壓力（目前 81% 已用） | RelevantOnly + 7 日 + 100MB 輪替；必要時對高頻規則 `ctl:auditEngine=Off` | 暫時 `SecAuditEngine Off` + reload |
| audit 含 OAuth Cookie / Authorization | 敏感資訊落盤 | `ABKFHZ` 不含 body；目錄 0700；7 日；triage 報告遮罩敏感標頭 | 改用 `AKFHZ`（不含 B）或清空檔案 |
| 121 站共用 access writer | 輪替競態 | 用 global `include` + per-site `discard`（已實測） | 改回 stdout |
| `level ERROR` 的舊行為被誤解 | 以為有完整 access log | 驗收看非 5xx 是否出現 | 不適用 |
| reload 期間設定錯誤 | 短暫 5xx/路由異常 | validate + adapt 檢查；一次只改日誌 | `cp Caddyfile.bak-20261212 Caddyfile` + reload |
| prod 設定無版控 | 誤改無法 diff | 先備份；套用後把片段存進 repo `docs/examples` | 用備份還原 |

**回滾命令**

```sh
cd /home/mixmedia/tools/demo3-server
cp caddy/Caddyfile.bak-20261212 caddy/Caddyfile
docker exec caddy caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile
# 可選：清掉日誌
rm -rf coraza/logs
```

---

## 7. 與 2.11.9 / CRS 4.31.0 升級的關係

- 本次只改日誌與 `SecRuleEngine` 的寫法，**不動 image、不動 CRS**；在 2.8.4 上已用 `caddy adapt` / 隔離實例驗證。
- 之後升級 image 時：
  - `docker-compose.yml` 的 `mmhk/php-docker:caddy-2.8.4-with-waf` → `caddy-2.11.9-with-waf`（需先推送鏡像；目前 prod 只有 2.8.4）。
  - 新 image 需要 `docker compose up -d caddy`（重建容器，秒級中斷）；日誌設定不用重做。
  - `SecAuditLogParts ABKFHZ` 對 3.8.1 仍有效。
- CRS 4.31.0 升級（A 階段）可獨立於日誌：切 tag 後 `docker restart caddy`，日誌照常。

---

## 8. 待確認

1. 是否同意用 `$CADDY_DIR/coraza/logs`（不改 compose、零停機）而不是新 mount？
2. audit 保留 7 天 / 100MB 輪替是否足夠？（prod 磁碟 85GB 可用）
3. audit 的請求標頭含 OAuth Cookie；是否接受 7 天後自動清掉，或要改成不含 `B`？
4. 套用時間窗口（reload 本身零停機，但仍有設定變更風險），建議低峰期。
5. prod 是否要同時把 `caddy/Caddyfile` 納入版控（例如複製到本 repo 的 `docs/examples/prod-caddyfile/`）？目前完全沒有 git。

---

## 9. 執行記錄

### 2026-12-13 上線（完成）

- 備份（prod）：`caddy/Caddyfile.bak-20261213`、`caddy/sites/oc.demo2.mixmedia.com.caddyfile.bak-20261213`、`coraza/coraza.conf-recommended.bak-20261213`。
- 建立 `/home/mixmedia/tools/demo3-server/coraza/logs`（700）。
- Caddyfile 變更：
  - global 新增 `log access`：`/etc/coraza/logs/access.log`、50MiB×10、168h、`format json`、`include http.log.access`。
  - `(log_file)`：`level ERROR` + `stdout` → `output discard`。
  - `(waf)`：新增 `SecAuditEngine RelevantOnly`、`SecAuditLogRelevantStatus`、`SecAuditLog /etc/coraza/logs/audit.jsonl`、`Serial`、`JSON`、`ABKFHZ`；`SecRuleEngine` 改為 `{$WAF_RULE_ENGINE:On}`。
  - `(production_error_hader)`：新增 `header X-Transaction-Id {http.transaction_id}`。
- 一併修正升級阻塞：
  - `caddy/sites/oc.demo2.mixmedia.com.caddyfile`：`versions http/1.1` → `versions 1.1`。
  - `coraza/coraza.conf-recommended`：200003 補結尾引號。
- `caddy validate` → `Valid configuration`。
- `caddy reload` → 成功；`docker ps` 顯示 caddy `Up 33 hours`（未重建）。
- 驗證：
  - `access.log` 持續成長（含 200/403，96+ 筆 200）。
  - 從外部發 SQLi → 403，回應帶 `X-Transaction-Id: SWdFwyFiSOGLgZBO`；access log 同 tx id 可對上。
  - `audit.jsonl` 產生 JSONL，含 `transaction.id`、`messages[].data.id`；`chmod 600` 收緊權限。
  - `docker logs` 無 audit 寫入錯誤、無 WAF 編譯錯誤。
- 待辦：
  - ~~`logrotate`：prod 無免密 sudo，尚未安裝 `/etc/logrotate.d/waf`（需 root）~~ → **2026-12-13 已安裝**：`daily` + `size 100M`、保留 7 份、`copytruncate`、`compress`/`delaycompress`；設定由 `sudo /home/mixmedia/temp/setup-logrotate.sh` 寫入並已核對。
  - 觀察到 `tls.obtain` 對 identifier `*` 重試（`subject '*' does not qualify for a public certificate`）；疑為既有 `* { import std_site }` 的行為，與本次變更無關，待另案確認。
