# dsh-plus-relay-deploy

[`dsh-plus-relay`](https://github.com/lvyueyang/dsh-plus-relay) 的部署仓库：只含**编排与配置**，不含应用源码。

生产与自托管都用这一份：拉取本仓库 → 填 `.env` → `docker compose up -d`。

## 它包含什么

| 文件 | 作用 |
|---|---|
| `docker-compose.yml` | 两个 service：`app`（relay 应用，镜像来自 GHCR）与 `frps`（隧道数据面） |
| `.env.example` | 变量模板，标注了哪些必填 |
| `frps/frps.toml` | frps 配置（vhost 与接入端口、钩子注册、TLS 强制） |
| `gen-frp-tls.sh` | 生成 frps 的自签 TLS 证书 |

**不含** `Dockerfile` —— 镜像由 [`dsh-plus-relay`](https://github.com/lvyueyang/dsh-plus-relay) 的 CI 在打 tag 时构建并推送到 GHCR。

## 快速开始

```bash
git clone https://github.com/lvyueyang/dsh-plus-relay-deploy.git
cd dsh-plus-relay-deploy

cp .env.example .env
# 编辑 .env：RELAY_VERSION / JWT_SECRET / FRP_AUTH_TOKEN / FRP_HOOK_SECRET 是必填
# 生成密钥：openssl rand -hex 32

./gen-frp-tls.sh ./.volumes/frp-tls "$RELAY_PUBLIC_HOST"
docker compose up -d
```

启动后 relay 监听宿主 `APP_PORT`（默认 3000），首次访问 `/admin` 会引导到初始化页创建管理员。

> 证书脚本没有可执行位时（Windows clone 常见），改用 `sh gen-frp-tls.sh ./.volumes/frp-tls "$RELAY_PUBLIC_HOST"`。

## 拓扑

```
公网 443 → 边缘反代（唯一域名）
           ├─ /~!frp（仅 WS 升级，精确匹配）→ frps:7443
           └─ 其余 → app:3000（/d/<设备ID>/ 先过 relay 认证，再转 frps vhost）
```

- **宿主只暴露 `APP_PORT`**；frps 的 7443 额外绑到 **loopback**（`127.0.0.1:7443`），仅供宿主上的边缘反代转发 `/~!frp`；vhost 的 8080 只在 compose 网络内可达。
- 设备访问走 `/d/<设备ID>/` 路径前缀，不需要额外域名或泛域名证书。

## 边缘反代要点

对外只暴露 443，且 **relay 主域名下的路径不需要任何认证例外**。`/~!frp`（frpc 接入）必须精确匹配 + 仅放行 WS 升级：

```nginx
map $http_upgrade $connection_upgrade { default upgrade; '' close; }

server {
  listen 443 ssl;
  server_name relay.example.com;

  # frpc 接入：必须绕过 app 直连 frps。app **不认识**这个路径（它会落进 404），
  # 所以这里指向 frps 的接入端口 7443。
  location = /~!frp {
    if ($http_upgrade = "") { return 404; }
    proxy_pass http://127.0.0.1:7443;
    proxy_http_version 1.1;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection $connection_upgrade;
    proxy_set_header Host $host;
    proxy_buffering off;
    proxy_read_timeout 3600s;
  }

  location / {
    proxy_pass http://127.0.0.1:3000;
    proxy_http_version 1.1;
    proxy_set_header Host $host;                 # DSH 的 cookie 绑定 authority
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection $connection_upgrade;
    proxy_buffering off;                          # SSE / 大文件流式
    proxy_read_timeout 3600s;
  }
}
```

> ⚠️ **`/~!frp` 必须指向 frps，不能指向 app**。这是 frp 的固定接入路径，
> 应用侧没有（也不该有）任何处理逻辑——指错的表现是 frpc 一直 `connect to server error`。
>
> 因此反代与 frps 之间需要有通路：compose 里 frps 的 7443 只 `expose` 不 `ports`，
> 若反代跑在**宿主**上，需要先把它映射出来。两种做法：
>
> 1. 反代与 frps 同机同网络（推荐）：把 compose 的 7443 映射到宿主 loopback，
>    即 `ports: ["127.0.0.1:7443:7443"]`，再按上面写 `proxy_pass http://127.0.0.1:7443`。
> 2. 反代本身跑在容器里并加入本 compose 网络：直接 `proxy_pass http://frps:7443`，无需映射。
>
> **不要**把 7443 直接 `ports` 到 `0.0.0.0`。它只接受持有 `auth.token` 的 frpc，
> 但仍应留在 loopback 或容器网络内。

## 备份

只需备份 `./.volumes/`：

- `app/` —— SQLite 数据库、上传文件、日志
- `frp-tls/` —— frps 证书与 CA 私钥（丢失后所有目标机需重新取配置）

## 升级

```bash
# 1. 改 .env 里的 RELAY_VERSION
docker compose pull
docker compose up -d
```

数据库迁移由应用启动时自动执行（fail-fast：迁移失败即启动失败，由健康检查捕获）。

## 已知限制

- 同机多 DSH 实例只有**先接入**的那个能被访问（代理名固定为 `d-<deviceId>`）。
- 管理端「立即断开」是清空在线状态（下次请求 503），不是物理断连；要阻止重连应吊销设备。
- 技术细节与实测依据见 [dsh-plus-relay 的 docs/08](https://github.com/lvyueyang/dsh-plus-relay/blob/main/docs/08-frp-数据面方案.md)。
## 本地开发（只起隧道数据面）

本仓库除了生产部署，也提供**开发用 frps**。完整开发流程分三个仓库：

```bash
# 1. 数据面（本仓库）—— 前台运行，日志打在这个终端
./scripts/dev-frps.sh

# 2. relay 应用（另开终端，dsh-plus-relay 仓库）
cd ../dsh-plus-relay && pnpm dev          # http://127.0.0.1:7788
pnpm dev:seed                              # 造一台已绑定设备，打印 deviceKey

# 3. 目标机插件（dsh-plus-plugin 仓库）
cd ../dsh-plus-plugin && npm run build     # 桌面 app 通过 link: 指向本目录，重建即生效
```

`dev-frps.sh` 首次运行会自动下载 frps 二进制并生成本地证书；端口与生产一致
（7443 接入 / 8080 vhost），因此插件与 relay 的配置无需特判。

**结束**：两个进程都在前台，各自终端按 `Ctrl+C` 即可。frps 用 `exec` 接管终端，
不存在后台守护进程，也没有 pid 文件要清理。

| 参数 | 作用 |
|---|---|
| 无 | 前台启动（Ctrl+C 结束） |
| `--download` | 只下载二进制与证书，不启动 |

**为什么 frps 跑在宿主而不是容器**：relay 的 Vite dev server 只监听
`127.0.0.1:7788`，容器访问宿主时源地址是宿主网卡，会被钩子的来源校验拒掉
（实测症状：frpc 反复报 `send Login request to plugin error`）。同宿主时钩子走
loopback，天然通过。

| 项 | 开发默认值 | 说明 |
|---|---|---|
| `FRP_AUTH_TOKEN` | `dev-token` | 需与 relay 的 `app/.env` 一致 |
| `FRP_HOOK_SECRET` | `dev-hook-secret` | 同上 |
| `RELAY_DEV_PORT` | `7788` | 钩子回调的 relay 端口 |

只调 relay 页面时**不需要**起 frps。