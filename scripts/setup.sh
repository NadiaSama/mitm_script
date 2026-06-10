#!/usr/bin/env bash
# setup.sh — 一次性初始化脚本（Ubuntu 24.04）
# 作用：安装 mitmproxy、生成 CA 证书、注入系统信任、配置 Node.js 环境变量
# 用法：bash setup.sh

set -euo pipefail

PROXY_PORT=8080
CA_INSTALL_NAME="mitmproxy-local-ca"
PROFILE_FILE="$HOME/.bashrc"   # 若用 zsh 改为 ~/.zshrc

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
info()  { echo -e "${GREEN}[+]${NC} $*"; }
warn()  { echo -e "${YELLOW}[!]${NC} $*"; }
error() { echo -e "${RED}[x]${NC} $*"; exit 1; }

# ── 1. 安装 mitmproxy ────────────────────────────────────────────────────────
info "安装 mitmproxy..."
if command -v mitmproxy &>/dev/null; then
    warn "mitmproxy 已存在：$(mitmproxy --version 2>&1 | head -1)，跳过安装"
else
    sudo apt-get update -qq
    sudo apt-get install -y -qq pipx python3
    pipx ensurepath
    export PATH="$PATH:$HOME/.local/bin"
    pipx install mitmproxy
    info "mitmproxy 安装完成：$(mitmproxy --version 2>&1 | head -1)"
fi

# ── 1b. 安装 gost（HTTP→SOCKS5 桥接，供 start-proxy.sh 的 socks5 上游使用） ────
# mitmproxy 的 upstream 只支持 http(s)，不支持 socks5；需要 socks5 上游时，
# start-proxy.sh 会用 gost 起一个 HTTP→SOCKS5 桥接。这里预装好。
GOST_VERSION="3.2.6"
info "安装 gost（SOCKS5 桥接用）..."
if command -v gost &>/dev/null; then
    warn "gost 已存在：$(gost -V 2>&1 | head -1)，跳过安装"
else
    case "$(uname -m)" in
        x86_64|amd64)  GOST_ARCH="amd64" ;;
        aarch64|arm64) GOST_ARCH="arm64" ;;
        *) error "未知架构 $(uname -m)，请手动安装 gost：https://github.com/go-gost/gost/releases" ;;
    esac
    GOST_URL="https://github.com/go-gost/gost/releases/download/v${GOST_VERSION}/gost_${GOST_VERSION}_linux_${GOST_ARCH}.tar.gz"
    TMP_GOST="$(mktemp -d)"
    info "下载 gost v${GOST_VERSION}（${GOST_ARCH}）..."
    curl -sL --max-time 120 -o "$TMP_GOST/gost.tar.gz" "$GOST_URL"
    tar xzf "$TMP_GOST/gost.tar.gz" -C "$TMP_GOST" gost
    sudo install -m755 "$TMP_GOST/gost" /usr/local/bin/gost
    rm -rf "$TMP_GOST"
    info "gost 安装完成：$(gost -V 2>&1 | head -1)"
fi

# ── 2. 生成 mitmproxy CA 证书（启动一次即可生成） ────────────────────────────
CA_DIR="$HOME/.mitmproxy"
CA_PEM="$CA_DIR/mitmproxy-ca-cert.pem"

if [ ! -f "$CA_PEM" ]; then
    info "首次运行，生成 mitmproxy CA 证书..."
    mitmdump --listen-port "$PROXY_PORT" &
    MITM_PID=$!
    sleep 3
    kill "$MITM_PID" 2>/dev/null || true
    wait "$MITM_PID" 2>/dev/null || true
fi

[ -f "$CA_PEM" ] || error "CA 证书生成失败，文件不存在：$CA_PEM"
info "CA 证书路径：$CA_PEM"

# ── 3. 将 CA 注入系统信任区（Go 二进制 / curl / wget 等） ────────────────────
info "将 CA 注入系统信任区（for Go binaries）..."
sudo cp "$CA_PEM" "/usr/local/share/ca-certificates/${CA_INSTALL_NAME}.crt"
sudo update-ca-certificates
info "系统 CA 更新完成"

# ── 4. 配置 Node.js 信任（写入 shell profile） ───────────────────────────────
MARKER="# >>> mitmproxy NODE_EXTRA_CA_CERTS <<<"
if grep -q "$MARKER" "$PROFILE_FILE" 2>/dev/null; then
    warn "NODE_EXTRA_CA_CERTS 已在 $PROFILE_FILE 中配置，跳过"
else
    info "写入 NODE_EXTRA_CA_CERTS 到 $PROFILE_FILE..."
    cat >> "$PROFILE_FILE" <<EOF

$MARKER
export NODE_EXTRA_CA_CERTS="$CA_PEM"
# >>> end mitmproxy <<<
EOF
    info "已写入，当前 shell 立即生效："
    export NODE_EXTRA_CA_CERTS="$CA_PEM"
fi

# ── 5. 验证 ────────────────────────────────────────────────────────────────
# 注意：ca-certificates.crt 只拼接 PEM 证书块，不含文件名/别名明文，
# 直接 grep "mitmproxy" 会误报失败，因此按证书指纹真正比对。
info "验证系统 CA 是否包含 mitmproxy 证书..."
CA_FP=$(openssl x509 -in "$CA_PEM" -noout -fingerprint -sha1 2>/dev/null | sed 's/.*=//')
if openssl crl2pkcs7 -nocrl -certfile /etc/ssl/certs/ca-certificates.crt 2>/dev/null \
     | openssl pkcs7 -print_certs -noout -fingerprint -sha1 2>/dev/null \
     | grep -qiF "$CA_FP"; then
    info "系统 CA 注入成功（指纹匹配：$CA_FP）"
else
    warn "未在系统信任库中找到 mitmproxy CA，请检查 update-ca-certificates 输出"
fi

echo ""
echo "=========================================================="
echo "  Setup 完成！"
echo ""
echo "  下一步："
echo "    1. 启动代理：  bash start-proxy.sh"
echo "       socks5 上游：bash start-proxy.sh start socks5://127.0.0.1:40000"
echo "    2. 运行程序：  bash run-with-proxy.sh <你的命令>"
echo "       示例：      bash run-with-proxy.sh claude"
echo "       示例：      bash run-with-proxy.sh ./my-go-binary"
echo "=========================================================="
