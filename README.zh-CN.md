# agent-vpn-sandbox

**在 Docker 沙箱里运行 AI 编程代理——Claude Code、Codex CLI、Gemini CLI、GitHub Copilot CLI、OpenCode、Amp、Goose，或任何其他 CLI——沙箱通往网络的唯一出口是你自己的 VPN 服务器。** 故障即断：隧道一旦掉线，沙箱就没有网络，任何流量都不会回退到你的真实 IP 地址——IP 泄漏在这里无路可走。

[![ci](https://github.com/abdulovia/agent-vpn-sandbox/actions/workflows/ci.yml/badge.svg)](https://github.com/abdulovia/agent-vpn-sandbox/actions/workflows/ci.yml)
[![release](https://img.shields.io/github/v/release/abdulovia/agent-vpn-sandbox)](https://github.com/abdulovia/agent-vpn-sandbox/releases)
[![license](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

[English](README.md) | [Русский](README.ru.md) | 简体中文 | [Español](README.es.md)

本翻译对应 v0.2.0 版本；若 README.md 有变动，以英文版为准。

## 为什么

编程代理会执行不是你写的命令，会访问不是你选的服务。由此有两点：它不该看到项目所需之外的更多电脑内容；它使用的网络应该由你掌控。

在整台电脑上开着的 VPN 是一个会被关掉的设置，或者在重连期间发生泄漏。在这里，出口是沙箱的属性，而不是电脑的属性：

- **只有一个出口，由结构保证。** 代理的容器没有自己的出口（egress）。它与一个 sing-box 隧道共享网络命名空间，该命名空间里的一条防火墙规则不允许任何人（sing-box 本身除外）接触网卡。仅靠路由是不够的：非特权进程可以把套接字绑定到接口上直接出去。这条规则拦住了它。
- **从外部验证。** 每 30 秒，以及在任何工具启动之前，都会询问回显服务它们看到的是哪个地址。必须有两个说出你服务器的地址，且没有一个说出别的地址。否则沙箱保持无网络——检查从不打印错误的地址，因为那可能是你的真实地址。
- **DNS 走同一条路。** 每个发往 53 端口的数据包都被截获，并通过隧道经 DoH 解析。不用宿主机的解析器：没有 DNS 泄漏。
- **代理自带的沙箱照常工作。** Codex CLI 和 Claude Code 用 bubblewrap 隔离自己的命令；容器的 seccomp 配置允许它所需的用户命名空间。你同时拥有两道围栏。
- **电脑上的其他一概不可见。** 没有 capabilities，根文件系统只读，有进程数和内存的上限，项目挂载在它自己的路径上，还有每个工具各自独立、存放其状态的 home 卷。没有 Docker socket，没有钥匙串，没有其他目录。

## 工作原理

```
 你的电脑                                 Docker 的一个网络命名空间
 ┌──────────────────────────────┐         ┌───────────────────────────────────────┐
 │ agent-vpn-sandbox（启动器）    │         │ tunnel：sing-box、TUN、防火墙            │
 │   avs claude "修好测试"        │         │   防火墙：只有 sing-box 能从 eth0 发送    │
 │                     ──────────────────▶ │   经隧道走 DoH 的 DNS                    │
 │                              │         ├───────────────────────────────────────┤
 │   镜像以输入文件的哈希为标签； │         │ claude · codex · gemini · copilot      │
 │   配置档在钥匙串（或文件）里   │         │   无 capabilities · 根只读 ·           │
 │                              │         │   seccomp · 进程与内存限制               │
 └──────────────────────────────┘         └───────────────────┬───────────────────┘
                                                              │ 你的配置档里的 outbound
                                                              ▼
                                                你的 VPN 服务器  ──▶  互联网
                                     WireGuard、VLESS、Shadowsocks、Trojan、Hysteria2、……
```

启动器启动隧道，等到出口被确认，再把工具作为一次性容器在该命名空间里运行。隧道永远不会在有会话运行时被重建。最后一个会话结束时，隧道随之消失，沙箱不会留下任何在运行的东西。细节见 [docs/design.md](docs/design.md)（英文）；防护什么、不防护什么，见 [docs/threat-model.md](docs/threat-model.md)。

## 要求

- 带 Compose v2 的 Docker：macOS 上的 Docker Desktop（Apple Silicon 和 Intel）或 Linux，Linux 上的 Docker Engine，或 Docker Desktop 的 WSL2 集成。
- 宿主机上有 `jq` 和 `curl`；`git` 用于代理提交时所带的身份。
- 一个属于你的 VPN 或代理服务器，以及它的公网地址。sing-box 支持的任何一种：WireGuard、Shadowsocks、VLESS（含 REALITY）、Trojan、VMess、Hysteria2、TUIC、SSH、AnyTLS、Tor，或 SOCKS/HTTP 代理。

## 快速开始

```sh
git clone https://github.com/abdulovia/agent-vpn-sandbox.git
cd agent-vpn-sandbox
./install.sh                       # 或者：PREFIX="$HOME/.local" ./install.sh

avs doctor                         # Docker、jq、配置档、镜像：缺什么
avs profile set < exit.json        # 配置档，见下文
avs setup                           # 构建镜像，然后验证沙箱
avs login claude                    # 浏览器那一步经由隧道自己的代理
cd ~/code/my-project && avs claude  # 项目就是当前目录
```

`avs` 是 `agent-vpn-sandbox` 的短名字。第一次 `avs setup` 会构建镜像：需要几分钟。

### 配置档

外部世界必须看到的出口地址，以及如何到达服务器：

```json
{
  "exit": { "ipv4": "203.0.113.10" },
  "endpoint": {
    "type": "wireguard",
    "address": ["10.8.0.2/32"],
    "private_key": "<你的密钥>",
    "peers": [{ "address": "203.0.113.10", "port": 51820, "public_key": "<服务器的公钥>", "allowed_ips": ["0.0.0.0/0"] }]
  }
}
```

对其他所有协议，第二部分是 `"outbound"`，内容是该类型的 sing-box outbound：[examples/profiles/](examples/profiles/) 里每种协议有一个示例，[docs/profiles.md](docs/profiles.md) 解释各个字段。主机名在保存配置档时解析一次并固定为地址。配置档在 Mac 上存放在钥匙串里，在其他系统上存放在 `~/.config/avs/profile`，从不在仓库里。

## 工具

| 工具 | 运行 | 无人值守 | 登录 | 容器内自带的命令沙箱 |
|---|---|---|---|---|
| Claude Code | `avs claude` | `avs exec claude "…"` | `avs login claude`：一个长期令牌；它的 URL 在走代理的浏览器里打开 | bubblewrap：可用；`avs verify claude` 检查它可以启用 |
| Codex CLI | `avs codex` | `avs exec codex "…"` | `avs login codex`：设备码 | bubblewrap：可用，按效果验证 |
| Gemini CLI | `avs gemini` | `avs exec gemini "…"` | `~/.gemini/.env` 里的 API 密钥，或 Google 账号 | 它的可选沙箱需要自己的 Docker 或 Podman：在容器里，围栏就是容器本身 |
| GitHub Copilot CLI | `avs copilot` | `avs exec copilot "…"` | `avs login copilot`：设备码 | — |
| OpenCode | `avs opencode` | `avs exec opencode "…"` | `avs login opencode` | — |
| Amp | `avs amp` | `avs exec amp "…"` | `avs login amp`：它打印自己的页面并接受页面给出的代码；页面在走代理的浏览器里打开 | — |
| Goose | `avs goose` | `avs exec goose "…"` | `avs login goose`：在它自己的提示里输入提供商和密钥；提供商的登录页面由你手动在走代理的浏览器里打开 | — |

任何其他 CLI 只差一个小文件：[`avs tools add`](examples/tools/qwen-code.sh)。内置的工具从 lockfile 安装，不运行安装脚本；[docs/tools.md](docs/tools.md) 列出各字段和每个工具的取舍。

直接运行 `avs` 时启动的工具由 `avs.env` 里的 `AVS_TOOL` 决定；未设置时是 Claude Code。

## 出口服务器

| 协议 | 服务器在哪里 | 示例 |
|---|---|---|
| WireGuard | `endpoint` | [wireguard.json](examples/profiles/wireguard.json) |
| Shadowsocks | `outbound` | [shadowsocks.json](examples/profiles/shadowsocks.json) |
| VLESS + REALITY | `outbound` | [vless-reality.json](examples/profiles/vless-reality.json) |
| Trojan | `outbound` | [trojan.json](examples/profiles/trojan.json) |
| VMess | `outbound` | [vmess.json](examples/profiles/vmess.json) |
| Hysteria2 | `outbound` | [hysteria2.json](examples/profiles/hysteria2.json) |
| TUIC | `outbound` | [tuic.json](examples/profiles/tuic.json) |
| SSH | `outbound` | [ssh.json](examples/profiles/ssh.json) |
| AnyTLS | `outbound` | [anytls.json](examples/profiles/anytls.json) |

SOCKS 或 HTTP 代理也可以，但要注意：到它的链路就是代理本身提供的那样，请优先选择会加密的类型。`direct`、`block`、`selector` 和 `urltest` 会被拒绝：出口必须是单个服务器，这样才可能验证单个地址。尚不支持会轮换地址的出口。

## 命令

```
avs [TOOL] [args…]        在这里运行工具；项目是当前目录
avs run TOOL [args…]      同上，显式写法
avs exec TOOL "提示词"    一条提示词进，回答出
avs shell [-c CMD]        沙箱内的普通 shell，位于此目录
avs login [TOOL]          在沙箱内登录；浏览器那一步经由它的隧道
avs tools                 这份检出的工具；  tools info TOOL;  tools add FILE;  tools remove TOOL
avs profile set|export|import         出口配置档（钥匙串，或 AVS_PROFILE_JSON）
avs auth TOOL export|import          某个工具的账号，用口令加密
avs config TOOL show|edit|path       工具的配置文件，在 home 卷里
avs volume add DIR | list | remove DIR   项目里的重量级目录，放在卷上
avs status | verify | doctor | logs [--debug] | setup | upgrade | down | uninstall
```

设置放在启动器旁边的 `avs.env` 里；每个值都有默认值（[avs.env.example](avs.env.example)）：配置档的位置、默认工具、隧道的空闲超时、容器的限制、登录代理的端口。

## `verify` 证明了什么

`avs verify` 是在*你的*机器上、用*你的*服务器信任沙箱的理由：

1. **防火墙**就位于隧道的命名空间里。
2. **工具自带的沙箱**在工作——在工具有沙箱的地方：被沙箱隔离的命令写入工作区内部，不写到外面，并且只经由出口访问网络。
3. **风暴**：一个非特权进程尝试它拥有的一切出路——绑定到接口的套接字、`SO_BINDTODEVICE`、IPv6、UDP 与 STUN、ICMP、发往其他解析器的 DNS、原始套接字、路由与 sysctl、自己的命名空间——每次尝试都由外部世界的回答来评判。任何一次都不得显示出出口之外的地址。

当电脑本身经由同一台服务器出去时（开着连到它的 VPN），它会拒绝运行：此时出口检查无法区分隧道与电脑自己的连接，一份绿色的报告说明不了任何问题。

## 平台

- **macOS**：Docker Desktop；在 Apple Silicon 上开发并验证。镜像也为 Intel 构建。
- **Linux**：Docker Engine；没有钥匙串，所以配置档是一个文件。防火墙规则经由宿主机内核响应的 iptables 后端（legacy 或 nftables）下发；它所需的内核模块（`xt_owner`、`xt_conntrack`）是任何 Docker 宿主机都有的，否则由 `modprobe` 加载。整套测试——包括针对一个专为测试创建的 WireGuard 对端的端到端运行（[test/ci.sh](test/ci.sh)）——在 CI 的 Ubuntu 上执行。
- **Windows**：通过 WSL2 和 Docker Desktop 的集成，按 Linux 的方式。尚未验证：欢迎反馈。

## 常见问题

**它会向 AI 提供商隐藏我的 IP 地址吗？**
代理进程发出的一切都从你服务器的地址离开——提供商，以及代理交谈的任何其他服务，看到的都是那个地址。反过来，服务器的运营者能看到这些流量。它不做的是把流量伪装成别的样子，或改变账号的行为。

**这是 VPN 吗？**
不是。它是一个带强制出口的沙箱。VPN 或代理服务器要你自己拥有：本项目提供代理周围的围栏，以及围栏牢固的证明。

**为什么不干脆开着 VPN？**
因为它是个开关。它可能被关掉，可能在应用还在发送时掉线重连，而且它不分青红皂白地覆盖整台电脑。在这里，「关掉」意味着沙箱根本没有网络。

**隧道断了会怎样？**
沙箱失去网络并保持这样；不会有任何东西被改道。正在运行的会话继续运行，一条通知告诉你出口没了。新的会话等待隧道恢复，恢复不了就拒绝启动。

**我可以用商业 VPN 吗？**
如果它给你一份 sing-box 能读懂的配置，以及一个你知道的固定地址，可以。会轮换出口地址的服务无法验证，尚不支持。

**代理自带的沙箱还能用吗？**
对 Codex CLI 和 Claude Code 来说可以：两者都用 bubblewrap，seccomp 配置允许它所需的东西。Gemini CLI 的可选沙箱需要自己的 Docker 或 Podman，这是容器无法拥有的；在 agent-vpn-sandbox 里，围栏就是容器。

**代理能触达我电脑上的什么？**
项目目录——以它在宿主机上的同一路径挂载——以及该工具自己的、存放其状态的 home 卷。没有别的：没有其他目录，没有 Docker socket，没有钥匙串。代理自己的权限在此之上照常适用。

**它能配合 IDE 的代理扩展吗？**
这个版本不能：扩展在沙箱之外运行。沙箱内的 CLI 是受支持的方式；其余的在[路线图](https://github.com/abdulovia/agent-vpn-sandbox/milestones)里跟进。

**提供商允许吗？**
那取决于你和他们；请阅读他们的条款。本项目不改变账号的任何东西，只改变流量从哪里离开。

## 替代方案

[gluetun](https://github.com/passteque/gluetun) 把 VPN 客户端放进一个容器供其他容器使用；[vpnonly](https://github.com/kanishkdan/vpnonly) 在 macOS 上把选定的应用经 WireGuard 路由；[jailoc](https://github.com/seznam/jailoc) 在带有出口规则的 microVM 里运行代理；[locklane](https://github.com/leoaic0nt3nt/locklane) 是带 VPN kill switch 的 Claude Code。agent-vpn-sandbox 的不同之处在于围绕任意 CLI 的单个已验证出口来构建：防火墙规则、来自外部的出口检查，以及经由隧道自身代理的登录。

## 贡献者

项目由那些改动被合并进来的人共同建成，而第一位外部贡献者在发布后的第二天就来了：[@samriddhi34](https://github.com/samriddhi34) 把 OpenCode 带来作为内置工具（[#18](https://github.com/abdulovia/agent-vpn-sandbox/pull/18)）。[贡献者列表](https://github.com/abdulovia/agent-vpn-sandbox/graphs/contributors) 由 GitHub 维护，pull request 合并后你就会出现在上面。长期贡献者会被邀请成为仓库协作者，对 issue 和 pull request 拥有发言权。

## 路线图与参与

计划中的内容在 [milestones](https://github.com/abdulovia/agent-vpn-sandbox/milestones) 里；标有 [`good first issue`](https://github.com/abdulovia/agent-vpn-sandbox/labels/good%20first%20issue) 的问题是不错的起点。[CONTRIBUTING.md](CONTRIBUTING.md) 有开发环境和测试说明。安全问题：[SECURITY.md](SECURITY.md)。

## 许可证

[MIT](LICENSE)
