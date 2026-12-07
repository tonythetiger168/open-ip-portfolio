# SPDX-License-Identifier: Apache-2.0
"""The Open IP agent's tools.

Each tool is a plain Python function that takes keyword arguments and returns
a JSON-serialisable value. ``TOOLS`` describes them with JSON Schemas; the MCP
server and the Claude API chat client both serve this same list, so every
front end sees identical behaviour.

All tools are read-only except ``run_flow``, which runs one of the IP's own
``make -f Makefile.<IP> <target>`` entry points in the repository checkout.
"""

from __future__ import annotations

import os
import re
import shutil
import subprocess
from typing import Any, Callable

from .catalog import first_table, get_catalog, section_text, split_sections
from .rtl import parse_header

MAX_DOC_CHARS = 40_000


class ToolError(Exception):
    """A user-facing error: bad argument, unknown IP, missing tool."""


def _cat():
    return get_catalog(os.environ.get("OPEN_IP_ROOT") or None)


def _ip(name: str):
    cat = _cat()
    ip = cat.resolve(name)
    if ip is None:
        sugg = cat.suggestions(name)
        hint = f" Did you mean: {', '.join(sugg)}?" if sugg else ""
        raise ToolError(f"No open IP named '{name}'.{hint} Use search_ips or list_ips.")
    return ip


def _short(text: str, n: int = 240) -> str:
    text = " ".join(text.split())
    if len(text) <= n:
        return text
    cut = text[:n]
    dot = cut.rfind(". ")
    return (cut[:dot + 1] if dot > 80 else cut.rstrip() + " ...")


# --------------------------------------------------------------------------
# Discovery
# --------------------------------------------------------------------------

def list_ips(category: str | None = None) -> dict:
    cat = _cat()
    cats = cat.categories()
    if category:
        want = category.lower()
        matched = [c for c in cats if want in c.lower()]
        if not matched:
            raise ToolError(f"No category matching '{category}'. Categories: {', '.join(sorted(cats))}")
        ips = [ip for ip in cat.ips.values() if ip.category in matched]
    else:
        ips = list(cat.ips.values())
    return {
        "count": len(ips),
        "categories": cats,
        "ips": [{"name": ip.name, "display": ip.display, "category": ip.category} for ip in ips],
    }


def search_ips(query: str, limit: int = 8) -> dict:
    hits = _cat().search(query, limit=max(1, min(int(limit), 30)))
    for h in hits:
        h["summary"] = _short(h["summary"])
    return {"query": query, "results": hits}


def get_ip(name: str) -> dict:
    ip = _ip(name)
    cat = _cat()
    regs = cat.registers(ip.name)["registers"] if ip.has_apb else []
    core = parse_header(cat.root / "rtl" / f"{ip.core_module}.sv", ip.core_module)
    files = {
        "core_rtl": f"rtl/{ip.core_module}.sv",
        "core_tb": f"tb/{ip.name}_tb.sv",
        "doc": ip.doc_path,
    }
    if ip.has_apb:
        files.update({"apb_rtl": f"rtl/{ip.apb_module}.sv", "apb_tb": f"tb/{ip.name}_apb_tb.sv"})
    if ip.has_spec:
        files["spec"] = ip.spec_path
    files["release_zip"] = f"releases/open_ip_{ip.name}.zip"
    files = {k: v for k, v in files.items() if (cat.root / v).exists()}
    return {
        "name": ip.name,
        "display": ip.display,
        "category": ip.category,
        "title": ip.title,
        "summary": _short(ip.summary, 600),
        "version": ip.version,
        "apb_id_code": ip.id_code,
        "license": "Apache-2.0",
        "core_module": ip.core_module,
        "apb_module": ip.apb_module if ip.has_apb else None,
        "parameters": [p.__dict__ for p in core.params] if core else [],
        "core_port_count": len(core.ports) if core else 0,
        "register_count": len(regs),
        "files": files,
        "make_targets": {t: f"make -f Makefile.{ip.name} {t}" for t in ip.targets},
        "doc_sections": [h for lvl, h, _ in split_sections(cat.doc(ip.name)) if lvl == 2],
    }


# --------------------------------------------------------------------------
# Interface and registers
# --------------------------------------------------------------------------

def get_interface(name: str, variant: str = "core") -> dict:
    ip = _ip(name)
    cat = _cat()
    variant = variant.lower()
    if variant not in ("core", "apb"):
        raise ToolError("variant must be 'core' or 'apb'")
    if variant == "apb" and not ip.has_apb:
        raise ToolError(f"{ip.name} has no APB wrapper; use variant='core'")
    mod = ip.core_module if variant == "core" else ip.apb_module
    hdr = parse_header(cat.root / "rtl" / f"{mod}.sv", mod)
    if hdr is None:
        raise ToolError(f"could not read the header of rtl/{mod}.sv")
    if variant == "core":
        notes = {p["name"]: p["apb_mapping"] for p in cat.core_ports(ip.name)}
    else:
        notes = {p["name"]: p["description"] for p in cat.apb_pins(ip.name)}
    return {
        "module": mod,
        "file": f"rtl/{mod}.sv",
        "parameters": [p.__dict__ for p in hdr.params],
        "ports": [
            {"name": p.name, "dir": p.dir, "type": p.type, "unpacked": p.unpacked,
             **({"note": notes[p.name]} if notes.get(p.name) else {})}
            for p in hdr.ports
        ],
        "note_column": "how the APB wrapper drives the port" if variant == "core" else "pin description",
    }


def get_registers(name: str) -> dict:
    ip = _ip(name)
    if not ip.has_apb:
        raise ToolError(f"{ip.name} has no APB register wrapper")
    cat = _cat()
    out = cat.registers(ip.name)
    doc = cat.doc(ip.name)
    out["flags"] = first_table(section_text(doc, "FLAGS"))
    out["programming_sequence"] = section_text(doc, "Programming sequence") or ""
    out["module"] = ip.apb_module
    out["bus"] = "APB4 slave, 32-bit data, 12-bit byte address, zero wait states"
    return out


# --------------------------------------------------------------------------
# Documents
# --------------------------------------------------------------------------

def read_doc(name: str, kind: str = "ip", section: str | None = None) -> dict:
    ip = _ip(name)
    cat = _cat()
    kind = kind.lower()
    if kind not in ("ip", "spec"):
        raise ToolError("kind must be 'ip' (docs/ip, user guide) or 'spec' (docs/spec, cycle-level design spec)")
    text = cat.doc(ip.name, kind)
    path = ip.doc_path if kind == "ip" else ip.spec_path
    if not text:
        raise ToolError(f"{path} does not exist")
    headings = [("#" * lvl) + " " + h for lvl, h, _ in split_sections(text) if lvl]
    if section:
        body = section_text(text, section)
        if body is None:
            raise ToolError(f"no section '{section}' in {path}. Sections: {headings}")
        text = body
    truncated = len(text) > MAX_DOC_CHARS
    return {
        "file": path,
        "sections": headings,
        "text": text[:MAX_DOC_CHARS],
        "truncated": truncated,
        **({"hint": "text was cut; ask for one section at a time"} if truncated else {}),
    }


# --------------------------------------------------------------------------
# Code generation
# --------------------------------------------------------------------------

_IDENT = re.compile(r"^[A-Za-z_]\w*$")


def gen_instance(name: str, variant: str = "apb", instance: str | None = None,
                 params: dict[str, Any] | None = None, prefix: str | None = None) -> dict:
    """SystemVerilog declarations + instantiation of the core or APB wrapper."""
    ip = _ip(name)
    iface = get_interface(ip.name, variant)
    mod = iface["module"]
    instance = instance or f"u_{ip.name.lower()}"
    if not _IDENT.match(instance):
        raise ToolError(f"instance name '{instance}' is not a legal identifier")
    prefix = "" if prefix is None else prefix
    if prefix and not _IDENT.match(prefix + "x"):
        raise ToolError(f"prefix '{prefix}' does not make legal identifiers")
    params = dict(params or {})
    known = {p["name"]: p for p in iface["parameters"]}
    overridable = [k for k, p in known.items() if not p.get("local")]
    unknown = [k for k in params if k not in overridable]
    if unknown:
        raise ToolError(f"{mod} has no overridable parameter(s) {unknown}; it has {overridable}")
    for k, v in params.items():
        if not re.match(r"^[\w'.+\-*/() ]+$", str(v)):
            raise ToolError(f"value for {k} must be a plain SystemVerilog constant expression")

    def pfx(expr: str) -> str:
        if not prefix:
            return expr
        for pname in known:
            expr = re.sub(rf"(?<![\w$']){pname}\b", prefix + pname, expr)
        return expr

    lines = [f"// {ip.display}: {mod} (rtl/{mod}.sv), Apache-2.0 open IP",
             "// Generated by the Open IP agent from the RTL header. The localparams",
             "// mirror the module's parameters so the declared widths match it."]
    decl = []
    for pname, meta in known.items():
        val = params.get(pname, meta["default"])
        ptype = (meta["type"] + " ") if meta["type"] else ""
        decl.append(f"localparam {ptype}{prefix}{pname} = {pfx(str(val))};")
    for p in iface["ports"]:
        t = re.sub(r"^(wire|reg|var|tri)\b\s*", "", p["type"])
        t = re.sub(r"\b(logic|bit|tri|wire)\b\s*", "", t).strip()
        kind = "wire" if p["dir"] == "inout" else "logic"
        decl.append(f"{kind} {pfx(t) + ' ' if t else ''}{prefix}{p['name']}{pfx(p['unpacked'])};")
    lines += decl
    lines.append("")
    plist = [f"    .{k}({prefix}{k})" for k in known if k in params]
    head = f"  {mod}" + (" #(\n" + ",\n".join(plist) + "\n  )" if plist else "")
    lines.append(f"{head} {instance} (")
    w = max((len(p["name"]) for p in iface["ports"]), default=1)
    conns = [f"    .{p['name']:<{w}} ({prefix}{p['name']})" for p in iface["ports"]]
    lines.append(",\n".join(conns))
    lines.append("  );")
    files = [f"rtl/{ip.core_module}.sv"]
    if variant.lower() == "apb":
        files.append(f"rtl/{ip.apb_module}.sv")
    mk = _cat().root / f"Makefile.{ip.name}"
    deps = re.search(r"^DEPS[ \t]*:=[ \t]*(.*)$", mk.read_text(), flags=re.M) if mk.exists() else None
    extra = deps.group(1).split() if deps else []
    return {
        "module": mod,
        "code": "\n".join(lines),
        "rtl_files_to_compile": extra + files,
        "note": "Signals that are protocol pins go to the chip pads or the link partner; "
                "APB pins go to your APB interconnect. Check reset polarity: cores use rst_n, wrappers PRESETN.",
    }


def _field_bits(bits: str) -> tuple[int, int] | None:
    m = re.match(r"^\s*(\d+)\s*(?::\s*(\d+))?\s*$", bits)
    if not m:
        return None
    hi = int(m.group(1))
    lo = int(m.group(2)) if m.group(2) is not None else hi
    return hi, lo


def gen_c_header(name: str, base_addr: str | None = None) -> dict:
    """C header with register offsets, field masks and IRQ bits for the APB wrapper."""
    ip = _ip(name)
    regs = get_registers(ip.name)
    P = re.sub(r"\W", "_", ip.name).upper()
    out = [
        "/* SPDX-License-Identifier: Apache-2.0 */",
        f"/* {ip.display} ({ip.apb_module}) register map, generated by the Open IP agent */",
        f"/* from docs/ip/{ip.name}.md. APB4, 32-bit registers. */",
        f"#ifndef {P}_REGS_H", f"#define {P}_REGS_H", "", "#include <stdint.h>", "",
    ]
    if base_addr:
        if not re.match(r"^(0[xX][0-9a-fA-F]+|\d+)[uUlL]*$", base_addr.strip()):
            raise ToolError("base_addr must be a number such as 0x40010000")
        out += [f"#ifndef {P}_BASE", f"#define {P}_BASE {base_addr.strip()}u", "#endif", ""]
    for r in regs["registers"]:
        rn = re.sub(r"\W", "_", r["name"]).upper()
        if not rn:
            continue
        out.append(f"#define {P}_{rn}_OFFSET 0x{int(r['offset'], 16):03X}u  /* {r['access']}, reset {r['reset']}: {_short(r['description'], 70)} */")
        if base_addr:
            out.append(f"#define {P}_{rn} (*(volatile uint32_t *)({P}_BASE + {P}_{rn}_OFFSET))")
    out.append("")
    for f in regs["fields"]:
        fname = f["field"].strip("`")
        hb = _field_bits(f["bits"])
        if not hb or not _IDENT.match(fname):
            continue
        hi, lo = hb
        rn = re.sub(r"\W", "_", f["register"]).upper()
        fn = fname.upper()
        width = hi - lo + 1
        mask = ((1 << width) - 1) << lo
        out.append(f"#define {P}_{rn}_{fn}_SHIFT {lo}u")
        out.append(f"#define {P}_{rn}_{fn}_MASK  0x{mask:08X}u")
    irq_rows = regs.get("interrupts") or []
    if irq_rows:
        out.append("")
        out.append("/* IRQ_STATUS / IRQ_ENABLE bits */")
        for row in irq_rows:
            b, n = row.get("Bit", ""), row.get("Name", "")
            if b.isdigit() and _IDENT.match(n):
                out.append(f"#define {P}_IRQ_{n.upper()} (1u << {b})")
    if regs.get("flags"):
        out.append("")
        out.append("/* FLAGS bits */")
        for row in regs["flags"]:
            b, n = row.get("Bit", ""), row.get("Name", "")
            if b.isdigit() and _IDENT.match(n):
                out.append(f"#define {P}_FLAG_{n.upper()} (1u << {b})")
    out += ["", f"#endif /* {P}_REGS_H */", ""]
    return {"file_name": f"{ip.name.lower()}_regs.h", "code": "\n".join(out)}


# --------------------------------------------------------------------------
# Running the IP's own flows
# --------------------------------------------------------------------------

_TOOLS_FOR = {"sim": ["iverilog"], "apb": ["iverilog", "yosys"], "syn": ["yosys"], "func": ["iverilog"]}


def run_flow(name: str, target: str = "sim", timeout_s: int = 600) -> dict:
    """Run ``make -f Makefile.<IP> <target>`` in the repository and report PASS/FAIL."""
    ip = _ip(name)
    if target not in ip.targets:
        raise ToolError(f"Makefile.{ip.name} has no target '{target}'; it has {ip.targets}")
    missing = [t for t in _TOOLS_FOR.get(target, []) + ["make"] if shutil.which(t) is None]
    if missing:
        raise ToolError(
            f"{', '.join(missing)} not installed on this machine. See README 'Setup' "
            f"(Icarus Verilog 12+, Yosys 0.33+), or run `bash setup_tools.sh`.")
    timeout_s = max(30, min(int(timeout_s), 3600))
    cmd = ["make", "-f", f"Makefile.{ip.name}", target]
    try:
        proc = subprocess.run(cmd, cwd=_cat().root, capture_output=True, text=True, timeout=timeout_s)
    except subprocess.TimeoutExpired:
        return {"command": " ".join(cmd), "status": "TIMEOUT", "timeout_s": timeout_s}
    log = (proc.stdout or "") + (proc.stderr or "")
    passed_line = any("TEST PASSED" in l for l in log.splitlines())
    errors = [l for l in log.splitlines() if re.search(r"\bERROR\b|TEST FAILED", l)]
    if proc.returncode != 0 or errors:
        status = "FAIL"
    elif target in ("sim", "apb", "func") and not passed_line:
        status = "FAIL"
    else:
        status = "PASS"
    tail = log.splitlines()[-40:]
    return {"command": " ".join(cmd), "status": status, "returncode": proc.returncode,
            "error_lines": errors[:20], "log_tail": "\n".join(tail)}


# --------------------------------------------------------------------------
# Registry
# --------------------------------------------------------------------------

def _schema(props: dict, required: list[str]) -> dict:
    return {"type": "object", "properties": props, "required": required, "additionalProperties": False}


_NAME = {"type": "string", "description": "IP name as in Makefile.<IP> (e.g. 'UART', 'AXI4_Lite'); display names and loose spellings such as 'axi4-lite' also work"}

TOOLS: list[dict] = [
    {
        "name": "list_ips",
        "description": "List the open IPs in this repository (Apache-2.0), optionally only one catalog category. Returns name, display name and category of each IP plus the category counts.",
        "input_schema": _schema({"category": {"type": "string", "description": "substring of a category, e.g. 'USB', 'Memory', 'Security'"}}, []),
        "fn": list_ips,
    },
    {
        "name": "search_ips",
        "description": "Find open IPs by keywords (protocol, function, feature), e.g. 'serial flash', 'automotive bus', 'post-quantum'. Returns ranked IPs with a short summary.",
        "input_schema": _schema({"query": {"type": "string"}, "limit": {"type": "integer", "description": "max results, default 8"}}, ["query"]),
        "fn": search_ips,
    },
    {
        "name": "get_ip",
        "description": "Overview card of one IP: title, summary, version, parameters, files, make targets and the sections of its user guide.",
        "input_schema": _schema({"name": _NAME}, ["name"]),
        "fn": get_ip,
    },
    {
        "name": "get_interface",
        "description": "Parameters and ports of an IP, read from the RTL module header. variant='core' is <IP>_top (raw protocol core); variant='apb' is <IP>_apb (APB4 register wrapper with pass-through protocol pins).",
        "input_schema": _schema({"name": _NAME, "variant": {"type": "string", "enum": ["core", "apb"]}}, ["name"]),
        "fn": get_interface,
    },
    {
        "name": "get_registers",
        "description": "APB register map of an IP: offsets, access, reset values, fields, interrupt bits, FLAGS bits and the programming sequence.",
        "input_schema": _schema({"name": _NAME}, ["name"]),
        "fn": get_registers,
    },
    {
        "name": "read_doc",
        "description": "Read an IP's documentation. kind='ip' is the user guide (docs/ip); kind='spec' is the cycle-level design spec (docs/spec). Pass section (heading text, e.g. 'Timing', 'Programming sequence', 'Errors') to read one section.",
        "input_schema": _schema({"name": _NAME, "kind": {"type": "string", "enum": ["ip", "spec"]}, "section": {"type": "string"}}, ["name"]),
        "fn": read_doc,
    },
    {
        "name": "gen_instance",
        "description": "Generate SystemVerilog signal declarations and an instantiation of an IP (core or APB wrapper), with optional parameter overrides, instance name and signal prefix. Also returns the RTL files to compile.",
        "input_schema": _schema({
            "name": _NAME,
            "variant": {"type": "string", "enum": ["core", "apb"], "description": "default 'apb'"},
            "instance": {"type": "string", "description": "instance name, default u_<ip>"},
            "params": {"type": "object", "description": "parameter overrides, e.g. {\"BAUD\": \"921_600\"}", "additionalProperties": {"type": ["string", "integer"]}},
            "prefix": {"type": "string", "description": "prefix for the declared signals, e.g. 'uart0_'"},
        }, ["name"]),
        "fn": gen_instance,
    },
    {
        "name": "gen_c_header",
        "description": "Generate a C header for driver software: register offsets, field shift/mask macros, IRQ and FLAGS bit macros; with base_addr also volatile register accessors.",
        "input_schema": _schema({"name": _NAME, "base_addr": {"type": "string", "description": "APB base address, e.g. '0x40010000'"}}, ["name"]),
        "fn": gen_c_header,
    },
    {
        "name": "run_flow",
        "description": "Run one of the IP's own build flows in the repository: 'sim' (core self-checking testbench, Icarus), 'apb' (APB wrapper testbench + Yosys), 'syn' (Yosys synthesis), 'func' where present. Needs Icarus Verilog / Yosys installed. Returns PASS/FAIL and the log tail.",
        "input_schema": _schema({"name": _NAME, "target": {"type": "string", "enum": ["sim", "apb", "syn", "func"]}, "timeout_s": {"type": "integer"}}, ["name"]),
        "fn": run_flow,
    },
]

TOOL_FNS: dict[str, Callable[..., Any]] = {t["name"]: t["fn"] for t in TOOLS}


def tool_specs() -> list[dict]:
    """Tool definitions without the Python callables (for MCP / the Claude API)."""
    return [{k: v for k, v in t.items() if k != "fn"} for t in TOOLS]


def call_tool(name: str, args: dict | None) -> Any:
    fn = TOOL_FNS.get(name)
    if fn is None:
        raise ToolError(f"unknown tool '{name}'")
    try:
        return fn(**(args or {}))
    except TypeError as e:
        raise ToolError(f"bad arguments for {name}: {e}") from e
