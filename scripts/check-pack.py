#!/usr/bin/env python3
"""Inspect the 64 KiB header of local or remote .basalt packs for sm86-rtx3060 compatibility."""

import argparse
import json
import os
import struct
import sys
import urllib.request

HEADER_BYTES = 64 * 1024
MAGIC = b"BASALTMF"
REQUIRED_BASE = ("dense", "dense.index", "experts", "experts.layout", "gguf", "meta")
UPSTREAM_INCOMPAT_SECTIONS = ("hc_fp8", "dense_i8", "head_i8")
STQ_SECTIONS = ("gguf", "stq", "stq.layout", "meta")  # Muse Glimmer 1.5, dense STQ-Trellis PAIR1


def read_header(target: str) -> bytes:
    if target.startswith(("http://", "https://")):
        req = urllib.request.Request(target, headers={"Range": f"bytes=0-{HEADER_BYTES - 1}"})
        with urllib.request.urlopen(req, timeout=30) as resp:
            data = resp.read(HEADER_BYTES)
    else:
        with open(target, "rb") as f:
            data = f.read(HEADER_BYTES)
    if len(data) < 64:
        raise ValueError(f"Header too short ({len(data)} bytes)")
    return data


def parse_header(data: bytes) -> dict:
    magic, version, n_sections, file_bytes = struct.unpack_from("<8sIIQ", data, 0)
    if magic != MAGIC:
        raise ValueError(f"Invalid magic {magic!r}; expected {MAGIC!r}")
    if version != 2:
        raise ValueError(f"Unsupported .basalt version {version}; port requires version 2")

    sections = []
    for i in range(n_sections):
        off_hdr = 64 + 128 * i
        if off_hdr + 128 > len(data):
            raise ValueError(f"Header truncated at section {i}")
        raw_name = data[off_hdr : off_hdr + 64]
        name = raw_name.split(b"\0", 1)[0].decode("utf-8", errors="replace")
        sec_off, sec_bytes = struct.unpack_from("<QQ", data, off_hdr + 64)
        sections.append({"name": name, "offset": sec_off, "bytes": sec_bytes})

    return {
        "version": version,
        "n_sections": n_sections,
        "file_bytes": file_bytes,
        "sections": sections,
    }


def evaluate_compatibility(parsed: dict) -> dict:
    names = {s["name"] for s in parsed["sections"]}
    reasons = []
    warnings = []

    if "stq" in names:
        missing = [s for s in STQ_SECTIONS if s not in names]
        return {
            "engine": "sm86-glimmer-rtx3090",
            "compatible": not missing,
            "reasons": [f"Missing required STQ sections: {', '.join(missing)}"] if missing else [],
            "warnings": ["Vision tower and drafter are tensors of 'gguf'; the engine checks them and the codebook at load."],
            "vision": [],
            "drafters": [],
            "has_hc8": False,
            "upstream_only_sections": [],
        }

    missing_base = [s for s in REQUIRED_BASE if s not in names]
    if missing_base:
        reasons.append(f"Missing required base sections: {', '.join(missing_base)}")

    has_hc8 = "hc8" in names
    upstream_only = [s for s in UPSTREAM_INCOMPAT_SECTIONS if s in names]

    if not has_hc8:
        if upstream_only:
            reasons.append(
                f"Incompatible with sm86-rtx3060@bf3dceaf: missing 'hc8' and uses newer upstream "
                f"sections ({', '.join(upstream_only)}) that require upstream Blackwell main."
            )
        else:
            reasons.append("Missing 'hc8' section required by qwen4exp on sm86-rtx3060@bf3dceaf.")
    elif upstream_only:
        warnings.append(f"Contains extra sections ignored by port: {', '.join(upstream_only)}")

    vision = [n for n in sorted(names) if n.startswith("vision/")]
    drafters = []
    if "dflash2" in names:
        drafters.append("dflash2")
    if any(n.startswith("mtp/") for n in names):
        drafters.append("mtp")

    if "vision/mmproj" not in names:
        warnings.append("No 'vision/mmproj' section found (text-only pack).")

    return {
        "engine": "sm86-rtx3060@bf3dceaf",
        "compatible": len(reasons) == 0,
        "reasons": reasons,
        "warnings": warnings,
        "vision": vision,
        "drafters": drafters,
        "has_hc8": has_hc8,
        "upstream_only_sections": upstream_only,
    }


def inspect_target(target: str) -> dict:
    try:
        hdr = read_header(target)
        parsed = parse_header(hdr)
        compat = evaluate_compatibility(parsed)
        return {"target": target, "error": None, **parsed, **compat}
    except Exception as exc:
        return {"target": target, "error": str(exc), "compatible": False}


def print_report(res: dict) -> None:
    print(f"=== {res['target']} ===")
    if res["error"]:
        print(f"  ERROR: {res['error']}")
        print("  RESULT: INCOMPATIBLE / UNREADABLE")
        return

    gib = res["file_bytes"] / (1024 ** 3)
    print(f"  Format: BASALTMF v{res['version']}, {res['n_sections']} sections, {gib:.2f} GiB ({res['file_bytes']:,} B)")
    print("  Sections:")
    for s in res["sections"]:
        sgib = s["bytes"] / (1024 ** 3)
        print(f"    - {s['name']:28s} {sgib:8.3f} GiB  ({s['bytes']:,} B)")

    if res["engine"] != "sm86-glimmer-rtx3090":
        print(f"  Vision:   {', '.join(res['vision']) if res['vision'] else 'none'}")
        print(f"  Drafters: {', '.join(res['drafters']) if res['drafters'] else 'none'}")
    for w in res["warnings"]:
        print(f"  WARNING:  {w}")
    for r in res["reasons"]:
        print(f"  REASON:   {r}")

    status = f"COMPATIBLE ({res['engine']})" if res["compatible"] else f"INCOMPATIBLE (refused by {res['engine']})"
    print(f"  RESULT:   {status}")


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("targets", nargs="+", help="Local .basalt path(s) or https://.../resolve/... URL(s)")
    ap.add_argument("--json", action="store_true", help="Emit JSON output")
    args = ap.parse_args()

    results = [inspect_target(t) for t in args.targets]
    if args.json:
        print(json.dumps(results, indent=2))
    else:
        for i, r in enumerate(results):
            if i > 0:
                print()
            print_report(r)

    return 0 if all(r["compatible"] for r in results) else 1


if __name__ == "__main__":
    sys.exit(main())
