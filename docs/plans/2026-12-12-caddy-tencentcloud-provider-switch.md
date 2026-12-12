# 重新規劃：`caddy-2.11.9-with-waf` 改用官方 tencentcloud provider

- 狀態：**已完成：image 已重建並推送（2026-12-13）；prod 預檢通過（provider 問題消除）**
- 建立日期：2026-12-12
- 分支：`caddy-2.11.9-with-waf`
- 決策來源：prod（33.8）實際使用 `acme_dns tencentcloud`；`dnspodcn` 沒有其他消費者，改用官方 `github.com/caddy-dns/tencentcloud`
- 取代：`docs/plans/2026-12-11-coraza-crs-upgrade.md` §3.2 的「`caddy-dnspodcn@v1.2.0` 為最終 provider」決策

---

## 1. 目標

| 項目 | 現在 | 目標 |
|---|---|---|
| DNS provider plugin | `github.com/mmhk/caddy-dnspodcn@v1.2.0` | **`github.com/caddy-dns/tencentcloud@v0.4.3`** |
| 模組名 | `dns.providers.dnspodcn` | `dns.providers.tencentcloud` |
| prod Caddyfile | `acme_dns tencentcloud` | **不變** |
| Caddy / coraza / CRS | 2.11.9 / v2.6.2 / 4.31.0 | 不變 |

**非目標**

- 不改 Caddy 版本、coraza-caddy、CRS。
- 不改 prod 的 `Caddyfile`（prod 本來就是 tencentcloud）。
- 不改 prod 的憑證簽發流程（同名 provider、同一組騰訊雲 CAM key）。
- 不處理 CRS 升級與日誌（屬另外兩份計劃）。

---

## 2. 為什麼可以換

1. **官方 plugin 相容**：`caddy-dns/tencentcloud v0.4.3`（2025-11-17）
   - `go.mod`：`caddy v2.10.2`、`libdns v1.1.0`
   - Caddy 2.11.9 使用 libdns v1.1.x → 相容；2026-12-11 已用 xcaddy 在 2.11.9 上成功編譯過。
2. **prod 現用 provider**：`docker exec caddy caddy list-modules --versions` 顯示 `dns.providers.tencentcloud v0.2.1`；Caddyfile 是 `acme_dns tencentcloud { secret_id ...; secret_key ... }`。
3. **參數相容**：tencentcloud 與 dnspodcn 都是用 `secret_id` / `secret_key`；prod 的 `TENCENTCLOUD_SECRET_ID` / `TENCENTCLOUD_SECRET_KEY` 環境變數不用改。
4. **沒有 dnspodcn 消費者**：本 repo 的 Caddyfile 只用註解示例；prod 沒用；其他分支各自有 image。

---

## 3. 變更清單

### 3.1 `Dockerfile`

```diff
-  --with github.com/mmhk/caddy-dnspodcn@v1.2.0 \
+  --with github.com/caddy-dns/tencentcloud@v0.4.3 \
   --with github.com/corazawaf/coraza-caddy@v2.6.2
```

- 釘死 `v0.4.3`，不用浮動 latest。
- 其餘 builder/runtime 不動（`caddy:2.11.9-builder-alpine` / `caddy:2.11.9-alpine`）。

### 3.2 `Caddyfile`（只有註解示例）

```diff
-	#        dns dnspodcn {env.DNSPOD_APP_ID} {env.DNSPOD_APP_TOKEN}
+	#        dns tencentcloud {env.TENCENTCLOUD_SECRET_ID} {env.TENCENTCLOUD_SECRET_KEY}
```

（目前整段 `tls` 是註解狀態，不影響執行；更新是為了避免下一個人照抄錯 provider。）

### 3.3 `AGENTS.md`

- 「How it is wired」的 `Dockerfile` 描述：
  `caddy-dnspodcn@v1.2.0 (libdns v1)` → `caddy-dns/tencentcloud@v0.4.3`
- 若其他地方提到 provider，一併對齊（`getdns`、`dns.providers` 範例）。

### 3.4 docs

- 本計劃新增。
- `2026-12-12-prod-caddy-waf-upgrade.md`：§3.1 由「A/B 兩方案」改為單一結論（image 只含 tencentcloud）；§5 Phase 3、§9 待確認同步。
- `2026-12-11-coraza-crs-upgrade.md`：只追加一段「2026-12-12 決策變更」記錄，不改歷史章節（保留當時的判斷依據）。

### 3.5 image

- 重建 `mmhk/php-docker:caddy-2.11.9-with-waf`（linux/amd64 + linux/arm64）並推送。
- **tag 不變**（分支慣例：tag = 版本變體），但 digest 會變；舊 digest `sha256:a019873…` 仍可用於回滾。
- 更新所有記錄 digest 的地方（計劃 §8.5、prod upgrade plan）。

---

## 4. 驗證

### Phase V0 — 本機 build 前檢查（只讀）

- [ ] `docker run --rm caddy:2.11.9-builder-alpine go version`（確認 builder）
- [ ] 確認 `caddy-dns/tencentcloud@v0.4.3` 的 `go.mod`（caddy 2.10.2 / libdns 1.1.0）與 coraza-caddy v2.6.2（caddy 2.11.4）可共存。

### Phase V1 — 本機建置

```shell
docker volume create xcaddy-cache   # 已存在可略
docker run --rm -v xcaddy-cache:/cache \
  -e GOMODCACHE=/cache/gomod -e GOCACHE=/cache/go-build \
  caddy:2.11.9-builder-alpine \
  sh -c "xcaddy build \
    --with github.com/caddy-dns/tencentcloud@v0.4.3 \
    --with github.com/corazawaf/coraza-caddy@v2.6.2"
```

- [ ] build 成功（不需要 clean，沿用 cache 約 10–60 秒）。
- [ ] 正式 `docker build -t mmhk/php-docker:caddy-2.11.9-with-waf .`。
- [ ] `docker run --rm --entrypoint caddy <image> version` = `v2.11.9`。
- [ ] `docker run --rm --entrypoint caddy <image> list-modules --versions | grep -E 'dns.providers|http.handlers.waf'`
      必須是 `dns.providers.tencentcloud v0.4.3` + `http.handlers.waf v2.6.2`，**不得再有 dnspodcn**。
- [ ] `docker run --rm --entrypoint caddy <image> validate --config /etc/caddy/Caddyfile --adapter caddyfile`（repo Caddyfile）。
- [ ] `docker compose up -d php caddy`；`curl -sI http://localhost:8081/`、SQLi / XML 屬性 payload 仍 403。

### Phase V2 — 推送（需人類確認）

```shell
docker buildx build \
  --platform linux/amd64,linux/arm64 \
  --push \
  -t mmhk/php-docker:caddy-2.11.9-with-waf .
```

- [ ] 記錄新 manifest digest。
- [ ] `docker manifest inspect` 確認兩個 platform。
- [ ] prod `docker pull` 後：
      `caddy list-modules --versions` 應看到 `dns.providers.tencentcloud v0.4.3`。

### Phase V3 — prod 預檢（不改設定）

用 throwaway container 以 **prod 原 Caddyfile**（完全不改）執行：

```sh
docker run --rm --user 0 \
  -e TENCENTCLOUD_SECRET_ID=dummy -e TENCENTCLOUD_SECRET_KEY=dummy \
  -v $CADDY_DIR/caddy/Caddyfile:/etc/caddy/Caddyfile:ro \
  -v $CADDY_DIR/coraza:/etc/coraza:ro \
  -v $CADDY_DIR/caddy/sites:/etc/caddy/sites:ro \
  -v /var/www:/var/www:ro \
  --entrypoint caddy mmhk/php-docker:caddy-2.11.9-with-waf \
  validate --config /etc/caddy/Caddyfile --adapter caddyfile
```

- [ ] 必須 `Valid configuration`（不需要再改 provider）。
- [ ] 仍需先修 `oc.demo2...` 的 `versions 1.1`（與 provider 無關，見 prod 升級計劃 §3.2）。
- [ ] 確認 `dummy` 憑證只為 provision 通過，不代表 DNS 真的可用；真正的 ACME 驗證留到 prod 切換後觀察。

---

## 5. 與 prod 升級的銜接

1. 本計劃完成後，prod 升級計劃 §3.1 不再需要「方案 A/B」：
   - image 直接含 `tencentcloud`，prod `Caddyfile` 原樣。
2. 建議順序（與 prod 升級計劃一致）：
   - Phase 1：`versions 1.1` + coraza 引號 + 日誌（reload，零停機）
   - Phase 2：CRS 4.31.0（DetectionOnly → On）
   - Phase 3：換 image（含 tencentcloud）→ `docker compose up -d caddy`
3. 因為 provider 名稱與 prod 相同，**憑證續期窗口不再是阻塞**；升級後仍需觀察 24h 的 ACME 日誌。

---

## 6. 風險與回滾

| 風險 | 影響 | 緩解 |
|---|---|---|
| `tencentcloud v0.4.3` 與 2.11.9 有未知不相容 | build 或 provision 失敗 | 先用 xcaddy cache build 驗證；prod 預檢 validate |
| image tag 被覆蓋 | 舊 digest 難追 | 記錄舊 digest `sha256:a019873…`；必要時用 digest 回滾 |
| 其他部署其實有用 `dnspodcn` | 那些部署換 image 後 DNS 失效 | 已確認無消費者；若有，改回雙 provider（dnspodcn + tencentcloud） |
| ACME 行為差異（v0.2.1 → v0.4.3） | 憑證續期失敗 | 同 provider 升級，風險低；prod 換 image 後 24h 盯 `acme/renew/challenge` 日誌 |
| prod 憑證續期窗口已開 | 升級期間續期衝突 | 同 provider，不需避開；但避免在 image 切換同時改 DNS 設定 |

**回滾**

```sh
# 1) image 回滾（prod）
docker pull mmhk/php-docker:caddy-2.11.9-with-waf@sha256:a019873dee6bc0f6b5ddd330686fd9b7d24695bfcf622bbba718674183522fd9
# 或直接用舊代理 image
# docker compose 改回 caddy-2.8.4-with-waf

# 2) repo 回滾
git revert <commit>   # Dockerfile / AGENTS.md / docs
```

---

## 7. 驗收標準

1. `Dockerfile` 只含 `caddy-dns/tencentcloud@v0.4.3`，無 `dnspodcn` 字樣。
2. image `list-modules`：`dns.providers.tencentcloud v0.4.3`、`http.handlers.waf v2.6.2`、`caddy version` 2.11.9。
3. 本機 compose 正常、WAF payload 403。
4. prod 原 Caddyfile 用新 image `validate` 通過（僅需先修 `versions 1.1`）。
5. `AGENTS.md` / 兩份計劃文件不再把 dnspodcn 當成現行 provider。
6. 新 digest 已記錄，舊 digest 可回滾。

---

## 8. 待確認

1. 確認 **pin `v0.4.3`**（而非 latest）？
2. image tag 維持 `caddy-2.11.9-with-waf`（覆蓋既有 digest），還是另開 tag（例如 `...-tencentcloud`）？
3. 推送 image 需要你的明確同意（Phase V2）。
4. 是否同時更新 `2026-12-11` 計劃 §3.2 的「已解決」段落（只追加決策變更記錄，不改原文）？

---

## 9. 執行記錄

### 2026-12-12 本機 build / 驗證（完成）

- `Dockerfile`：`--with github.com/caddy-dns/tencentcloud@v0.4.3`（移除 dnspodcn）。
- `Caddyfile`：註解示例改為 `dns tencentcloud {env.TENCENTCLOUD_SECRET_ID} {env.TENCENTCLOUD_SECRET_KEY}`。
- `AGENTS.md`：provider 描述同步。
- `docker build`：成功（builder 內 `caddy version` = `v2.11.9`）。
- `list-modules --versions`：
  - `dns.providers.tencentcloud v0.4.3`
  - `http.handlers.waf v2.6.2`
  - **無** `dns.providers.dnspodcn`
- 本機 compose（`docker compose up -d --force-recreate caddy`）：
  - `GET /` → 200
  - SQLi `?id=1' OR '1'='1` → 403（942100 + 949110）
  - XML 屬性 XSS（`application/xml`）→ 403
  - LFI `../../../../etc/passwd` → 403
  - RCE `cmd=cat /etc/passwd` → 403
- 注意：第一次 XML 測試因 PowerShell 引號轉義把 body 弄壞，WAF 以 200002（`Failed to parse request body`）回 400，屬測試方式問題；用檔案重送後為 403。

### 待完成

- [x] multi-arch buildx push（2026-12-13）
      - manifest list digest：`sha256:821ad75a8e799fad54ecf3aaab127d171efbb5b5e35cec7dd7c708deb9e12a16`
      - amd64：`sha256:f19ccc9bd5f20784e336355fe668714a26ae59d2a8dd5c2979b9f22011b426f6`
      - arm64：`sha256:ae8c597586f42f426607f16c346b39e671db15f9c88b6d2c9b1e3d84226eea79`
- [x] prod pull + throwaway validate（2026-12-13）
      - `dns.providers.tencentcloud v0.4.3`、`http.handlers.waf v2.6.2`
      - prod Caddyfile 原樣：provider 錯誤已消失；只剩 `oc.demo2` 的 `versions http/1.1`（與 provider 無關）
      - 修正 `versions 1.1` 後：`Valid configuration`
      - 仍有一個 warning：`200003 unclosed quotes`（等 prod 升級 Phase 1 修）
- [ ] 更新 `2026-12-12-prod-caddy-waf-upgrade.md` §2 的 image 模組預檢結果與新 digest
- [ ] commit

### 舊 digest（回滾用）

- 上一個 image（dnspodcn）manifest digest：`sha256:a019873dee6bc0f6b5ddd330686fd9b7d24695bfcf622bbba718674183522fd9`
