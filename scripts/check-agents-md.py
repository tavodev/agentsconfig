#!/usr/bin/env python3
"""Guardrail for AGENTS.md size, CLAUDE.md shim, and doc/path links.

Fails if AGENTS.md exceeds the line/byte budget (preventing silent truncation in
Codex's 32 KiB project_doc_max_bytes or stricter agent harnesses), if CLAUDE.md
diverges from a single-line @AGENTS.md import, or if local links/paths rot.
"""
import os
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MAX_LINES = 150
MAX_BYTES = 12_288  # 12 KiB
DOCS_TO_VERIFY = [ROOT / "AGENTS.md", ROOT / "docs" / "ARCHITECTURE.md"]
PATH_RE = re.compile(r"`((?:docs|scripts|Sources|Tests|UITests)/[A-Za-z0-9_./-]+\.(?:md|py|swift))`")
LINK_RE = re.compile(r"\[[^\]]+\]\(([^)]+)\)")


def check() -> list[str]:
    errors: list[str] = []
    agents_path = ROOT / "AGENTS.md"
    if not agents_path.is_file():
        return ["AGENTS.md is missing"]

    raw = agents_path.read_bytes()
    text = raw.decode("utf-8")
    lines = text.splitlines()
    if len(lines) > MAX_LINES:
        errors.append(f"AGENTS.md has {len(lines)} lines (limit: {MAX_LINES})")
    if len(raw) > MAX_BYTES:
        errors.append(f"AGENTS.md is {len(raw)} bytes (limit: {MAX_BYTES})")

    claude_path = ROOT / "CLAUDE.md"
    if claude_path.exists():
        claude_text = claude_path.read_text("utf-8").strip()
        if claude_text != "@AGENTS.md":
            errors.append(
                f"CLAUDE.md must be a single-line '@AGENTS.md' shim (found {claude_text!r})"
            )

    for doc in DOCS_TO_VERIFY:
        if not doc.is_file():
            errors.append(f"Missing expected doc: {doc.relative_to(ROOT)}")
            continue
        doc_text = doc.read_text("utf-8")
        no_fences = re.sub(r"```.*?```", "", doc_text, flags=re.DOTALL)

        for target in LINK_RE.findall(no_fences):
            if target.startswith(("http://", "https://", "mailto:", "#")):
                continue
            target_path = target.split("#", 1)[0]
            if not target_path:
                continue
            resolved = (doc.parent / target_path).resolve()
            if not resolved.exists():
                errors.append(f"Broken link in {doc.relative_to(ROOT)}: {target}")

        for rel in sorted(set(PATH_RE.findall(no_fences))):
            if not (ROOT / rel).exists():
                errors.append(f"Missing path in {doc.relative_to(ROOT)}: {rel}")

    return errors


def main() -> int:
    errors = check()
    agents = ROOT / "AGENTS.md"
    raw = agents.read_bytes() if agents.is_file() else b""
    n_lines = len(raw.decode("utf-8", errors="ignore").splitlines())
    if errors:
        for err in errors:
            print(f"FAIL: {err}", file=sys.stderr)
        return 1
    print(
        f"OK: AGENTS.md ({n_lines}/{MAX_LINES} lines, {len(raw)}/{MAX_BYTES} bytes, "
        f"~{(len(raw) + 3) // 4} est. tokens), CLAUDE.md shim, and doc links verified."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
