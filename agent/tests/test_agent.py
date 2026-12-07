# SPDX-License-Identifier: Apache-2.0
"""Tests for the Open IP agent tools and MCP server. Standard library only:

    python3 -m unittest discover -s agent/tests -v

Set OPEN_IP_AGENT_COMPILE=1 to also compile the generated instantiation of
every core and APB wrapper with Icarus Verilog, and every C header with cc.
"""

from __future__ import annotations

import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

AGENT = Path(__file__).resolve().parents[1]
ROOT = AGENT.parent
sys.path.insert(0, str(AGENT))

from open_ip_agent import tools as T  # noqa: E402
from open_ip_agent.catalog import get_catalog  # noqa: E402
from open_ip_agent.mcp_server import serve  # noqa: E402


class CatalogTest(unittest.TestCase):
    def test_every_makefile_is_indexed(self):
        cat = get_catalog()
        names = {p.name[len("Makefile."):] for p in ROOT.glob("Makefile.*")}
        self.assertEqual(set(cat.ips), names)

    def test_every_ip_has_category_and_title(self):
        for ip in get_catalog().ips.values():
            self.assertNotEqual(ip.category, "Uncategorised", ip.name)
            self.assertTrue(ip.title, ip.name)

    def test_rtl_ports_match_docs(self):
        cat = get_catalog()
        for name, ip in cat.ips.items():
            core = [p["name"] for p in T.get_interface(name, "core")["ports"]]
            doc = [p["name"] for p in cat.core_ports(name)]
            if doc:
                self.assertEqual(core, doc, name)
            if ip.has_apb:
                apb = [p["name"] for p in T.get_interface(name, "apb")["ports"]]
                self.assertEqual(apb, [p["name"] for p in cat.apb_pins(name)], name)

    def test_resolve_loose_names(self):
        cat = get_catalog()
        self.assertEqual(cat.resolve("axi4-lite").name, "AXI4_Lite")
        self.assertEqual(cat.resolve("USB 2.0").name, "USB2_0")
        self.assertEqual(cat.resolve("uart").name, "UART")
        self.assertIsNone(cat.resolve("no such ip"))


class ToolsTest(unittest.TestCase):
    def test_search_ranks_exact_name_first(self):
        self.assertEqual(T.search_ips("I2C")["results"][0]["name"], "I2C")
        self.assertEqual(T.search_ips("ddr5 controller")["results"][0]["name"], "DDR5")

    def test_list_by_category(self):
        out = T.list_ips("USB")
        self.assertTrue(out["ips"])
        self.assertTrue(all("USB" in i["category"] for i in out["ips"]))

    def test_unknown_ip_is_a_tool_error(self):
        with self.assertRaises(T.ToolError):
            T.get_ip("FOO_BAR_BAZ")

    def test_registers_uart(self):
        regs = T.get_registers("UART")
        names = [r["name"] for r in regs["registers"]]
        self.assertEqual(names[:3], ["ID", "IRQ_STATUS", "IRQ_ENABLE"])
        self.assertIn("TXDATA", names)
        self.assertTrue(regs["programming_sequence"])

    def test_read_doc_section(self):
        out = T.read_doc("UART", "spec", "Timing")
        self.assertIn("Baud tick", out["text"])
        with self.assertRaises(T.ToolError):
            T.read_doc("UART", "ip", "No such heading at all")

    def test_gen_instance_overrides(self):
        out = T.gen_instance("UART", "apb", "u_uart0", {"BAUD": "921_600"}, "uart0_")
        self.assertIn("UART_apb #(\n    .BAUD(uart0_BAUD)\n  ) u_uart0 (", out["code"])
        self.assertIn("localparam int uart0_BAUD = 921_600;", out["code"])
        self.assertIn("logic [11:0] uart0_PADDR;", out["code"])
        with self.assertRaises(T.ToolError):
            T.gen_instance("UART", params={"NOPE": 1})
        with self.assertRaises(T.ToolError):
            T.gen_instance("UART", params={"BAUD": "1); $finish; //"})
        with self.assertRaises(T.ToolError):  # localparam in the header
            T.gen_instance("CAN_XL", "core", params={"BW": 4})

    def test_gen_instance_inout_is_wire(self):
        code = T.gen_instance("DDR4", "core", prefix="m_")["code"]
        self.assertIn("wire [m_NCH*16-1:0] m_dq;", code)

    def test_c_header(self):
        code = T.gen_c_header("UART", "0x40010000")["code"]
        self.assertIn("#define UART_TXDATA_OFFSET 0x014u", code)
        self.assertIn("#define UART_IRQ_RXDATA_AVAIL (1u << 3)", code)
        with self.assertRaises(T.ToolError):
            T.gen_c_header("UART", "0x4001; system()")

    def test_run_flow_rejects_unknown_target(self):
        with self.assertRaises(T.ToolError):
            T.run_flow("UART", "rm")

    @unittest.skipUnless(shutil.which("iverilog") and shutil.which("make"), "needs Icarus Verilog")
    def test_run_flow_uart_sim(self):
        self.assertEqual(T.run_flow("UART", "sim")["status"], "PASS")


@unittest.skipUnless(os.environ.get("OPEN_IP_AGENT_COMPILE") == "1", "set OPEN_IP_AGENT_COMPILE=1")
class CompileGeneratedCodeTest(unittest.TestCase):
    def test_every_instance_compiles(self):
        tmp = Path(tempfile.mkdtemp())
        failures = []
        for name, ip in get_catalog().ips.items():
            for variant in (["core", "apb"] if ip.has_apb else ["core"]):
                g = T.gen_instance(name, variant, prefix="x_")
                top = f"wrap_{name}_{variant}"
                f = tmp / f"{top}.sv"
                f.write_text(f"module {top};\n{g['code']}\nendmodule\n")
                files = list(dict.fromkeys(g["rtl_files_to_compile"]))
                r = subprocess.run(["iverilog", "-g2012", "-o", os.devnull, "-s", top, *files, str(f)],
                                   cwd=ROOT, capture_output=True, text=True)
                if r.returncode:
                    failures.append(f"{name}/{variant}: {r.stderr[:200]}")
        self.assertEqual(failures, [])

    def test_every_c_header_compiles(self):
        cc = shutil.which("cc") or shutil.which("gcc")
        self.assertIsNotNone(cc)
        tmp = Path(tempfile.mkdtemp())
        for name, ip in get_catalog().ips.items():
            if not ip.has_apb:
                continue
            h = tmp / "regs.h"
            h.write_text(T.gen_c_header(name, "0x40000000")["code"])
            r = subprocess.run([cc, "-Wall", "-Werror", "-fsyntax-only", "-x", "c", str(h)],
                               capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, f"{name}: {r.stderr}")


class McpServerTest(unittest.TestCase):
    def _rpc(self, *msgs):
        out = io.StringIO()
        serve(io.StringIO("".join(json.dumps(m) + "\n" for m in msgs)), out)
        return [json.loads(l) for l in out.getvalue().splitlines()]

    def test_handshake_list_and_call(self):
        r = self._rpc(
            {"jsonrpc": "2.0", "id": 1, "method": "initialize",
             "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "t", "version": "0"}}},
            {"jsonrpc": "2.0", "method": "notifications/initialized"},
            {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
            {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "get_ip", "arguments": {"name": "SPI"}}},
            {"jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": {"name": "get_ip", "arguments": {"name": "zzz"}}},
            {"jsonrpc": "2.0", "id": 5, "method": "nope"},
        )
        self.assertEqual([m["id"] for m in r], [1, 2, 3, 4, 5])
        self.assertEqual(r[0]["result"]["protocolVersion"], "2025-06-18")
        names = {t["name"] for t in r[1]["result"]["tools"]}
        self.assertEqual(names, {t["name"] for t in T.TOOLS})
        self.assertFalse(r[2]["result"]["isError"])
        self.assertEqual(json.loads(r[2]["result"]["content"][0]["text"])["name"], "SPI")
        self.assertTrue(r[3]["result"]["isError"])
        self.assertEqual(r[4]["error"]["code"], -32601)


class ChatLoopTest(unittest.TestCase):
    """The Claude API loop, against a fake client (no network, no SDK needed)."""

    def test_tool_round_trip(self):
        from types import SimpleNamespace as NS
        from open_ip_agent import chat

        seen = []

        class Messages:
            def create(self, **kw):
                seen.append(kw)
                if len(seen) == 1:
                    return NS(stop_reason="tool_use", content=[
                        NS(type="tool_use", id="t1", name="get_registers", input={"name": "uart"}),
                        NS(type="tool_use", id="t2", name="get_ip", input={"name": "zzz"}),
                    ])
                return NS(stop_reason="end_turn", content=[NS(type="text", text="TXDATA is at 0x014.")])

        msgs = [{"role": "user", "content": "where is TXDATA?"}]
        out = chat.ask(NS(beta=NS(messages=Messages())), msgs, model=chat.DEFAULT_MODEL,
                       effort="medium", confirm_runs=True, verbose=False)
        self.assertEqual(out, "TXDATA is at 0x014.")
        self.assertEqual(seen[0]["model"], "claude-opus-5-5")
        results = seen[1]["messages"][2]["content"]
        self.assertEqual([r["tool_use_id"] for r in results], ["t1", "t2"])
        self.assertIn("TXDATA", results[0]["content"])
        self.assertTrue(results[1]["is_error"])
        self.assertEqual([m["role"] for m in msgs], ["user", "assistant", "user", "assistant"])


class SpdxTest(unittest.TestCase):
    def test_every_source_file_has_spdx(self):
        files = [p for p in AGENT.rglob("*") if p.suffix in (".py", ".md") and "__pycache__" not in p.parts]
        files += [ROOT / ".claude" / "agents" / "open-ip-agent.md", ROOT / ".claude" / "skills" / "open-ip" / "SKILL.md"]
        for p in files:
            if p.exists():
                self.assertIn("SPDX-License-Identifier: Apache-2.0", p.read_text()[:1500], str(p))


if __name__ == "__main__":
    unittest.main()
