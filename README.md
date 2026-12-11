# PHP Docker

[![dockeri.co](https://dockeri.co/image/mmhk/php-docker)](https://hub.docker.com/r/mmhk/php-docker)

![GitHub](https://img.shields.io/github/license/mmhk/mmfm)

适用于容器化的PHP执行环境, 集成 `nginx` web server

### 已安装扩展

|||
|-|-|
|composer||
|gd||
|memcached||
|gettext||
|imagick||
|mcrypt||
|mysqli||
|redis||
|pdo_mysql||
|opcache||
|exif||
|bcmath||
|soap||
|sockets||
|timezonedb||
|zip||
|snmp||
|bz2||


### 镜像标签

| 标签 | 说明 |
|-|-|
| `8-fpm` | PHP 8 FPM 运行环境 |
| `nginx-ws-fpm` | `nginx` + WebSocket 代理 + 反向代理到 FPM |

### RUN

```
cd [你的项目public目录]
wget "https://raw.githubusercontent.com/MMHK/php-docker/nginx-ws-fpm/docker-compose.yml"
docker compose up -d nginx
```

> 旧版 `docker-compose` (v1) 仍可使用, 但推荐 `docker compose` (v2)。

### 环境变量

| 变量 | 默认值 | 说明 |
|-|-|-|
| `WS_PROXY_HOST` | `http://php:5343` | WebSocket 代理目标, compose 中覆盖为 `http://php:5342` |
| `FPM_HOST` | `php:9000` | FPM 上游地址 |
| `WWW_UID` / `WWW_GID` | `1000` | 容器内 `www` 用户 UID/GID, 与宿主机保持一致避免文件权限问题 |

### 构建镜像

`docker-compose.yml` 内置 `build-img` service, 从本仓库 `Dockerfile` 构建 `mmhk/php-docker:nginx-ws-fpm`, 并声明 `linux/amd64` + `linux/arm64` 双架构。

```
# 构建当前平台并载入本机 (nginx service 用的就是这个镜像)
docker compose build build-img

# 手动发布双架构 manifest
docker buildx build --platform linux/amd64,linux/arm64 \
  -t mmhk/php-docker:nginx-ws-fpm --push .
```

> 推送 `nginx-ws-fpm` 分支时, `.github/workflows/docker-publish.yml` 会自动构建双架构并推送 (`nginx-ws-fpm` + `nginx-ws-fpm-<sha>` 两个 tag)。
> 多架构镜像无法直接 `--load` 到本机, 除非启用 containerd image store。
> `Dockerfile` 分两阶段: `validate` 阶段会先 `nginx -t` 校验模板, 配置有错就直接构建失败。