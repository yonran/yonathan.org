#!/usr/bin/env python3
"""Transient migration of old cobalt<0.11.0-era frontmatter (extends:, bare date:,
custom top-level keys) to the schema cobalt>=0.11.0 expects (layout:,
published_date:, custom keys nested under data:). Only touches files whose
frontmatter starts with 'extends:'. Preserves body content exactly.
Used only as a working-tree patch for commits 1c7fd87/ecb7178 - never
committed to the real source, matching the .cobalt.yml duplicate-key
workaround already applied for the same build.
"""
import sys, re
from datetime import datetime

KNOWN = {"permalink", "slug", "title", "description", "excerpt", "categories",
         "excerpt_separator", "published_date", "format", "layout", "is_draft", "data"}

DATE_FORMATS = ["%d %B %Y %H:%M:%S %z", "%d %b %Y %H:%M:%S %z"]

def reformat_date(v):
    v = v.strip()
    for fmt in DATE_FORMATS:
        try:
            dt = datetime.strptime(v, fmt)
            off = dt.strftime("%z")
            off = off[:3] + ":" + off[3:] if False else off  # cobalt uses -0700 style, no colon (matches sample)
            return dt.strftime("%Y-%m-%d %H:%M:%S ") + off
        except ValueError:
            continue
    raise ValueError(f"unrecognized date format: {v!r}")

def migrate(path):
    with open(path) as f:
        text = f.read()
    if not text.startswith("extends:"):
        return False

    # split frontmatter (no leading ---, ends at a line that is exactly ---) from body
    lines = text.split("\n")
    fm_lines = []
    body_start = None
    for i, l in enumerate(lines):
        if l.strip() == "---":
            body_start = i + 1
            break
        fm_lines.append(l)
    if body_start is None:
        raise ValueError(f"{path}: no closing --- found")
    body = "\n".join(lines[body_start:])

    known_out = {}
    data_out = {}
    order = ["layout", "title", "published_date", "is_draft"]
    for l in fm_lines:
        if not l.strip():
            continue
        key, _, val = l.partition(":")
        key = key.strip()
        val = val.strip()
        if key == "extends":
            known_out["layout"] = val
        elif key == "date":
            known_out["published_date"] = reformat_date(val)
        elif key == "draft":
            known_out["is_draft"] = val
        elif key in KNOWN:
            known_out[key] = val
        else:
            data_out[key] = val

    norm_path = path[2:] if path.startswith("./") else path
    is_post = norm_path.startswith("posts/") and "draft-template" not in norm_path and "post-1.md" not in norm_path
    if is_post:
        data_out = {"is_post": "true", **data_out}

    out_lines = []
    if "layout" in known_out:
        out_lines.append(f"layout: {known_out['layout']}")
        out_lines.append("")
    for k in order:
        if k == "layout":
            continue
        if k in known_out:
            out_lines.append(f"{k}: {known_out[k]}")
    for k, v in known_out.items():
        if k not in order:
            out_lines.append(f"{k}: {v}")
    if data_out:
        out_lines.append("data:")
        for k, v in data_out.items():
            out_lines.append(f"  {k}: {v}")
    out_lines.append("---")

    new_text = "\n".join(out_lines) + "\n" + body
    with open(path, "w") as f:
        f.write(new_text)
    return True

if __name__ == "__main__":
    changed = []
    for path in sys.argv[1:]:
        try:
            if migrate(path):
                changed.append(path)
        except Exception as e:
            print(f"ERROR migrating {path}: {e}", file=sys.stderr)
            sys.exit(1)
    print("migrated: " + ", ".join(changed) if changed else "no files needed migration")
