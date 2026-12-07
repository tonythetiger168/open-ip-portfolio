# SPDX-License-Identifier: Apache-2.0
"""Small parser for ANSI-style SystemVerilog module headers.

It reads only the ``module NAME #(...) (...);`` header of a file, which is all
the agent needs to write an instantiation template. It is not a full
SystemVerilog parser: it relies on the repository's style (ANSI ports, one
module header per file, parameters in a ``#( )`` list).
"""

from __future__ import annotations

import re
from dataclasses import dataclass
from pathlib import Path


@dataclass
class Param:
    name: str
    type: str
    default: str
    local: bool = False  # declared with localparam in the header: not overridable


@dataclass
class Port:
    name: str
    dir: str
    type: str      # e.g. "logic [7:0]"
    packed: str    # e.g. "[7:0]" or ""
    unpacked: str  # e.g. "[4]" or ""


@dataclass
class ModuleHeader:
    name: str
    params: list[Param]
    ports: list[Port]


def _strip_comments(text: str) -> str:
    text = re.sub(r"/\*.*?\*/", " ", text, flags=re.S)
    return re.sub(r"//[^\n]*", "", text)


def _balanced(text: str, start: int) -> int:
    """Index just after the ')' that closes the '(' at ``start``."""
    depth = 0
    for i in range(start, len(text)):
        c = text[i]
        if c == "(":
            depth += 1
        elif c == ")":
            depth -= 1
            if depth == 0:
                return i + 1
    raise ValueError("unbalanced parentheses in module header")


def _split_top(text: str, sep: str = ",") -> list[str]:
    """Split on ``sep`` outside of (), [], {}."""
    out, depth, cur = [], 0, []
    for c in text:
        if c in "([{":
            depth += 1
        elif c in ")]}":
            depth -= 1
        if c == sep and depth == 0:
            out.append("".join(cur))
            cur = []
        else:
            cur.append(c)
    if "".join(cur).strip():
        out.append("".join(cur))
    return [s.strip() for s in out if s.strip()]


def parse_header(path: Path, module: str | None = None) -> ModuleHeader | None:
    if not path.exists():
        return None
    text = _strip_comments(path.read_text(encoding="utf-8", errors="replace"))
    pat = rf"\bmodule\s+({re.escape(module) if module else r'\w+'})\b"
    m = re.search(pat, text)
    if not m:
        return None
    name = m.group(1)
    i = m.end()
    params: list[Param] = []
    # optional import list: module X import pkg::*; #(...)
    rest = text[i:]
    j = 0
    while rest[j].isspace():
        j += 1
    if rest[j] == "#":
        k = rest.index("(", j)
        end = _balanced(rest, k)
        params = _parse_params(rest[k + 1:end - 1])
        j = end
    k = rest.index("(", j)
    end = _balanced(rest, k)
    ports = _parse_ports(rest[k + 1:end - 1])
    return ModuleHeader(name, params, ports)


def _parse_params(body: str) -> list[Param]:
    out: list[Param] = []
    ptype = ""
    local = False
    for item in _split_top(body):
        kw = re.match(r"^\s*(parameter|localparam)\b", item)
        if kw:
            local = kw.group(1) == "localparam"
            ptype = ""
        item = re.sub(r"^\s*(parameter|localparam)\b", "", item).strip()
        if "=" not in item:
            continue
        lhs, rhs = item.split("=", 1)
        toks = lhs.split()
        if not toks:
            continue
        pname = toks[-1]
        if len(toks) > 1:
            ptype = " ".join(toks[:-1])
        out.append(Param(pname, ptype or "", " ".join(rhs.split()), local))
    return out


_DIRS = ("input", "output", "inout")


def _parse_ports(body: str) -> list[Port]:
    out: list[Port] = []
    cur_dir, cur_type, cur_packed = "", "", ""
    for item in _split_top(body):
        item = " ".join(item.split())
        m = re.match(r"^(input|output|inout)\b\s*(.*)$", item)
        if m:
            cur_dir = m.group(1)
            rest = m.group(2)
            # everything up to the last identifier (plus optional unpacked dims) is the type
            mm = re.match(r"^(.*?)\s*([A-Za-z_]\w*)\s*((?:\[[^\]]*\]\s*)*)$", rest)
            if not mm:
                continue
            tpart, pname, unpacked = mm.group(1), mm.group(2), mm.group(3).replace(" ", "")
            cur_type = tpart.strip()
            pk = re.findall(r"\[[^\]]*\]", cur_type)
            cur_packed = "".join(pk)
        else:
            mm = re.match(r"^([A-Za-z_]\w*)\s*((?:\[[^\]]*\]\s*)*)$", item)
            if not mm or not cur_dir:
                continue
            pname, unpacked = mm.group(1), mm.group(2).replace(" ", "")
        out.append(Port(pname, cur_dir, cur_type, cur_packed, unpacked))
    return out
