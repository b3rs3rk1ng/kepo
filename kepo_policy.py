#!/usr/bin/env python3
"""Shared identity policy configured by each deployment, never by source code."""
import os
import sys


def allowed_dm_ids() -> set[str]:
    allowed = {value.strip() for value in os.environ.get("KEPO_ALLOWED_DM_IDS", "").split(",") if value.strip()}
    owner = os.environ.get("ADMIN_USER_ID", "").strip()
    if owner:
        allowed.add(owner)
    return allowed


if __name__ == "__main__":
    raise SystemExit(0 if len(sys.argv) == 2 and sys.argv[1] in allowed_dm_ids() else 1)
