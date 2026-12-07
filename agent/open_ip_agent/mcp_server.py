# SPDX-License-Identifier: Apache-2.0
"""Model Context Protocol (MCP) server for the Open IP agent, stdio transport.

Standard library only, so it runs from a fresh checkout with no ``pip install``:

    python3 agent/mcp_server.py

It speaks newline-delimited JSON-RPC 2.0 on stdin/stdout as the MCP stdio
transport specifies, and serves the tools in ``tools.py``. Logs go to stderr.
"""

from __future__ import annotations

import json
import sys
import traceback
from typing import Any

from . import __version__
from .tools import ToolError, call_tool, tool_specs

SUPPORTED_VERSIONS = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

INSTRUCTIONS = (
    "Open IP agent for the open-ip-portfolio repository: 150 Apache-2.0 SystemVerilog "
    "protocol IPs, each with an RTL core (<IP>_top), an APB4 register wrapper (<IP>_apb), "
    "self-checking testbenches and docs. Use search_ips / list_ips to find an IP, get_ip for "
    "an overview, get_interface and get_registers for ports and registers, read_doc for the "
    "user guide or the cycle-level spec, gen_instance / gen_c_header for integration code, "
    "and run_flow to simulate or synthesise. Answer from tool results and cite the file. "
    "These are compact educational implementations, not full-spec production controllers; "
    "say so when a user asks about production use. Commercial IP is not in this repository."
)


def _log(msg: str) -> None:
    print(f"[open-ip-mcp] {msg}", file=sys.stderr, flush=True)


def _result(rid: Any, result: dict) -> dict:
    return {"jsonrpc": "2.0", "id": rid, "result": result}


def _error(rid: Any, code: int, message: str) -> dict:
    return {"jsonrpc": "2.0", "id": rid, "error": {"code": code, "message": message}}


def handle(msg: dict) -> dict | None:
    """Handle one JSON-RPC message; return the response, or None for notifications."""
    method = msg.get("method")
    rid = msg.get("id")
    is_request = "id" in msg
    params = msg.get("params") or {}

    if method is None:  # a response to something we never send; ignore
        return None
    if not is_request:   # notifications: initialized, cancelled, ...
        return None

    if method == "initialize":
        want = params.get("protocolVersion")
        version = want if want in SUPPORTED_VERSIONS else SUPPORTED_VERSIONS[0]
        return _result(rid, {
            "protocolVersion": version,
            "capabilities": {"tools": {"listChanged": False}},
            "serverInfo": {"name": "open-ip-agent", "version": __version__},
            "instructions": INSTRUCTIONS,
        })
    if method == "ping":
        return _result(rid, {})
    if method == "tools/list":
        tools = [{"name": t["name"], "description": t["description"], "inputSchema": t["input_schema"]}
                 for t in tool_specs()]
        return _result(rid, {"tools": tools})
    if method == "tools/call":
        name = params.get("name", "")
        args = params.get("arguments") or {}
        try:
            out = call_tool(name, args)
            text = json.dumps(out, indent=1, ensure_ascii=False)
            return _result(rid, {"content": [{"type": "text", "text": text}], "isError": False})
        except ToolError as e:
            return _result(rid, {"content": [{"type": "text", "text": str(e)}], "isError": True})
        except Exception as e:  # keep the server alive on a tool bug
            _log(traceback.format_exc())
            return _result(rid, {"content": [{"type": "text", "text": f"internal error: {e}"}], "isError": True})
    if method in ("resources/list", "prompts/list"):
        key = method.split("/")[0]
        return _result(rid, {key: []})
    return _error(rid, -32601, f"method not found: {method}")


def serve(stdin=None, stdout=None) -> None:
    stdin = stdin or sys.stdin
    stdout = stdout or sys.stdout
    _log("ready")
    for line in stdin:
        line = line.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
        except ValueError:
            resp = _error(None, -32700, "parse error")
        else:
            if isinstance(msg, list):  # batch (2025-03-26)
                resp = [r for r in (handle(m) for m in msg) if r is not None] or None
            else:
                resp = handle(msg)
        if resp is not None:
            stdout.write(json.dumps(resp, ensure_ascii=False) + "\n")
            stdout.flush()


def main() -> None:
    serve()


if __name__ == "__main__":
    main()
