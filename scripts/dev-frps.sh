#!/bin/sh
# 开发用 frps：给本地跑 relay 时提供隧道数据面。
#
# 用法：
#   ./scripts/dev-frps.sh            前台启动（Ctrl+C 结束）
#   ./scripts/dev-frps.sh --download 只下载二进制与证书，不启动
#
# ## 前台运行，不起后台守护
#
# 开发环境没必要守护：你要看着日志、随时 Ctrl+C、改完重启。后台 + pid 文件那套
# 会在强杀后留残留、还得记着单独 stop，收益为零。
# 因此这里用 `exec` 让 frps 直接接管当前终端——Ctrl+C 直达 frps，
# 它收到 SIGINT 正常退出，不会留下孤儿进程。
#
# ## 端口
#
#   7443  frpc 接入（绑 127.0.0.1）
#   8080  vhost，relay 连它
#   7500  管理端口，仅本机
#
# ## 为什么跑在宿主而不是容器
#
# relay 的 dev server（Vite）只监听 127.0.0.1:7788。frps 的钩子要回调 relay，
# 而容器访问宿主时源地址是**宿主网卡**而非 loopback，会被钩子的来源校验拒掉，
# 症状是 frpc 反复报 `send Login request to plugin error`（实测过）。
# frps 与 relay 同在宿主时钩子走 127.0.0.1，来源是 loopback，天然通过。
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
VOL="$ROOT/.volumes"
BIN="$VOL/frp-bin/frps"
TLS_DIR="$VOL/frp-tls"
CFG="$VOL/frps-dev.toml"

FRP_VERSION=${FRP_VERSION:-0.71.1}
FRP_AUTH_TOKEN=${FRP_AUTH_TOKEN:-dev-token}
FRP_HOOK_SECRET=${FRP_HOOK_SECRET:-dev-hook-secret}
RELAY_DEV_PORT=${RELAY_DEV_PORT:-7788}

# 拼 frp release 的资产名（darwin_arm64 / linux_amd64 之类）
detect_platform() {
  os=$(uname -s | tr '[:upper:]' '[:lower:]')
  arch=$(uname -m)
  case "$arch" in
    arm64|aarch64) arch=arm64 ;;
    x86_64|amd64) arch=amd64 ;;
    *) echo "不支持的架构：$arch" >&2; exit 1 ;;
  esac
  case "$os" in
    darwin|linux) echo "${os}_${arch}" ;;
    *) echo "不支持的平台：$os" >&2; exit 1 ;;
  esac
}

ensure_binary() {
  [ -x "$BIN" ] && return 0
  platform=$(detect_platform)
  pkg="frp_${FRP_VERSION}_${platform}"
  mkdir -p "$VOL/frp-bin"
  echo "下载 frps v${FRP_VERSION} (${platform}) …"
  tmp="$VOL/frp-bin/${pkg}.tar.gz"
  url="https://github.com/fatedier/frp/releases/download/v${FRP_VERSION}/${pkg}.tar.gz"
  # GitHub 直连失败时退镜像；下载失败必须显式报错，不能留半个 tar。
  if ! curl -fsSL --connect-timeout 10 --max-time 300 -o "$tmp" "$url"; then
    echo "  GitHub 直连失败，尝试镜像 …" >&2
    if ! curl -fsSL --connect-timeout 10 --max-time 300 -o "$tmp" "https://ghfast.top/${url}"; then
      echo "✗ 下载 frps 失败。可手动放置二进制到：$BIN" >&2
      rm -f "$tmp"
      exit 1
    fi
  fi
  tar -xzf "$tmp" -C "$VOL/frp-bin"
  mv "$VOL/frp-bin/${pkg}/frps" "$BIN"
  chmod 755 "$BIN"
  rm -rf "$VOL/frp-bin/${pkg}" "$tmp"
  echo "  ✓ $BIN"
}

ensure_certs() {
  [ -f "$TLS_DIR/frps.crt" ] && return 0
  echo "生成开发用自签证书 → $TLS_DIR"
  "$ROOT/gen-frp-tls.sh" "$TLS_DIR" "127.0.0.1" >/dev/null
}

# 渲染宿主配置：钩子指向 127.0.0.1，证书路径换成本地绝对路径。
render_config() {
  sed \
    -e "s|addr = \"host.docker.internal:${RELAY_DEV_PORT}\"|addr = \"127.0.0.1:${RELAY_DEV_PORT}\"|" \
    -e "s|/etc/frp/tls/|$TLS_DIR/|g" \
    "$ROOT/frps/dev.toml" > "$CFG"
}

ensure_binary
ensure_certs
render_config

if [ "${1:-}" = "--download" ]; then
  echo "✓ 二进制与证书已就绪（未启动）"
  exit 0
fi

echo "frps v${FRP_VERSION} 启动中…（Ctrl+C 结束）"
echo "  frpc 接入  127.0.0.1:7443"
echo "  vhost      127.0.0.1:8080"
echo "  钩子回调   127.0.0.1:${RELAY_DEV_PORT}"
echo "  token      $FRP_AUTH_TOKEN"
echo "  hook 密钥  $FRP_HOOK_SECRET"
echo

# exec：frps 直接接管终端，Ctrl+C 收到 SIGINT 正常退出，不留孤儿进程。
exec env FRP_AUTH_TOKEN="$FRP_AUTH_TOKEN" FRP_HOOK_SECRET="$FRP_HOOK_SECRET" \
  "$BIN" -c "$CFG"
