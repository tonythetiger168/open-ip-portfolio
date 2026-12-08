# SPDX-License-Identifier: Apache-2.0
"""Terminal chat with the Open IP agent, on the Claude API.

    pip install anthropic
    ant auth login            # or: export ANTHROPIC_API_KEY=...
    python3 agent/chat.py                       # interactive
    python3 agent/chat.py "Which IP fits a boot flash?"   # one question

The agent loop runs on your machine, so ``run_flow`` simulates in your own
checkout with your own Icarus Verilog / Yosys, and asks before each run.
Tool definitions are the same as the MCP server's (``tools.py``).
"""

from __future__ import annotations

import argparse
import json
import os
import sys

from .tools import ToolError, call_tool, tool_specs

DEFAULT_MODEL = "claude-opus-5-5"

SYSTEM_PROMPT = """You are the Open IP agent for the open-ip-portfolio repository: about 150
Apache-2.0 SystemVerilog protocol IPs. Each IP has an RTL core <IP>_top, an APB4 register
wrapper <IP>_apb, self-checking testbenches, a user guide (docs/ip/<IP>.md) and usually a
cycle-level design spec (docs/spec/<IP>.md).

You help hardware and firmware engineers:
- pick the right IP for a need (search_ips, list_ips, get_ip);
- understand its ports, parameters, registers, timing and limits (get_interface,
  get_registers, read_doc);
- integrate it (gen_instance for SystemVerilog, gen_c_header for driver code);
- check it works (run_flow runs the IP's own testbench or synthesis).

Ground every technical statement in tool results and name the file it came from. Do not
guess port names, register offsets or timing; look them up. When the docs do not say,
say that. These IPs are compact educational implementations of each protocol's core
transaction flow, not full-spec production controllers: say so when someone asks about
tape-out, certification or full spec compliance, and point to the IP's "Open items" or
limits where the docs list them. Commercial IP (hardened security, functional safety,
tuned memory controllers, SoC subsystem models) is not in this repository and needs a
paid license; you have no information about it beyond that.

Answer in the language the user writes in (for example Traditional Chinese or English).
Keep answers short and practical; show generated code in fenced blocks."""


def _tools_for_api() -> list[dict]:
    return [{"name": t["name"], "description": t["description"], "input_schema": t["input_schema"]}
            for t in tool_specs()]


def _run_tool(name: str, args: dict, confirm_runs: bool) -> tuple[str, bool]:
    if name == "run_flow" and confirm_runs:
        cmd = f"make -f Makefile.{args.get('name')} {args.get('target', 'sim')}"
        try:
            ans = input(f"\n[agent wants to run] {cmd}  Run it? [y/N] ").strip().lower()
        except EOFError:
            ans = ""
        if ans not in ("y", "yes"):
            return "The user declined to run this command.", True
    try:
        out = call_tool(name, args)
        return json.dumps(out, ensure_ascii=False, indent=1), False
    except ToolError as e:
        return str(e), True


def ask(client, messages: list, *, model: str, effort: str, confirm_runs: bool,
        verbose: bool, max_steps: int = 25) -> str:
    """Run the agent loop for the last user message; returns the final text."""
    tools = _tools_for_api()
    for _ in range(max_steps):
        response = client.beta.messages.create(
            model=model,
            max_tokens=16000,
            system=SYSTEM_PROMPT,
            tools=tools,
            messages=messages,
            thinking={"type": "adaptive"},
            output_config={"effort": effort},
            cache_control={"type": "ephemeral"},
            betas=["server-side-fallback-2026-07-01"],
            fallbacks="default",
        )
        messages.append({"role": "assistant", "content": response.content})
        if response.stop_reason == "refusal":
            return "(The model declined this request.)"
        if response.stop_reason == "pause_turn":
            continue
        uses = [b for b in response.content if b.type == "tool_use"]
        if response.stop_reason != "tool_use" or not uses:
            return "".join(b.text for b in response.content if b.type == "text").strip()
        results = []
        for b in uses:
            if verbose:
                print(f"  [tool] {b.name} {json.dumps(b.input, ensure_ascii=False)}", file=sys.stderr)
            text, is_err = _run_tool(b.name, dict(b.input or {}), confirm_runs)
            results.append({"type": "tool_result", "tool_use_id": b.id, "content": text,
                            **({"is_error": True} if is_err else {})})
        messages.append({"role": "user", "content": results})
    return "(Stopped after too many tool steps.)"


def main(argv: list[str] | None = None) -> None:
    ap = argparse.ArgumentParser(description="Chat with the Open IP agent (Claude API).")
    ap.add_argument("question", nargs="*", help="ask one question and exit")
    ap.add_argument("--model", default=os.environ.get("OPEN_IP_MODEL", DEFAULT_MODEL))
    ap.add_argument("--effort", default="medium", choices=["low", "medium", "high", "xhigh", "max"])
    ap.add_argument("--yes", action="store_true", help="run simulations without asking")
    ap.add_argument("-v", "--verbose", action="store_true", help="print tool calls")
    a = ap.parse_args(argv)

    try:
        import anthropic
    except ImportError:
        sys.exit("The chat client needs the Anthropic SDK: pip install anthropic")
    client = anthropic.Anthropic()
    messages: list = []
    kw = dict(model=a.model, effort=a.effort, confirm_runs=not a.yes, verbose=a.verbose)

    def turn(q: str) -> None:
        start = len(messages)
        messages.append({"role": "user", "content": q})
        try:
            print("\n" + ask(client, messages, **kw) + "\n")
        except anthropic.AuthenticationError:
            sys.exit("No valid credentials: run `ant auth login` or set ANTHROPIC_API_KEY.")
        except anthropic.RateLimitError:
            print("Rate limited even after retries; try again shortly.", file=sys.stderr)
            del messages[start:]
        except anthropic.APIConnectionError:
            print("Network error reaching the Claude API.", file=sys.stderr)
            del messages[start:]

    if a.question:
        turn(" ".join(a.question))
        return
    print("Open IP agent. Ask about any IP in this repository; Ctrl-D to quit.")
    while True:
        try:
            q = input("you> ").strip()
        except (EOFError, KeyboardInterrupt):
            print()
            return
        if q:
            turn(q)


if __name__ == "__main__":
    main()
