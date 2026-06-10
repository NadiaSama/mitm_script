# MITM Proxy 脚本说明

使用 mitmproxy 拦截并记录 HTTPS 流量，支持 Node.js 和 Go 编译的二进制文件，可选转发到上游代理。

## 快速开始

```bash
# 第一步：初始化（只需运行一次）
bash setup.sh

# 第二步：启动代理
bash start-proxy.sh start

# 第三步：通过代理运行目标程序
bash run-with-proxy.sh claude
bash run-with-proxy.sh ./my-go-binary
```

## 脚本说明

### `setup.sh` — 一次性初始化

安装 mitmproxy 并配置证书信任，需要 sudo 权限。

**执行内容：**
1. 通过 `pipx` 安装 mitmproxy
2. 首次启动生成 CA 证书（`~/.mitmproxy/mitmproxy-ca-cert.pem`）
3. 将 CA 证书注入系统信任区（`update-ca-certificates`），供 Go 二进制使用
4. 在 `~/.bashrc` 中写入 `NODE_EXTRA_CA_CERTS`，供 Node.js 使用

---

### `start-proxy.sh` — 启动 / 停止代理

后台运行 `mitmdump`，持续将流量写入文件，无需 Web UI 或浏览器。

```bash
bash start-proxy.sh start                           # 纯记录模式
bash start-proxy.sh start http://upstream:3128      # 记录 + 转发到上游代理
bash start-proxy.sh stop                            # 停止
bash start-proxy.sh status                          # 查看运行状态
bash start-proxy.sh replay                          # 启动 mitmweb 回放流量文件
```

**环境变量：**

| 变量 | 默认值 | 说明 |
|------|--------|------|
| `MITM_PORT` | `8080` | 本地监听端口 |
| `MITM_FLOW_FILE` | `../mitm-flows.mitm` | 流量文件保存路径 |
| `MITM_WEB_PORT` | `8081` | 回放时 Web UI 端口 |

**回放流量（事后分析，WSL2 本地）：**

```bash
bash start-proxy.sh replay
# WSL2 自动转发 localhost，直接在 Windows 浏览器打开：
#   http://127.0.0.1:8081
# 无需 SSH 端口转发。
# 过滤 Anthropic 请求：~d api.anthropic.com
```

> 个别 WSL 未开 localhost 转发时，改用 WSL 的 IP 访问：
> `hostname -I` 取第一个 IP，浏览器打开 `http://<WSL_IP>:8081`。

---

### `run-with-proxy.sh` — 通用代理 Wrapper

为目标程序注入所有必要的代理环境变量，同时兼容 Node.js 和 Go 二进制。

```bash
bash run-with-proxy.sh <命令> [参数...]

# 示例
bash run-with-proxy.sh claude
bash run-with-proxy.sh ./my-go-binary --flag value
bash run-with-proxy.sh node app.js
```

**注入的环境变量：**

| 变量 | 作用 |
|------|------|
| `HTTP_PROXY` / `HTTPS_PROXY` / `ALL_PROXY` | 通用代理（大小写各一份） |
| `NODE_EXTRA_CA_CERTS` | Node.js 信任 mitmproxy CA |
| `SSL_CERT_FILE` | Go 二进制读取系统 CA（含 mitmproxy CA） |

## 证书说明

mitmproxy 作为中间人需要用自签 CA 对流量重新签名。不同运行时的信任方式不同：

- **Go 二进制**：读取系统 CA（`/etc/ssl/certs/ca-certificates.crt`），`setup.sh` 已注入
- **Node.js**：不读系统 CA，通过 `NODE_EXTRA_CA_CERTS` 单独注入
