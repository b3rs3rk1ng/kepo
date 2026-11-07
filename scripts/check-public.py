#!/usr/bin/env python3
"""Check the Git-tracked boundary for private runtime data and identifiers."""
import ipaddress
import re
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def check_files() -> list[str]:
    paths = subprocess.check_output(["git", "-C", str(ROOT), "ls-files", "-z"]).decode().split("\0")
    failures = []
    forbidden = {"AGENTS.md", "CLAUDE.md", "GEMINI.md", "mission.md", "memory.md", "threads.md"}
    private_dirs = {"people", "team", "notes", "instances", ".state", "archive", "public", "work", ".github"}
    for name in filter(None, paths):
        path = Path(name)
        if (name in forbidden or path.parts[0] in private_dirs
                or path.name.startswith(("vigia.env", ".env"))
                or path.suffix in {".key", ".pem", ".log", ".sqlite", ".sqlite3"}):
            failures.append(f"{name}: private runtime data or workflow is tracked")
            continue
        data = subprocess.check_output(["git", "-C", str(ROOT), "show", f":{name}"]).decode("utf-8")
        for n, line in enumerate(data.splitlines(), 1):
            reasons = []
            if re.search(r"/" r"home/" r"[^/%$\s\"']+", line):
                reasons.append("deployment-specific home path")
            for address in re.findall(r"(?<![\w.])(?:\d{1,3}\.){3}\d{1,3}(?![\w.])", line):
                try:
                    ip = ipaddress.ip_address(address)
                except ValueError:
                    continue
                if not ip.is_loopback and not ip.is_unspecified:
                    reasons.append("hardcoded network address")
            for email in re.findall(r"[\w.+-]+@[\w.-]+\.[A-Za-z]{2,}", line):
                domain = email.split("@", 1)[1]
                if domain not in {"example.test", "example.com", "example.org", "example.net"}:
                    reasons.append("non-example email address")
            for identifier in re.findall(r"\b[0-9a-fA-F]{24}\b", line):
                if len(set(identifier.lower())) > 1:
                    reasons.append("non-synthetic workspace identifier")
            if re.search(r"-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----", line):
                reasons.append("private key")
            if reasons:
                failures.append(f"{name}:{n}: {', '.join(sorted(set(reasons)))}")
    return failures


if __name__ == "__main__":
    failures = check_files()
    for failure in failures:
        print(failure)
    if failures:
        raise SystemExit(1)
    print("Public-content boundary: OK")
