<!-- SPDX-License-Identifier: Apache-2.0 -->
# Open IP agent (Open IP 智能體)

An AI agent for this repository. Ask it in plain English or Chinese which IP fits a
need, what an IP's ports, registers or timing are, and it writes the integration
code and runs the IP's own testbench for you. It answers only from the files in this
repository (Apache-2.0 open IP); it has no access to commercial IP.

這是本 repo 的 AI 智能體。用中文或英文問它：哪個 IP 適合我的需求、某個 IP 的
ports／暫存器／時序是什麼，它會從 repo 內的文件回答，幫你產生 SystemVerilog
instantiation 與 C 暫存器 header，並跑該 IP 自己的 testbench。它只讀本 repo 的
開源 IP（Apache-2.0），不涉及商業授權 IP。

## What it can do / 功能

| Tool | What it does | 說明 |
|---|---|---|
| `search_ips` | rank IPs for keywords such as "boot flash", "post-quantum" | 用關鍵字找 IP |
| `list_ips` | all 150 IPs, or one category | 列出全部或某類別 IP |
| `get_ip` | overview: summary, version, parameters, files, make targets | IP 概要卡 |
| `get_interface` | parameters and ports of `<IP>_top` or `<IP>_apb`, from the RTL | 參數與 ports（直接解析 RTL） |
| `get_registers` | APB register map, fields, IRQ and FLAGS bits, programming sequence | 暫存器表與程式設定順序 |
| `read_doc` | user guide (`docs/ip`) or cycle-level spec (`docs/spec`), whole or one section | 讀使用手冊或時序規格 |
| `gen_instance` | SystemVerilog declarations + instantiation, with parameter overrides and a signal prefix | 產生 SV instantiation |
| `gen_c_header` | C header: offsets, field masks, IRQ / FLAGS bits, optional base address | 產生 C 暫存器 header |
| `run_flow` | `make -f Makefile.<IP> sim / apb / syn / func`, returns PASS / FAIL | 跑模擬或合成 |

Everything is read live from `Makefile.*`, `README.md`, `docs/ip/`, `docs/spec/`,
`rtl/` and `scripts/apb/specs/`, so the agent is always in step with the tree. The
generated instantiation of all 299 cores and wrappers, and the C header of all 149
wrappers, are compile-checked in CI (`.github/workflows/agent.yml`).

## Three ways to use it / 三種用法

### 1. Claude Code (in this repository)

Open the repository in Claude Code. `.mcp.json` starts the MCP server, and the
`open-ip-agent` subagent (`.claude/agents/`) and `open-ip` skill (`.claude/skills/`)
use it. Approve the `open-ip` server when Claude Code asks, then just ask:

> 我要在 SoC 加一個 UART，baud 921600，APB base 0x40010000，給我 instantiation 和 C header，並跑一次模擬

在 Claude Code 開啟本 repo，核准 `open-ip` MCP server 後直接提問即可。

### 2. Any MCP client (Claude Desktop, other IDEs)

The server is standard-library Python, no install needed:

```json
{
  "mcpServers": {
    "open-ip": {
      "command": "python3",
      "args": ["/path/to/open-ip-portfolio/agent/mcp_server.py"]
    }
  }
}
```

Put this in the client's MCP config (for Claude Desktop: Settings > Developer > Edit
Config). It speaks MCP over stdio (protocol 2024-11-05 to 2025-11-25).

### 3. Terminal chat on the Claude API / 終端機對話

```bash
pip install anthropic
ant auth login                 # or: export ANTHROPIC_API_KEY=...
python3 agent/chat.py          # interactive
python3 agent/chat.py "哪個 IP 適合做 boot flash？"
```

Uses `claude-opus-5-5` with adaptive thinking (`--effort` low to max, default
medium; `--model` to change). The loop runs on your machine, so simulations run in
your checkout with your tools, and it asks before each `run_flow` (`--yes` skips
the question). `-v` prints the tool calls.

### Without any AI: the tools from the shell / 不經 AI 直接呼叫

```bash
python3 agent/tool.py list
python3 agent/tool.py gen_instance name=UART variant=apb prefix=uart0_ 'params={"BAUD":"921_600"}'
python3 agent/tool.py gen_c_header name=UART base_addr=0x40010000
```

## Tests / 測試

```bash
python3 -m unittest discover -s agent/tests -v
OPEN_IP_AGENT_COMPILE=1 python3 -m unittest discover -s agent/tests   # also compile all generated code (iverilog, cc)
```

## Limits / 限制

- The IPs are compact educational implementations of each protocol's core
  transaction flow, not full-spec production controllers; the agent is told to say
  so. 本 repo 的 IP 是精簡的教學實作，並非完整規格的量產控制器，智能體會如實說明。
- `run_flow` needs Icarus Verilog and Yosys (see the main README, Setup).
- Search is keyword based. The model usually runs several searches and reads the
  candidates, so phrase questions the way you would to a colleague.
