#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Call one Open IP agent tool from the shell and print its JSON result.

    python3 agent/tool.py list                      # list the tools
    python3 agent/tool.py search_ips query="serial flash"
    python3 agent/tool.py gen_instance name=UART variant=apb prefix=uart0_ 'params={"BAUD":"921_600"}'

Arguments are key=value; a value that parses as JSON (numbers, objects) is
passed as JSON, anything else as a string. Standard library only.
"""

import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from open_ip_agent.tools import TOOLS, ToolError, call_tool  # noqa: E402


def main(argv):
    if not argv or argv[0] in ("-h", "--help", "list"):
        for t in TOOLS:
            props = ", ".join(t["input_schema"]["properties"])
            print(f"{t['name']}({props})\n    {t['description']}")
        return 0
    name, args = argv[0], {}
    for a in argv[1:]:
        if "=" not in a:
            print(f"argument '{a}' is not key=value", file=sys.stderr)
            return 2
        k, v = a.split("=", 1)
        try:
            args[k] = json.loads(v) if k != "name" else v
        except ValueError:
            args[k] = v
    try:
        out = call_tool(name, args)
    except ToolError as e:
        print(f"error: {e}", file=sys.stderr)
        return 1
    if isinstance(out, dict) and set(out) >= {"code"} and len(out) <= 4 and sys.stdout.isatty():
        print(out["code"])
    else:
        print(json.dumps(out, indent=1, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
