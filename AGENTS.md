# AGENTS.md

## What this repo is

One Docker image per git branch, published as `mmhk/php-docker:<branch>` on Docker Hub. Branch content is standalone; changes here only affect this branch's image.

- Current branch `nginx-ws-fpm`: builds the **nginx + WebSocket proxy** image (`mmhk/php-docker:nginx-ws-fpm`).
- `php` service in `docker-compose.yml` uses `mmhk/php-docker:8-fpm` from the `8-fpm` branch. It is **not** built here; PHP/FPM changes belong in that branch.
- Other branches (`*-fpm`, `*-cli`, `caddy-*`) hold unrelated Dockerfiles. Do not port files between branches unless asked.

## Commands

```sh
docker compose config            # validate compose; `version:` is obsolete and warns
docker compose build build-img   # build the nginx image (service is named build-img)
docker compose up nginx          # serve http://localhost/ (also starts php)
```

`nginx` has no `build:` key, so it only picks up local changes after `build build-img`.

Publishing is automated by `.github/workflows/docker-publish.yml`: on pushes to `nginx-ws-fpm` it builds `linux/amd64` + `linux/arm64` and pushes `mmhk/php-docker:nginx-ws-fpm` (plus a `nginx-ws-fpm-<sha>` tag), then smoke-tests the amd64 image. It needs the `DOCKERHUB_USERNAME` and `DOCKERHUB_TOKEN` repository secrets. To publish by hand:

```sh
docker buildx build --platform linux/amd64,linux/arm64 -t mmhk/php-docker:nginx-ws-fpm --push .
```

The `Dockerfile` is multi-stage: the `validate` stage renders `default.conf.template` and runs `nginx -t`, so a broken config fails the build instead of the container; the `runtime` stage is the shipped image. No linters. Verify locally by building and hitting the served page with `curl`.

## How it fits together

- `Dockerfile` is a thin `nginx:alpine` wrapper: it copies `default.conf.template` into `/etc/nginx/templates/`, so nginx's entrypoint runs `envsubst` on `${WS_PROXY_HOST}` and `${FPM_HOST}` at container start. Editing the template requires a rebuild; changing the env vars does not.
- `default.conf.template` sets docroot `/var/www/html`, rewrites every non-existent path to `/index.php` (front-controller behavior), proxies `/io/` (WebSocket upgrade) to `WS_PROXY_HOST`, and sends `*.php` to `FPM_HOST`.
- Dockerfile defaults are `WS_PROXY_HOST=http://php:5343` and `FPM_HOST=php:9000`; compose overrides the proxy to port **5342**. Treat compose as the runtime truth and don't "fix" the mismatch blindly.
- Compose bind-mounts the repo root to `/var/www/html` and the parent directory to `/var/www`. The README workflow assumes the compose file is copied into a project's public directory, which then becomes the docroot.

## Tooling constraints

- **Do not use PowerShell/pwsh to read, write, or transform text with non-ASCII characters.** pwsh mangles UTF-8 (especially Chinese) output and file contents. Use Node.js (`node -e`, or a small `.mjs` script) for encoding-sensitive work; dedicated file-edit tools are fine for plain edits.
- **Package manager is yarn v4 (Berry), never npm.** Do not run `npm install`, `npm run`, or commit `package-lock.json`; use `yarn` / `yarn <script>` and `yarn.lock`. No Node project exists in this branch yet — apply this to any tooling added later.

## Notes

- `README.md` is user-facing Docker Hub usage (Chinese, legacy `docker-compose` command), not developer documentation. Prefer `docker-compose.yml`/`Dockerfile` over README claims.
- `caddy_files/` is untracked local leftover from Caddy branches and is not used on this branch.
