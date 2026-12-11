# AGENTS.md

## What this checkout is

This repo uses **one branch per image variant** (PHP `7.x/8.x` FPM/CLI/nginx, Caddy WAF, etc.). Each branch is essentially standalone: one `Dockerfile` + `docker-compose.yml` + its own config. Do not assume files from `main` or other branches exist here.

Current branch `caddy-2.11.9-with-waf` builds only the **Caddy + Coraza WAF** image (`mmhk/php-docker:caddy-2.11.9-with-waf`). PHP-FPM is pulled as the external image `mmhk/php-docker:8.0-fpm`; it is not built from this branch. `main` is the PHP 8.0 FPM image, not this Caddy image.

## Working rules (mandatory)

- **No pwsh for text/character work.** Do not use PowerShell cmdlets or syntax for string, file-content, encoding, or replacement operations. Use Node.js (`node -e ...` or a temporary `.mjs`) instead. pwsh is only acceptable to invoke non-text tools (e.g. `docker`, `git`).
- **Yarn v4 only** (verified `4.18.1`). Never use npm or npx. Use `yarn` / `yarn dlx`; if a `package.json` exists, respect its `packageManager` field and Yarn 4 layout (`.yarn/`, `.pnp.*`).
- **Docker is available on the host** (Docker `29.10.1`, buildx `0.39.0`). Build and test with the local Docker runtime; do not claim Docker is unavailable or try to install/emulate it.
- **Plan before implementing (all non-trivial work).** Save a plan to `docs/plans/YYYY-MM-DD-<slug>.md` containing: goal, context/constraints, ordered tasks with checkboxes, verification steps, and open decisions. Present it to the human and get explicit alignment/confirmation on the plan file before changing code. Only then implement. After implementation, run a review (delegate to the `code-reviewer` subagent for substantial changes, or verify the diff and commands directly for trivial ones) and report findings before declaring done.
- **Delegate implementation.** The main agent may implement only small tasks (single-file or minor, low-risk edits). Everything else must be delegated to subagents (`general` for implementation, `explore` for investigation, `code-reviewer` for review), with enough context in the delegation prompt.

## Build and run

```shell
git submodule update --init --recursive   # coraza/coreruleset is a submodule; Caddy fails to start without it
docker build -t mmhk/php-docker:caddy-2.11.9-with-waf .
docker compose up -d php caddy            # UI at http://localhost:8081
```

- Prefer `docker build` for a local single-arch image. `docker-compose.yml` lists two platforms; multi-arch output needs `docker buildx` (and `--push`, since a multi-arch manifest cannot be `--load`ed).
- Start only `php caddy`. The `frpc` service expects a reachable frps at `192.168.33.6` (`tests/frpc.ini`, which is gitignored) and will restart-loop otherwise.
- `tests/` is gitignored but is the live docroot/compose dependency (`tests/www/html`). A fresh clone has no `tests/`, so create fixtures locally; never commit them.
- **Reuse the Go module/build cache for `xcaddy` experiments.** A throwaway builder container re-downloads every Go module on each run. Use a named Docker volume so repeated build-compatibility checks only download once:

  ```shell
  docker volume create xcaddy-cache
  docker run --rm -v xcaddy-cache:/cache \
    -e GOMODCACHE=/cache/gomod -e GOCACHE=/cache/go-build \
    caddy:2.11.9-builder-alpine \
    sh -c "xcaddy build \
      --with github.com/caddy-dns/tencentcloud \
      --with github.com/corazawaf/coraza-caddy@v2.6.2"
  ```

  First run populates the cache (roughly 2 minutes); later runs with the same volume take about 10 seconds and do not re-download modules. Change the builder tag and `--with` list as needed. Omit the cache volume only when intentionally verifying a clean build environment.

## How it is wired

- `Dockerfile`: `xcaddy build` against Caddy 2.11.9 with `coraza-caddy@v2.6.2` + `caddy-dns/tencentcloud`; runtime is the official Caddy Alpine image, runs as `www-data` (uid/gid 1000). No PHP compiled here. `caddy-dns/tencentcloud` is a temporary replacement for the in-house `mmhk/caddy-dnspodcn`, which is not yet adapted to Caddy 2.11.9 / libdns v1 (see the TODO in the `Dockerfile`); switch back once that adaptation lands.
- `Caddyfile`: `order coraza_waf first` is required for Coraza. Site `:80` imports the `waf` snippet (includes `coraza.conf-recommended`, CRS setup, `rules/*.conf`) and proxies `*.php` to `php:9000` via `php_fastcgi`. Most security headers in the `security` snippet are deliberately commented out.
- `coraza/coraza.conf-recommended`: `SecRuleEngine On` — WAF is blocking. The directory is mounted at `/etc/coraza`.
- `coraza/coreruleset`: pinned OWASP CRS **4.31.0** submodule. Do not update/edit it as part of unrelated changes.
- `errors.html`: intentionally an IIS-style 404 page served by `handle_errors`. Not a real IIS log/artifact.

## Gotchas

- Caddyfile has `admin off`: there is no admin API/reload. After editing `Caddyfile` or `coraza/*` (all bind-mounted), restart with `docker compose restart caddy`. Rebuild the image only for `Dockerfile`/`errors.html` changes.
- To test app behavior through the proxy, temporarily set `SecRuleEngine DetectionOnly` (or `Off`) in `coraza/coraza.conf-recommended` and restart Caddy; the default `On` will block common test payloads.
- `ENV GORPOXY=direct` in `Dockerfile` is a misspelled legacy variable (`GOPROXY`) and has no effect. Do not "fix" it without confirming intent.
- No lint/test/CI config exists on this branch. Verification is: image builds, `docker compose up`, then request `http://localhost:8081` (including a malicious payload to confirm WAF behavior). WAF effectiveness tools (`gotestwaf`, `blazehttp`) are documented in `readme.md`.
