#!/usr/bin/env bash
# start-proxy.sh — 启动 / 停止 mitmproxy（无头记录 + 上游转发模式）
#
# 用法：
#   bash start-proxy.sh start [upstream_proxy_url]  # 启动后台，可选上游代理
#   bash start-proxy.sh stop                        # 停止
#   bash start-proxy.sh status                      # 查看状态
#   bash start-proxy.sh replay                      # 用 mitmweb 回放已记录的流量
#   bash start-proxy.sh export [输出文件]           # 导出流量为 JSON（每行一条）
#
# 示例：
#   bash start-proxy.sh start                              # 纯记录，不转发
#   bash start-proxy.sh start http://corp-proxy:3128       # 记录并转发到 HTTP 上游
#   bash start-proxy.sh start socks5://127.0.0.1:40000     # 转发到 SOCKS5 上游（自动起 gost 桥接）
#   MITM_PORT=9090 bash start-proxy.sh start               # 自定义监听端口
#   bash start-proxy.sh export                             # 导出到 ../mitm-flows.json
#   bash start-proxy.sh export /tmp/flows.json             # 导出到指定文件
#
# 环境变量：
#   MITM_PORT          本地监听端口（默认 8080）
#   MITM_FLOW_FILE     流量保存路径（默认 ./mitm-flows.mitm）
#   MITM_BRIDGE_PORT   SOCKS5 桥接的本地 HTTP 端口（默认 8082，仅 socks5 上游时用）
#
# 说明：mitmproxy 的 upstream 只支持 http(s)，不支持 socks5。传入 socks5:// 上游时，
#       脚本会自动用 gost 起一个 “HTTP→SOCKS5” 桥接，再让 mitmdump 指向该桥。
#       需预装 gost：https://github.com/go-gost/gost

set -euo pipefail

# 清空继承自当前 shell 的代理环境变量。
# mitmproxy 通过 --mode upstream 显式指定上游，不应再受这些变量影响：
#   1. 防自环：若残留 http_proxy 指向 mitmproxy 自身，会导致出站连接死循环
#   2. 防冲突：避免 Python 运行时 / 底层库读取环境变量造成双重代理
unset http_proxy https_proxy all_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY

PROXY_PORT="${MITM_PORT:-8080}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
FLOW_FILE="${MITM_FLOW_FILE:-$SCRIPT_DIR/../mitm-flows.mitm}"
PID_FILE="/tmp/mitmproxy.pid"
LOG_FILE="/tmp/mitmproxy.log"

# SOCKS5 桥接（gost）相关
BRIDGE_PORT="${MITM_BRIDGE_PORT:-8082}"
BRIDGE_PID_FILE="/tmp/mitm-gost-bridge.pid"
BRIDGE_LOG="/tmp/mitm-gost-bridge.log"

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; NC='\033[0m'
info()  { echo -e "${GREEN}[+]${NC} $*"; }
warn()  { echo -e "${YELLOW}[!]${NC} $*"; }
error() { echo -e "${RED}[x]${NC} $*"; exit 1; }

is_running() {
    [ -f "$PID_FILE" ] && kill -0 "$(cat "$PID_FILE")" 2>/dev/null
}

bridge_running() {
    [ -f "$BRIDGE_PID_FILE" ] && kill -0 "$(cat "$BRIDGE_PID_FILE")" 2>/dev/null
}

cmd="${1:-start}"

case "$cmd" in
# ── 启动（后台无头模式，记录流量，可选转发上游）────────────────────────────
start)
    UPSTREAM="${2:-}"

    if is_running; then
        warn "mitmproxy 已在运行（PID $(cat "$PID_FILE")），跳过"
        echo "  代理      : http://127.0.0.1:${PROXY_PORT}"
        echo "  流量文件  : $FLOW_FILE"
        exit 0
    fi

    # 构建 mitmdump 参数
    ARGS=(
        --listen-port "$PROXY_PORT"
        --save-stream-file "$FLOW_FILE"   # 持续追加写入流量文件
        --flow-detail 2                   # 记录详情级别（0-4，2 含 headers+body 摘要）
        --quiet                           # 不输出每条请求到 stdout
    )

    UPSTREAM_DISPLAY=""
    if [ -n "$UPSTREAM" ]; then
        case "$UPSTREAM" in
            socks5://*|socks5h://*|socks://*)
                # mitmproxy 的 upstream 不支持 socks5，自动起 gost 做 HTTP→SOCKS5 桥接
                command -v gost >/dev/null 2>&1 || error \
                    "需要 gost 做 SOCKS5 桥接，但未安装。\n  请先运行：bash setup.sh （会自动安装 gost）"
                if bridge_running; then
                    warn "gost 桥接已在运行（PID $(cat "$BRIDGE_PID_FILE")），复用"
                else
                    info "SOCKS5 上游：$UPSTREAM —— 启动 gost 桥接 HTTP(127.0.0.1:${BRIDGE_PORT}) → $UPSTREAM"
                    nohup gost -L "http://127.0.0.1:${BRIDGE_PORT}" -F "$UPSTREAM" >> "$BRIDGE_LOG" 2>&1 &
                    echo $! > "$BRIDGE_PID_FILE"
                    sleep 1
                    bridge_running || error "gost 桥接启动失败，查看日志：cat $BRIDGE_LOG"
                fi
                ARGS+=(--mode "upstream:http://127.0.0.1:${BRIDGE_PORT}")
                UPSTREAM_DISPLAY="$UPSTREAM（经 gost 桥接 127.0.0.1:${BRIDGE_PORT}）"
                ;;
            *)
                # http:// / https:// 上游：mitmproxy 原生支持，直接转发，不启动 gost
                ARGS+=(--mode "upstream:${UPSTREAM}")
                UPSTREAM_DISPLAY="$UPSTREAM"
                ;;
        esac
        info "上游代理：$UPSTREAM_DISPLAY"
    else
        info "纯记录模式（无上游转发）"
    fi

    info "启动 mitmdump（后台）..."
    nohup mitmdump "${ARGS[@]}" >> "$LOG_FILE" 2>&1 &
    echo $! > "$PID_FILE"
    sleep 2

    if is_running; then
        info "mitmproxy 已启动"
        echo ""
        echo "  PID       : $(cat "$PID_FILE")"
        echo "  监听      : http://127.0.0.1:${PROXY_PORT}"
        echo "  流量文件  : $FLOW_FILE"
        echo "  日志      : $LOG_FILE"
        [ -n "$UPSTREAM" ] && echo "  上游代理  : $UPSTREAM_DISPLAY"
        echo ""
        echo "  查看实时日志 : tail -f $LOG_FILE"
        echo "  回放分析    : bash $0 replay"
    else
        error "启动失败，查看日志：cat $LOG_FILE"
    fi
    ;;

# ── 回放：用 mitmweb 加载已记录的流量文件（WSL2 本地，浏览器在 Windows）──────
replay)
    [ -f "$FLOW_FILE" ] || error "流量文件不存在：$FLOW_FILE"
    REPLAY_WEB_PORT="${MITM_WEB_PORT:-8081}"
    REPLAY_WEB_PASSWORD="${MITM_WEB_PASSWORD:-mitm123}"
    WSL_IP="$(hostname -I | awk '{print $1}')"   # 运行时探测，重启后会变
    info "启动 mitmweb 回放：$FLOW_FILE"
    echo ""
    echo "  在 Windows 浏览器打开（推荐，直连 WSL IP，免手输密码）："
    echo "    http://${WSL_IP}:${REPLAY_WEB_PORT}/?token=${REPLAY_WEB_PASSWORD}"
    echo ""
    echo "  说明：本机为 WSL2 NAT + Tailscale，Windows 的 localhost 转发不可用，"
    echo "        所以 http://127.0.0.1:${REPLAY_WEB_PORT} 打不开，必须用上面的 WSL IP。"
    echo "        登录密码：${REPLAY_WEB_PASSWORD}"
    echo ""
    echo "  过滤 Anthropic 请求：在顶部过滤框输入  ~d api.anthropic.com"
    echo "  Ctrl+C 退出回放"
    echo ""
    # --no-server            仅离线回放文件，不再起代理（不影响正在运行的抓包代理）
    # --web-host 0.0.0.0      绑全网卡：WSL2 的 localhost 转发对纯 127.0.0.1 绑定
    #                         有时连不通（Windows 侧报 ERR_EMPTY_RESPONSE），绑 0.0.0.0 才稳
    # --set web_password=..   mitmweb 12.x 强制鉴权，后台启动时 token 打印不出来，
    #                         固定密码后才能从浏览器登录（默认 mitm123，可用 MITM_WEB_PASSWORD 覆盖）
    # --no-web-open-browser   WSL 内无图形浏览器，禁止 mitmweb 尝试自动弹窗
    mitmweb \
        --no-server \
        --rfile "$FLOW_FILE" \
        --web-port "$REPLAY_WEB_PORT" \
        --web-host 0.0.0.0 \
        --set web_password="$REPLAY_WEB_PASSWORD" \
        --no-web-open-browser
    ;;

# ── 导出：把流量文件转成 JSON（每行一条流量，便于 jq / 脚本分析）──────────────
export)
    [ -f "$FLOW_FILE" ] || error "流量文件不存在：$FLOW_FILE"
    OUT_FILE="${2:-$SCRIPT_DIR/../mitm-flows.json}"

    # 把 addon 写到临时文件，避免 case 内进程替换的引号问题
    ADDON="$(mktemp /tmp/mitm-export.XXXXXX.py)"
    trap 'rm -f "$ADDON"' EXIT
    cat > "$ADDON" <<'PY'
import json
from mitmproxy import ctx

def response(flow):
    ctx.log.info(json.dumps({
        "url":          flow.request.pretty_url,
        "method":       flow.request.method,
        "req_headers":  dict(flow.request.headers),
        "req_body":     flow.request.get_text(strict=False),
        "status":       flow.response.status_code,
        "resp_headers": dict(flow.response.headers),
        "resp_body":    flow.response.get_text(strict=False),
    }, ensure_ascii=False))
PY

    info "导出流量为 JSON：$FLOW_FILE -> $OUT_FILE"
    # -n 不开代理、-r 读文件、-q 静音 mitmproxy 自身日志，仅保留 addon 的 JSON 输出
    mitmdump -nq -r "$FLOW_FILE" -s "$ADDON" > "$OUT_FILE"

    COUNT="$(wc -l < "$OUT_FILE" | tr -d ' ')"
    info "导出完成：$COUNT 条流量"
    echo "  输出文件 : $OUT_FILE"
    echo ""
    echo "  常用分析示例："
    echo "    只看 Anthropic 请求 : jq 'select(.url|test(\"anthropic\"))' $OUT_FILE"
    echo "    列出所有 URL        : jq -r .url $OUT_FILE"
    echo "    看请求 header       : jq .req_headers $OUT_FILE"
    ;;

# ── 停止 ────────────────────────────────────────────────────────────────────
stop)
    if is_running; then
        kill "$(cat "$PID_FILE")"
        rm -f "$PID_FILE"
        info "mitmproxy 已停止"
        echo "  流量文件保留在：$FLOW_FILE"
    else
        warn "mitmproxy 未在运行"
    fi
    # 连带停掉 gost 桥接（若有）
    if bridge_running; then
        kill "$(cat "$BRIDGE_PID_FILE")" 2>/dev/null || true
        rm -f "$BRIDGE_PID_FILE"
        info "gost 桥接已停止"
    fi
    ;;

# ── 状态 ────────────────────────────────────────────────────────────────────
status)
    if is_running; then
        info "mitmproxy 运行中（PID $(cat "$PID_FILE")）"
        echo "  代理     : http://127.0.0.1:${PROXY_PORT}"
        echo "  流量文件 : $FLOW_FILE"
        [ -f "$FLOW_FILE" ] && echo "  文件大小 : $(du -sh "$FLOW_FILE" | cut -f1)"
    else
        warn "mitmproxy 未运行"
    fi
    if bridge_running; then
        info "gost 桥接运行中（PID $(cat "$BRIDGE_PID_FILE")）"
        echo "  桥接     : http://127.0.0.1:${BRIDGE_PORT} → SOCKS5"
    fi
    ;;

*)
    echo "用法: $0 [start [upstream_url] | stop | status | replay | export [out.json]]"
    exit 1
    ;;
esac
