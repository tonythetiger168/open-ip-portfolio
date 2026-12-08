# SPDX-License-Identifier: Apache-2.0
"""Read-only index of the open IP in this repository.

Everything is derived from files that already exist in the tree, so the index
can never drift from the IP it describes:

* ``Makefile.<IP>``        - the list of IPs and their build targets
* ``README.md``            - display name and catalog category of each IP
* ``docs/ip/<IP>.md``      - title, overview, parameters, pins, ports, registers
* ``docs/spec/<IP>.md``    - cycle-level design spec (optional)
* ``scripts/apb/specs/<IP>.json`` - ID code and version of the APB wrapper

Only the public, Apache-2.0 IP of this repository is indexed. Commercial IP
lives in a separate repository and is never read here.
"""

from __future__ import annotations

import json
import re
from dataclasses import dataclass, field
from functools import lru_cache
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]


# --------------------------------------------------------------------------
# Markdown helpers
# --------------------------------------------------------------------------

def split_sections(text: str) -> list[tuple[int, str, str]]:
    """Split markdown into (level, heading, body) tuples, fenced code aware."""
    sections: list[tuple[int, str, list[str]]] = [(0, "", [])]
    in_fence = False
    for line in text.splitlines():
        if line.startswith("```"):
            in_fence = not in_fence
        m = None if in_fence else re.match(r"^(#{1,6})\s+(.*?)\s*$", line)
        if m:
            sections.append((len(m.group(1)), m.group(2), []))
        else:
            sections[-1][2].append(line)
    return [(lvl, head, "\n".join(body).strip("\n")) for lvl, head, body in sections]


def section_text(text: str, heading: str) -> str | None:
    """Body of the first section whose heading matches (case-insensitive),
    including its subsections."""
    want = heading.strip().lower()
    secs = split_sections(text)
    for i, (lvl, head, body) in enumerate(secs):
        h = head.lower()
        if h == want or h.lstrip("0123456789. ") == want or want in h:
            out = [body]
            for lvl2, head2, body2 in secs[i + 1:]:
                if lvl2 <= lvl:
                    break
                out.append(f"{'#' * lvl2} {head2}\n{body2}")
            return "\n\n".join(s for s in out if s).strip()
    return None


def _split_row(line: str) -> list[str]:
    # split on | that is not escaped as \|
    cells = re.split(r"(?<!\\)\|", line.strip())
    if cells and cells[0] == "":
        cells = cells[1:]
    if cells and cells[-1] == "":
        cells = cells[:-1]
    return [c.strip().replace("\\|", "|") for c in cells]


def first_table(body: str | None) -> list[dict[str, str]]:
    """Rows of the first markdown table in ``body`` as dicts keyed by header."""
    if not body:
        return []
    lines = body.splitlines()
    for i in range(len(lines) - 1):
        if lines[i].lstrip().startswith("|") and re.match(r"^\s*\|[\s:|-]+\|\s*$", lines[i + 1]):
            header = [h.strip("`") for h in _split_row(lines[i])]
            rows = []
            for line in lines[i + 2:]:
                if not line.lstrip().startswith("|"):
                    break
                cells = _split_row(line)
                rows.append({h: (cells[k] if k < len(cells) else "") for k, h in enumerate(header)})
            return rows
    return []


def _tick(s: str) -> str:
    return s.strip().strip("`")


# --------------------------------------------------------------------------
# Data model
# --------------------------------------------------------------------------

@dataclass
class IP:
    name: str
    display: str
    category: str
    title: str
    summary: str
    version: str = ""
    id_code: str = ""
    targets: list[str] = field(default_factory=list)
    has_spec: bool = False
    has_apb: bool = False

    # paths relative to the repo root
    @property
    def doc_path(self) -> str:
        return f"docs/ip/{self.name}.md"

    @property
    def spec_path(self) -> str:
        return f"docs/spec/{self.name}.md"

    @property
    def core_module(self) -> str:
        return f"{self.name}_top"

    @property
    def apb_module(self) -> str:
        return f"{self.name}_apb"

    def brief(self) -> dict:
        return {
            "name": self.name,
            "display": self.display,
            "category": self.category,
            "summary": self.summary,
        }


class Catalog:
    def __init__(self, root: Path | str = REPO_ROOT):
        self.root = Path(root)
        self.ips: dict[str, IP] = {}
        self._doc_cache: dict[str, str] = {}
        self._load()

    # ---------------- loading ----------------

    def _readme_catalog(self) -> dict[str, tuple[str, str]]:
        """IP name -> (display name, category) from the README catalog."""
        out: dict[str, tuple[str, str]] = {}
        readme = self.root / "README.md"
        if not readme.exists():
            return out
        in_catalog = False
        category = ""
        for line in readme.read_text(encoding="utf-8").splitlines():
            if line.startswith("## "):
                in_catalog = line.startswith("## IP catalog")
                continue
            if not in_catalog:
                continue
            if line.startswith("### "):
                category = re.sub(r"\s*\(\d+\)\s*$", "", line[4:]).strip()
                continue
            m = re.search(r"make -f Makefile\.(\S+?) ", line)
            if m and line.startswith("|"):
                out[m.group(1)] = (_split_row(line)[0], category)
        return out

    def _load(self) -> None:
        readme = self._readme_catalog()
        for mk in sorted(self.root.glob("Makefile.*")):
            name = mk.name[len("Makefile."):]
            mk_text = mk.read_text(encoding="utf-8", errors="replace")
            targets = re.findall(r"^([a-z_]+):", mk_text, flags=re.M)
            targets = [t for t in targets if t not in ("all", "clean", ".PHONY")]
            doc = self.doc(name)
            title, summary = name, ""
            if doc:
                m = re.search(r"^# (.+)$", doc, flags=re.M)
                if m:
                    title = m.group(1).strip()
                ov = section_text(doc, "Overview") or ""
                para = ov.split("\n\n")[0] if ov else ""
                summary = " ".join(para.split())
            display, category = readme.get(name, (name.replace("_", " "), "Uncategorised"))
            version = id_code = ""
            spec_json = self.root / "scripts" / "apb" / "specs" / f"{name}.json"
            if spec_json.exists():
                try:
                    js = json.loads(spec_json.read_text(encoding="utf-8"))
                    version = str(js.get("version", ""))
                    id_code = str(js.get("code", ""))
                except (ValueError, OSError):
                    pass
            self.ips[name] = IP(
                name=name,
                display=display,
                category=category,
                title=title,
                summary=summary or title,
                version=version,
                id_code=id_code,
                targets=targets,
                has_spec=(self.root / "docs" / "spec" / f"{name}.md").exists(),
                has_apb=(self.root / "rtl" / f"{name}_apb.sv").exists(),
            )

    # ---------------- access ----------------

    def doc(self, name: str, kind: str = "ip") -> str:
        key = f"{kind}:{name}"
        if key not in self._doc_cache:
            sub = "ip" if kind == "ip" else "spec"
            p = self.root / "docs" / sub / f"{name}.md"
            self._doc_cache[key] = p.read_text(encoding="utf-8") if p.exists() else ""
        return self._doc_cache[key]

    @staticmethod
    def _norm(s: str) -> str:
        return re.sub(r"[^a-z0-9]", "", s.lower())

    def resolve(self, query: str) -> IP | None:
        """Find an IP by exact name, display name, or a loose spelling
        (case, spaces, dashes and underscores ignored)."""
        if query in self.ips:
            return self.ips[query]
        q = self._norm(query)
        for ip in self.ips.values():
            if q in (self._norm(ip.name), self._norm(ip.display)):
                return ip
        # unique prefix match, e.g. "ARM_Serial" -> ARM_Serial_Wire_Debug
        cands = [ip for ip in self.ips.values() if self._norm(ip.name).startswith(q)]
        return cands[0] if len(cands) == 1 else None

    def suggestions(self, query: str, n: int = 5) -> list[str]:
        return [h["name"] for h in self.search(query, limit=n)]

    def categories(self) -> dict[str, int]:
        out: dict[str, int] = {}
        for ip in self.ips.values():
            out[ip.category] = out.get(ip.category, 0) + 1
        return out

    def search(self, query: str, limit: int = 10) -> list[dict]:
        """Keyword search over name, display name, category, title and overview."""
        words = [w for w in re.split(r"[\s,/]+", query.lower()) if w]
        if not words:
            return []
        scored = []
        for ip in self.ips.values():
            name_l = ip.name.lower()
            disp_l = ip.display.lower()
            head = f"{name_l} {disp_l} {ip.category.lower()} {ip.title.lower()}"
            body = (section_text(self.doc(ip.name), "Overview") or "").lower()
            score = 0.0
            for w in words:
                wn = self._norm(w)
                if wn and wn in (self._norm(ip.name), self._norm(ip.display)):
                    score += 10
                elif wn and (self._norm(ip.name).startswith(wn) or self._norm(ip.display).startswith(wn)):
                    score += 6
                if w in head:
                    score += 3
                score += min(body.count(w), 5) * 0.5
            if len(words) > 1 and all(w in head or w in body for w in words):
                score += 4  # every keyword present somewhere
            if score > 0:
                scored.append((score, ip))
        scored.sort(key=lambda t: (-t[0], t[1].name))
        return [dict(ip.brief(), score=round(s, 1)) for s, ip in scored[:limit]]

    # ---------------- structured views of docs/ip ----------------

    def parameters(self, name: str) -> list[dict]:
        return [
            {"name": _tick(r.get("Parameter", "")), "type": r.get("Type", ""), "default": _tick(r.get("Default", ""))}
            for r in first_table(section_text(self.doc(name), "Parameters"))
        ]

    def core_ports(self, name: str) -> list[dict]:
        return [
            {"name": _tick(r.get("Port", "")), "dir": r.get("Dir", ""), "width": r.get("Width", ""),
             "apb_mapping": r.get("In the APB wrapper", "")}
            for r in first_table(section_text(self.doc(name), "Core ports"))
        ]

    def apb_pins(self, name: str) -> list[dict]:
        return [
            {"name": _tick(r.get("Pin", "")), "dir": r.get("Dir", ""), "width": r.get("Width", ""),
             "description": r.get("Description", "")}
            for r in first_table(section_text(self.doc(name), "Wrapper pins"))
        ]

    def registers(self, name: str) -> dict:
        doc = self.doc(name)
        regs = [
            {"offset": r.get("Offset", ""), "name": r.get("Name", ""), "access": r.get("Access", ""),
             "reset": r.get("Reset", ""), "description": r.get("Description", "")}
            for r in first_table(section_text(doc, "Register map"))
        ]
        fields = [
            {"register": r.get("Register", ""), "bits": r.get("Bits", ""), "field": r.get("Field", ""),
             "access": r.get("Access", ""), "reset": r.get("Reset", ""), "description": r.get("Description", "")}
            for r in first_table(section_text(doc, "Fields"))
        ]
        irqs = first_table(section_text(doc, "Interrupts"))
        return {"registers": regs, "fields": fields, "interrupts": irqs}


@lru_cache(maxsize=4)
def get_catalog(root: str | None = None) -> Catalog:
    return Catalog(Path(root) if root else REPO_ROOT)


if __name__ == "__main__":  # pragma: no cover - manual inspection aid
    import sys

    cat = get_catalog()
    if len(sys.argv) > 1:
        ip = cat.resolve(sys.argv[1])
        print(json.dumps(ip.__dict__ if ip else None, indent=2, ensure_ascii=False))
    else:
        print(f"{len(cat.ips)} IPs")
        print(json.dumps(cat.categories(), indent=2, ensure_ascii=False))
