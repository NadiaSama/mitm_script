#!/usr/bin/env bash
# run-with-proxy.sh — 通用代理 wrapper
# 同时处理 Node.js 和 Go 编译的二进制
#
# 用法：
#   bash run-with-proxy.sh claude
#   bash run-with-proxy.sh ./my-go-binary --some-flag
#   bash run-with-proxy.sh node app.js

set -euo pipefail

PROXY_PORT="${MITM_PORT:-8080}"
CA_PEM="$HOME/.mitmproxy/mitmproxy-ca-cert.pem"
PID_FILE="/tmp/mitmproxy.pid"

RED='\033[0;31m'; YELLOW='\033[1;33m'; GREEN='\033[0;32m'; NC='\033[0m'
info()  { echo -e "${GREEN}[+]${NC} $*"; }
warn()  { echo -e "${YELLOW}[!]${NC} $*"; }
error() { echo -e "${RED}[x]${NC} $*"; exit 1; }

# ── 前置检查 ─────────────────────────────────────────────────────────────────
[ $# -eq 0 ] && { echo "用法: $0 <命令> [参数...]"; exit 1; }

[ -f "$CA_PEM" ] || error "CA 证书不存在：$CA_PEM\n请先运行 bash setup.sh"

if ! ([ -f "$PID_FILE" ] && kill -0 "$(cat "$PID_FILE")" 2>/dev/null); then
    warn "mitmproxy 未运行，正在自动启动..."
    bash "$(dirname "$0")/start-proxy.sh" start
fi

# ── 设置代理环境变量 ──────────────────────────────────────────────────────────
#
# HTTP_PROXY / HTTPS_PROXY / ALL_PROXY
#   Node.js (undici/got/axios 等) 和 Go net/http 均会读取这些标准变量
#
# NODE_EXTRA_CA_CERTS
#   Node.js 专用：追加信任 CA，不替换内置 CA 包
#
# SSL_CERT_FILE / SSL_CERT_DIR
#   Go 在 Linux 上会读取此变量（优先于系统默认路径）
#   设为系统 CA 包（已含 mitmproxy CA）
#
PROXY_URL="http://127.0.0.1:${PROXY_PORT}"
SYSTEM_CA_BUNDLE="/etc/ssl/certs/ca-certificates.crt"

export HTTP_PROXY="$PROXY_URL"
export HTTPS_PROXY="$PROXY_URL"
export ALL_PROXY="$PROXY_URL"
export http_proxy="$PROXY_URL"   # 部分旧工具只读小写
export https_proxy="$PROXY_URL"
export all_proxy="$PROXY_URL"

# Node.js
export NODE_EXTRA_CA_CERTS="$CA_PEM"

# Go（使用系统 CA 包，其中已含 mitmproxy CA）
if [ -f "$SYSTEM_CA_BUNDLE" ]; then
    export SSL_CERT_FILE="$SYSTEM_CA_BUNDLE"
else
    warn "系统 CA 包不存在：$SYSTEM_CA_BUNDLE，Go 二进制可能 TLS 验证失败"
    warn "请先运行 bash setup.sh 以注入 CA 证书"
fi

info "代理已就绪：$PROXY_URL"
info "运行命令：$*"
echo ""

# ── 执行目标命令 ──────────────────────────────────────────────────────────────
exec "$@"
