# WAF 可觀測性 + 規則集優化計劃（日誌管道 → 增量分析 → 調參）

- 狀態：**方向與關鍵決策已確認（2026-12-12），尚未變更任何檔案；待「開始執行」指示**
- 建立日期：2026-12-12
- 分支：`caddy-2.11.9-with-waf`
- 引擎：Caddy 2.11.9 / `coraza-caddy v2.6.2` / Coraza 3.8.1 / CRS 4.31.0
- 目標讀者：人類維護者 + 後續執行/分析用的 AI agent
- 關聯：`docs/plans/2026-12-11-coraza-crs-upgrade.md`（引擎/規則升級，已完成本地驗證）、`docs/examples/prod-waf-block.caddyfile`（prod 現況對照）

---

## 1. 背景與現狀（2026-12-12 實查）

### 1.1 已驗證的事實（不是推測）

| # | 事實 | 證據 |
|---|---|---|
| 1 | **目前 access log 只輸出 5xx，正常請求全部丟棄** | `(log_file)` 設 `level ERROR`；access entry 正常是 `INFO`、5xx 才升為 `ERROR`。prod 實測 24h 內只有 9318 筆 `handled request`，且全部是 5xx；本地 0 筆 |
| 2 | Coraza 的規則命中只進 docker stdout/stderr | `logger:"http.handlers.waf"` 的 error/warn 行，例如 `[...][id "942100"][msg "SQL Injection ..."][unique_id "AKQ..."]`；容器日誌 `json-file` 只留 10m×5 |
| 3 | **沒有 audit log** | `coraza/coraza.conf-recommended` 有 `SecAuditEngine RelevantOnly` 與 `SecAuditLogParts`，但沒設 `SecAuditLog` 路徑；Coraza 的 serial writer 在 `Target == ""` 時直接 no-op |
| 4 | v2.6.2 的 `WAF rule violation detected` **沒有 `rule_id`/`action` 欄位** | 實測該行只有 `hostname/uri/client_ip/unique_id`；`rule_id`/`action` 是 main 分支後來才加的（v2.6.2 `coraza.go` 的 `logViolation` 只帶 4 個欄位）。**所以規則 ID 只能從「Coraza 命中訊息字串」或 audit log JSON 取得** |
| 5 | 交易 ID 可用來關聯三種日誌 | v2.6.2 有 `repl.Set("http.transaction_id", id)`；audit log 的 `transaction.id` 與命中訊息裡的 `[unique_id "..."]` 同值；Caddyfile 可在回應標頭帶 `{http.transaction_id}`，再從 access log 的 `resp_headers` 反查 |
| 6 | 容器內 `/var/log` 對 `www-data` 唯讀 | `docker exec caddy-server ...`：`readonly /var/log`；`/data/caddy` 可寫，但那是 Caddy 私有資料目錄。prod 的 `/etc/coraza`（bind mount）對 uid 1000 可寫，因此 prod 可直接用 `/etc/coraza/logs`，**不必改 compose/重啟容器** |
| 7 | 環境變數替換在 `directives` heredoc 內有效 | `caddy adapt` 實測 `SecRuleEngine {$WAF_RULE_ENGINE:On}` → `"SecRuleEngine DetectionOnly"`。可用環境變數在「不改檔案」的情況下切 `DetectionOnly` |
| 8 | audit log 的 JSON 是 JSON Lines | Coraza 3.8.1 `serial_writer.go` 用 `log.Println(formatted)`，一行一個 JSON；`formats_json.go` 直接 `json.Marshal(al)` |
| 9 | audit JSON 的結構固定、可程式解析 | `transaction.{timestamp,unix_timestamp,id,client_ip,request.{method,uri,headers,args,body},response.{status,headers},is_interrupted,highest_severity}`、`messages[].data.{id,msg,data,severity,tags,file,line}`（Coraza 3.8.1 `internal/auditlog/auditlog.go`） |
| 9a | **`unix_timestamp` 是奈秒**，不是秒 | prod 實測 `1797086321448664042`；Coraza concurrent writer 也是 `time.Unix(0, ts)`。triage 需 `/1e9` |
| 9b | **舊版 Coraza（prod 3.3.2）必須在 `SecAuditLogParts` 加 `K` 才會有 `messages[]`** | prod 實測：`ABFHZ` → JSON 沒有 `messages`；`ABKFHZ` → 有完整命中規則。故本計劃統一用 `ABKFHZ`（對 3.8.1 無害） |
| 9c | 舊版 3.3.2 的 `request.args` 是空的 | 實測 query `?id=...` 仍輸出 `"args":{}`；FP 分析要用 `uri` + `messages[].data.data`（含 `Matched Data ... within ARGS:id`） |
| 10 | audit log 沒有內建輪替 | Coraza serial writer 只做 `O_APPEND`；輪替必須靠外部（host logrotate `copytruncate`，或改寫到 `/dev/stdout` 交給 docker） |
| 11 | `SecAuditLogParts` 目前是 `ABIJDEFHZ` | 含 `B`（所有請求標頭，含 Cookie/Authorization）、`E`（回應 body）、`J`（上傳檔名），對「AI 增量分析」來說體積與 PII 風險都偏高 |

### 1.2 為什麼要「先日誌、後調規則」

1. 目前沒有任何可信的命中/誤報數據；在這個狀態下改規則只能靠猜。
2. `RelevantOnly` audit log 會把「有命中但沒攔」的交易也記下來（`DetectionOnly` 也適用），這是做 FP 分析的唯一完整來源。
3. access log 提供分母（總請求、狀態碼、UA、路徑），沒有分母就無法區分「這條規則誤報很多」與「這個站本來就沒流量」。
4. 有了穩定的 `unique_id`，才能把 access ↔ audit 對起來，讓 agent 的每一步結論都能回指原始交易。

---

## 2. 目標與非目標

### 目標

1. **日誌管道**：access log（JSON，含輪替）與 Coraza audit log（JSONL）落到宿主持久目錄，容器重啟不丟；保留 docker 日誌作為人工即時觀察。
2. **可關聯**：403/攔截交易能用 `unique_id` 在 access log、audit log 之間對上。
3. **可增量**：提供一個零依賴 Node 工具 + 狀態檔，agent 每次只處理「上次之後的新資料」，輸出固定格式的 triage 報告。
4. **可調整**：把規則調整集中到 `coraza/exclusions/*.conf` 與本地 `coraza/crs-setup.conf`，**不動 submodule**；每次調整都有 plan/報告/回滾依據。
5. **不降低防護**：任何放行/例外都必須先 DetectionOnly 演練 + payload 回歸，才切回 `On`。

### 非目標

- 不升級引擎/CRS（已完成）。
- 不改業務路由、TLS、DNS。
- 不引入 ELK/Loki 等外部堆疊（先以檔案 + 腳本滿足需求；格式保持可日後接 SIEM）。
- 不在本次直接改 prod 的 999100/999101（prod Caddyfile 不在本 repo；本計劃只提供模式與範例）。
- 不做「為了效能而跳過靜態資源」這類可能漏檢的最佳化，除非有數據支持且人類批准。

---

## 3. 設計

### 3.1 日誌拓撲

```
D:\projects\php-docker\logs\            (gitignored；bind mount → /var/log/waf)
├─ caddy\
│   ├─ access.log                       Caddy access log（JSON lines，內建輪替）
│   └─ access-YYYYMMDD-....log.gz       輪替檔
├─ coraza\
│   └─ audit.jsonl                      Coraza audit log（JSON lines，無內建輪替）
├─ .state\
│   └─ waf-triage.json                  agent 增量游標（不進 git）
└─ README.md                            目錄用途/權限/輪替說明（進 git！放 docs 亦可）
```

- 容器內路徑：`/var/log/waf/{caddy,coraza}`（單一 mount，避免多個 mount 權限不一致）。
- 容器以 `www-data`（uid/gid 1000）執行；Linux 上必須 `mkdir -p logs/{caddy,coraza,.state} && chown -R 1000:1000 logs`，否則 **Coraza 開檔失敗會讓 Caddy 起不來**（Provision 階段報錯，不是執行期警告）。
- Windows Docker Desktop 的 bind mount 權限寬鬆，本地不受影響；文件仍要寫清楚 Linux 前置步驟。

### 3.2 Caddyfile 變更（本 repo）

```caddyfile
{
	admin off
	order coraza_waf first

	# 全站共用的 access log（多站台只會有一個 writer，避免輪替競態）
	log access {
		output file /var/log/waf/caddy/access.log {
			roll_size 50MiB
			roll_keep 10
			roll_keep_for 336h
			roll_local_time
		}
		format json
		include http.log.access
	}
}

# access entry 正常是 INFO、5xx 才是 ERROR；不要再寫 level ERROR
# （那會只留下 5xx，等於沒有 access log）。
(log_file) {
	log {
		output discard
	}
}
```

> `output discard` 只是「啟用該站台的 access logging、但不在站台層另開 writer」；真正的輸出由全域 `log access` 的 `include http.log.access` 負責。此寫法已在 prod Caddy 2.8.4 實測：兩個站台 → 同一個檔案、兩行。單站台 repo 也可用單純的 `output file ...`，但多站台必須用這個模式。

```caddyfile
(waf) {
	coraza_waf {
		directives `
			Include /etc/coraza/coraza.conf-recommended
			Include /etc/coraza/crs-setup.conf
			Include /etc/coraza/coreruleset/rules/*.conf
			Include /etc/coraza/exclusions/REQUEST-900-EXCLUSION-RULES-BEFORE-CRS.conf
			Include /etc/coraza/exclusions/RESPONSE-999-EXCLUSION-RULES-AFTER-CRS.conf

			# --- audit log：只記有命中/異常的交易 ---
			SecAuditEngine RelevantOnly
			SecAuditLogRelevantStatus "^(?:(5|4)(0|1)[0-9])$"
			SecAuditLog /var/log/waf/coraza/audit.jsonl
			SecAuditLogType Serial
			SecAuditLogFormat JSON
			SecAuditLogParts ABKFHZ

			# --- 規則引擎：預設 On，可用環境變數切 DetectionOnly 做演練 ---
			SecRuleEngine {$WAF_RULE_ENGINE:On}
		`
	}
}
```

要點：

- `SecAuditLogParts ABKFHZ`：保留請求行/標頭（UA、Referer、Content-Type 是 FP 判斷必需）、命中規則（`K`，舊版 Coraza 3.3.2 沒有 `K` 就沒有 `messages[]`）、回應狀態/標頭、trailer；**移除 `C/E/J`**（請求 body、回應 body、上傳檔名）以控制體積與 PII。
- `SecAuditLogRelevantStatus` 排除 404（預設運算式本來就排除）；其餘 4xx/5xx 都記。
- 交易 ID 回寫到回應：

```caddyfile
(production_error_hader) {
	handle_errors {
		header X-Transaction-Id {http.transaction_id}
		root * /var/www/html
		rewrite * /errors.html
		templates
		file_server
	}
}
```

一般（非錯誤）回應也想帶 ID 的話，在 `std_site` 加 `header X-Transaction-Id {http.transaction_id}`。**注意**：被 WAF 在 handler 前攔下的請求不會執行 `header` 指令，只有 `handle_errors` 那條會生效；這是 Caddy 指令順序决定的，不是 bug。

- `handle_errors` 目前用 `root /var/www/html` + `rewrite * /errors.html`，`{http.transaction_id}` 在錯誤子路由仍可取用（實作時驗證）。
- `docker-compose.yml` 增加：

```yaml
    volumes:
      - ./logs:/var/log/waf
```

並在 `.gitignore` 加 `/logs/`、`.dockerignore` 加 `logs`。

- **多站台注意**：若日後一個 Caddy 進程掛多個站台，多個 `log` 區塊寫同一個檔案會有輪替競態。屆時改用「每站一個檔案」或維持 stdout 由 docker 收集；本計劃先在單站台 repo 落地，prod 的多站台策略列為待確認（§7）。

### 3.3 可選：Coraza 命中訊息也落檔

audit log 已經包含完整交易，通常不需要。若仍想要 `http.handlers.waf` 的即時訊息檔（例如給 `tail -f`）：

```caddyfile
{
	log waf {
		output file /var/log/waf/caddy/waf.log {
			roll_size 20MiB
			roll_keep 5
			roll_keep_for 168h
		}
		format json
		level INFO
		include http.handlers.waf
	}
}
```

這會與預設 stderr 重複輸出（Caddy 的 log core 是多重寫入），屬於可選項；建議第一階段先不做，避免同一事件三個副本。

### 3.4 增量分析協議（給 AI agent）

**輸入**

1. `logs/caddy/access.log`（+ 輪替檔）：分母、狀態碼、UA、耗時。
2. `logs/coraza/audit.jsonl`：命中規則、matched data、severity、是否中斷。
3. `coraza/coreruleset/rules/*.conf`：規則 ID → 檔案/行號/訊息（唯讀）。
4. `coraza/exclusions/*.conf`：已存在的例外（避免重複提案）。

**游標（watermark）**

- 主鍵：時間戳水位線（access `ts`、audit `transaction.unix_timestamp` **÷ 1e9**）+ 最近一次處理過的 `unique_id`。
- 輔助：檔案 `size`/`ino`，只用來加速 seek；**不要**只依賴 byte offset，因為輪替/截斷會讓 offset 失效。
- 重複防護：以 `(unix_timestamp, unique_id)` 去重（access 沒有 ID 時用 `(ts, remote_ip, method, uri, status)`）。
- 舊版（prod Coraza 3.3.2）`request.args` 可能為空，FP 歸因請用 `uri` + `messages[].data.data`（例：`Matched Data: ... within ARGS:id: ...`）。
- 狀態檔（`logs/.state/waf-triage.json`）：

```json
{
  "version": 1,
  "updated_at": "2026-12-12T10:00:00+08:00",
  "access": { "file": "access.log", "offset": 1048576, "last_ts": 1797006890.1 },
  "audit": { "file": "audit.jsonl", "offset": 81920, "last_unix_timestamp": 1797006890, "last_tx_id": "AKQynFMbaFOIxnni" }
}
```

**輸出（每次一份，永不覆寫舊報告）**

- `docs/reports/waf/2026-12-12T10-00-triage.md`（人類/AI 可讀）
- `docs/reports/waf/2026-12-12T10-00-triage.json`（機器可讀，供下一輪比較）
- 報告固定章節：
  1. 窗口與資料量（access 筆數、audit 交易數、時間範圍）
  2. 總覽（總請求、2xx/3xx/4xx/5xx、被 WAF 中斷數、攔截率）
  3. 規則命中 Top N（rule id、msg、次數、severity、是否 blocking）
  4. 新增/突增規則（與上一份報告比對）
  5. FP 候選（同規則 + 同站台/URI/UA 的重複命中樣本，附 `unique_id`）
  6. 建議動作（見下）＋ 預期影響＋驗證命令
  7. 已存在例外是否失效/過寬
- **建議動作只允許這幾種**（避免 agent 自由發揮）：
  - `keep`：確認是攻擊，保留
  - `narrow-target`：`SecRuleUpdateTargetById <id> "!ARGS:<name>"` / `"!REQUEST_COOKIES:<name>"`
  - `host-scope`：以 `REQUEST_HEADERS:Host` 條件化的 site 例外
  - `tune-setup`：調 `tx.paranoia_level` / `tx.inbound_anomaly_score_threshold` / `allowed_*`（需人類批准）
  - `disable-rule`：`SecRuleRemoveById <id>`（最後手段，必須附到期日與替代方案）
  - `waf-skip-path`：路徑 matcher 跳過（僅限靜態資源，且需數據證明）

**寫入邊界（硬規則）**

- agent **只能**寫：`logs/.state/`、`docs/reports/waf/`、`coraza/exclusions/*.conf`、`coraza/crs-setup.conf`、`docs/plans/`。
- **禁止**修改 `coraza/coreruleset/**`（submodule）與 `Caddyfile`（除非 plan 明確列出）。
- 每條本地例外規則都要：`id`（9xxxxx 區段，集中登記）、`rev`、`tag:'local-tuning'`、註解引用報告檔名與到期日。

### 3.5 規則集優化分層

**P0 — 結構整理（不改偵測行為）**

1. 以本地 `coraza/crs-setup.conf`（從 `crs-setup.conf.example` 複製）取代直接 include `.example`：之後調 PL/threshold 不會污染 submodule，也不會在切 tag 時衝突。
2. 建立 `coraza/exclusions/` 兩支空檔（before/after CRS）並 Include，作為唯一調參入口。
3. 移除未使用的 `load_owasp_crs`（本 repo 目前沒有；prod 有，屬 prod 側清理）。
4. 自訂規則集中到 `coraza/custom/*.conf`（本 repo 目前沒有自訂規則；先建立慣例與範例）。

**P1 — 依數據消除誤報（需要 ≥3–7 天日誌）**

1. 每次只處理一個規則 ID（或一組同源規則），先 `DetectionOnly` 觀察。
2. 優先用 `SecRuleUpdateTargetById` 縮小目標，而不是整條移除。
3. 站台專屬例外用 `Host` 條件包住，避免影響其他站。
4. UA 攔截只保留一層：目前 `std_site` 的 `@bots`（`*bot*` → 403）與 WAF 層自訂規則重疊；prod 的 `999100` 連 `facebookexternalhit`/`meta-webindexer` 都攔。建議統一在 WAF 層（可記 audit、可白名單），並收窄正則（`java/`、`python-requests/` 之類），但這是行為變更，列入 §7 待確認。
5. 每次調整後跑固定 payload 回歸（SQLi、XSS、XML 屬性、LFI、RCE）確認仍 403。

**P2 — 效能（可選，預設不做）**

1. 靜態資源跳過 WAF：只有在 access log 顯示靜態請求占比與 CPU 壓力明顯時才做；需確認不會讓「`.js`/`.jpg` 路徑上的 webshell/上傳繞過」增加風險。
2. `SecResponseBodyAccess` / `SecResponseBodyMimeType` / `SecResponseBodyLimit`：目前 `text/plain text/html text/xml` + 512KB；若回應體檢查造成延遲，再依站台調整。
3. `SecRequestBodyLimit`（目前 12.5MB）與 `SecRequestBodyInMemoryLimit` 依實際上傳需求收斂。

### 3.6 保留的「範例 Caddyfile」交付物

`docs/examples/waf-logging.caddyfile`：可直接複製到 prod 的完整片段（含註解、輪替、audit parts、環境變數開關、`X-Transaction-Id`）。本 repo 的 `Caddyfile` 同步套用同一套寫法，兩者以 `caddy fmt` 對齊。

---

## 4. 任務清單

> 依 AGENTS.md：主 agent 只做調研與計劃；落地由 subagent 執行；每個 Phase 結束做 review（`code-reviewer`）並回報。

### Phase 0 — 決策與前置（只讀/建目錄）

- [ ] 0.1 確認 §7 的待決事項（保留天數、audit parts、站台範圍、UA 規則去留）。
- [ ] 0.2 建目錄與權限：`logs/{caddy,coraza,.state}`；Linux 另加 `chown -R 1000:1000 logs`。
- [ ] 0.3 記錄基線：目前 `docker logs caddy-server --since 24h` 的 WAF 命中數（預期很少，因為本地測試流量低）。
- [ ] 0.4 確認 `coraza/coreruleset` 乾淨（`git submodule status` 無 `+/-`），避免把調參誤寫進 submodule。

### Phase 1 — 日誌管道（P0，先落地）

- [ ] 1.1 `.gitignore` 加 `/logs/`；`.dockerignore` 加 `logs`。
- [ ] 1.2 `docker-compose.yml` 加 `./logs:/var/log/waf`。
- [ ] 1.3 `Caddyfile`：改寫 `(log_file)`（移除 `level ERROR`、加 `format json` + file + 輪替）。
- [ ] 1.4 `Caddyfile`：`(waf)` 加 audit 指令；`SecAuditLogParts ABFHZ`；`SecRuleEngine {$WAF_RULE_ENGINE:On}`。
- [ ] 1.5 `Caddyfile`：`(production_error_hader)` 加 `X-Transaction-Id`。
- [ ] 1.6 新增 `docs/examples/waf-logging.caddyfile`（完整範例）。
- [ ] 1.7 新增 `docs/waf-log-schema.md`：兩種 JSON 的欄位、語意、關聯鍵、PII 注意事項、輪替行為。
- [ ] 1.8 新增 `deploy/logrotate.d/waf` 範例（audit `copytruncate`；access 由 Caddy 自行輪替，不需要納入）。
- [ ] 1.9 `caddy fmt` + `docker exec caddy-server caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile`。
- [ ] 1.10 重啟冒煙：`docker compose up -d php caddy`；確認 Caddy 起來（audit 路徑不可寫會直接啟動失敗）。
- [ ] 1.11 產生測試流量：`GET /`、SQLi、XML 屬性 XSS、404、被 `@bots` 攔的 UA；確認：
       - `logs/caddy/access.log` 有 JSON 且狀態碼正確
       - `logs/coraza/audit.jsonl` 有對應交易
       - 403 回應的 `X-Transaction-Id` 與 audit `transaction.id` 一致
       - `access.log` 的 `resp_headers` 能取到該 ID

### Phase 2 — 增量分析工具（P1）

- [ ] 2.1 `tools/waf-triage.mjs`（Node 22，零外部依賴）：
       - `--access <path>` `--audit <path>` `--state <path>` `--out-dir <path>` `--self-test`
       - 時間戳水位線 + 去重；支援輪替檔（`access*.log*`、`audit*.jsonl*`）
       - 聚合：rule id、msg、severity、host、uri、UA、status、client_ip、樣本 `unique_id`
       - 輸出 md + json（§3.4 章節）
       - 壞行（半行/JSON 解析失敗）跳過並在報告中計數，不整體失敗
- [ ] 2.2 `docs/reports/waf/README.md`：報告命名、保留策略、如何回滾/清理。
- [ ] 2.3 `docs/waf-tuning-loop.md`：agent 操作手冊（執行步驟、判斷準則、允許的建議類型、寫入邊界、DetectionOnly 演練、驗證命令）。
- [ ] 2.4 自測：以合成資料（含輪替、半行、重複交易）跑 `--self-test`；連續跑兩次，第二次必須 `0 new`。
- [ ] 2.5 首次真實報告：用 Phase 1 的測試流量產生一份，確認可讀性與欄位完整。

### Phase 3 — 規則集結構整理（P0）

- [ ] 3.1 從 `coraza/coreruleset/crs-setup.conf.example` 複製出 `coraza/crs-setup.conf`（保留上游註解，另加「本地調整」區塊）。
- [ ] 3.2 `Caddyfile` 的 Include 由 `.example` 改為 `/etc/coraza/crs-setup.conf`。
- [ ] 3.3 新增 `coraza/exclusions/REQUEST-900-EXCLUSION-RULES-BEFORE-CRS.conf`、`RESPONSE-999-EXCLUSION-RULES-AFTER-CRS.conf`（先只放註解與範例註解，不留生效規則）。
- [ ] 3.4 `Caddyfile` Include 兩支例外檔；`validate` + 冒煙（行為應與 Phase 1 完全一致）。
- [ ] 3.5 `AGENTS.md` / `readme.md` 補上：日誌位置、`WAF_RULE_ENGINE` 開關、triage 指令、輪替/權限注意。
- [ ] 3.6 Review：確認 submodule 未被修改（`git status` / `git diff --submodule`）。

### Phase 4 — 數據驅動調參（需要觀察期，預設 7 天）

- [ ] 4.1 每 1–3 天跑一次 `waf-triage`，把報告存檔。
- [ ] 4.2 對每個 FP 候選做一次三選一：`keep` / `narrow-target` / `disable-rule`（含到期日）。
- [ ] 4.3 例外草案先寫進 plan（含 rule id、命中樣本、預期影響、驗證 payload），人類確認後才寫入 `coraza/exclusions/`。
- [ ] 4.4 以 `WAF_RULE_ENGINE=DetectionOnly` 重啟，觀察 24h（audit 仍會記錄命中）。
- [ ] 4.5 切回 `On`，跑 payload 回歸 + 站點回歸；把 before/after 指標寫回報告。
- [ ] 4.6 每輪結束更新 `docs/waf-rule-registry.md`（本地規則 ID ↔ 報告 ↔ 到期日）。

---

## 5. 驗收標準

**日誌**

1. `logs/caddy/access.log` 為一行一 JSON，包含 `ts/request/status/duration/size`；輪替參數生效（可用小 `roll_size` 驗證）。
2. `logs/coraza/audit.jsonl` 為一行一 JSON，包含 `transaction.id/unix_timestamp/highest_severity/is_interrupted` 與 `messages[].data.id`。
3. 任一 WAF 403 交易：access log 的 `resp_headers.X-Transaction-Id` == audit log 的 `transaction.id`。
4. 正常 200 請求不會產生 audit 記錄（`RelevantOnly` 生效），但必須出現在 access log。
5. 容器重啟後日誌仍存在；`git status` 不包含 `logs/`。

**工具**

6. `waf-triage` 連跑兩次，第二次輸出 `new_access=0, new_audit=0`。
7. 輪替/截斷後仍能正確處理（不出現重複計數或崩潰）。
8. 報告含 §3.4 全部章節，且每個 FP 候選都能連回 `unique_id`。

**規則**

9. `coraza/coreruleset` 無任何 diff；所有調整只在 `coraza/crs-setup.conf` 與 `coraza/exclusions/`。
10. SQLi / XSS / XML 屬性 / LFI / RCE payload 在 `On` 下仍為 403。
11. 每條本地規則有 `id/rev/tag` 與報告引用；`disable-rule` 有到期日。

**運維**

12. `caddy validate` 通過；`docker logs` 無規則編譯錯誤/panic。
13. 文件（schema、tuning loop、AGENTS/readme）足以讓下一個 agent 在無上下文情況下接手。

---

## 6. 風險與回滾

| 風險 | 影響 | 緩解 | 回滾 |
|---|---|---|---|
| audit 路徑不存在/不可寫 | **Caddy 啟動失敗**（Provision 出錯） | 先建目錄 + 權限；先 `caddy validate`；低峰重啟 | 移除/改 `SecAuditLog` 路徑，或暫設 `SecAuditEngine Off`，重啟 |
| audit log 體積暴增（掃描器流量） | 磁碟滿、I/O 上升 | `RelevantOnly` + 排除 404 + 外部 logrotate `copytruncate`（每日/100MB，保留 7 份）；必要時對特定規則 `ctl:auditEngine=Off` | 調低保留/暫時 `SecAuditEngine Off` |
| 日誌含敏感資料 | 合規/PII 洩漏 | `ABFHZ`（不含 body/上傳）；限制目錄權限；短保留；必要時改 `AKZ`（不含標頭） | 調整 parts + 清理既有檔案 |
| 多站台共用 access 檔 | 輪替競態/交錯 | 先單站；多站時每站獨立檔或走 stdout | 改回 stdout |
| 水位線判斷錯誤 | 漏資料或重複計數 | 去重鍵 + 報告窗口說明；`--self-test` 覆蓋輪替/截斷 | 刪狀態檔重跑（會重複但不會遺失） |
| 例外過寬 | 安全退步 | 只允許 narrow-target/host-scope；DetectionOnly 演練；payload 回歸 | `git revert` 對應 commit（例外檔在 git 內） |
| `X-Transaction-Id` 外洩 | 極輕微資訊暴露 | 只在錯誤頁/必要時加；ID 隨機 16 字元且不可用於偽造 | 移除 header |
| `admin off` | 只能重啟，不能 reload | 變更集中在檔案；重啟前先 validate | `git checkout` + 重啟 |

**回滾順序**

```shell
# 1) 只回滾日誌設定
git checkout -- Caddyfile docker-compose.yml
docker compose up -d caddy

# 2) 只回滾規則調參
git checkout -- coraza/crs-setup.conf coraza/exclusions/
docker compose restart caddy

# 3) 應急：完全關掉 audit（保留 access log）
#    Caddyfile 內改 SecAuditEngine Off 或移除 SecAuditLog 行
docker compose restart caddy
```

---

## 7. 待確認問題

### 已確認（2026-12-12）

1. **audit 內容**：採用 `ABKFHZ`（含請求標頭與命中規則，可分析），不含 body/上傳。保留期暫定 7 天；prod 磁碟餘量在 Phase 0 檢查。
2. **套用範圍**：直接改本 repo 的 `Caddyfile` / `docker-compose.yml`，同時產出 `docs/examples/waf-logging.caddyfile` 供 prod 複製。
3. **audit 落地**：檔案 + 外部 logrotate（`copytruncate`）。
4. **UA 規則**：本輪 **不動** `std_site` 的 `@bots`（只記錄），Phase 4 取得數據後再決定是否合併/收窄。

### 仍需確認（不阻塞 Phase 1）

5. **保留策略數值**：access 50MiB×10、audit 100MB/每日保留 7 天，是否調整？（prod 磁碟決定）
6. **多站台 prod**：access log 要「單一檔」還是「每站一檔」？本 repo 單站先不影響；prod 套用前需定案。
7. **`X-Transaction-Id`**：Phase 1 先只在 `handle_errors` 加（僅 403 錯誤頁），確認可關聯後再決定是否所有回應都加。
8. **FP 門檻**：建議「同一規則 ≥3 次/24h 且樣本非攻擊」才開一輪調參，可在 Phase 4 調整。

---

## 8. 附錄

### 8.1 本次調研的關鍵輸出

```text
$ docker logs caddy-server --tail ...        # 只有 WAF 命中，沒有 "handled request"
$ docker exec caddy-server sh -c 'id; ...'
uid=1000(www-data) gid=1000(www-data)
readonly /var/log
missing  /var/log/caddy
missing  /var/log/coraza
WRITABLE /data/caddy

$ caddy adapt（測試 heredoc 環境變數替換）
"SecRuleEngine DetectionOnly"
```

### 8.2 Coraza audit JSON（3.8.1）欄位速查

```text
transaction.timestamp / unix_timestamp / id / client_ip / client_port
transaction.host_ip / host_port / server_id
transaction.highest_severity / is_interrupted
transaction.request.method / protocol / uri / http_version / headers / args / body / files / length
transaction.response.protocol / status / headers / body
messages[].actionset / message / error_message
messages[].data.file / line / id / rev / msg / data / severity / ver / maturity / accuracy / tags / raw
```

（`ABFHZ` 下不含 `request.body`、`response.body`、`files` 內容。）

### 8.3 Caddy access log 預期欄位（啟用後以實際輸出校正）

```text
ts, level, logger, msg
request.remote_ip / remote_port / client_ip / proto / method / host / uri / headers
bytes_read, user_id, duration, size, status, resp_headers, tls
```

### 8.4 相關上游依據

- `coraza-caddy v2.6.2`：`coraza.go`（`logViolation` 欄位、`repl.Set("http.transaction_id")`、`tx_id_req_header`）。
- Coraza 3.8.1：`internal/auditlog/serial_writer.go`（JSONL）、`formats_json.go`（JSON 序列化）、`auditlog.go`（結構）、`concurrent_writer.go`（每交易一檔，不採用）。
- Caddy：`log` 指令（access entry 為 INFO、`roll_*` 輪替）、`log_level`、global `log` 的 `include`/`exclude`。

### 8.5 執行記錄（待填）

- 2026-12-12：計劃建立；尚未變更任何檔案。本地容器 `caddy-server` / `php-80-fpm` 仍在執行。
- 2026-12-12：決策確認 — audit parts `ABFHZ`；直接改 repo + 產出範例；audit 寫檔 + logrotate；`@bots` 本輪不動。
- 2026-12-12：實查 prod（`mixmedia@192.168.33.8`，`/home/mixmedia/tools/demo3-server`）後修正設計：
  - prod 仍是 Caddy 2.8.4 / coraza-caddy v2.0.0 / CRS 4.9.0-dev；121 站共用 `std_site`。
  - **audit parts 需改為 `ABKFHZ`**：舊版 Coraza 3.3.2 沒有 `K` 就沒有 `messages[]`（已實測）。
  - `unix_timestamp` 是奈秒；舊版 `request.args` 為空。
  - 多站台 access log 必須用 global `log` + `include http.log.access`，站台層 `output discard`（2.8.4 實測通過）。
  - prod `admin` 開啟，可 `caddy reload` 零停機；`/etc/coraza` 可寫，日誌可放 `coraza/logs`，不必改 compose。
  - prod 24h 基準：10,877 行 Coraza、7,664 Access denied、9,318 筆 5xx access；Top 規則 999100=4741、930130=2482。
  - 詳見 `docs/plans/2026-12-12-prod-waf-logging-rollout.md`。
