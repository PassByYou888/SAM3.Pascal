#!/usr/bin/env python
# -*- coding: utf-8 -*-
"""Download the SAM3 GGUF weights from ModelScope into a local mirror.

Source (ModelScope mirror of HuggingFace ``rob-laz/sam3-gguf``, byte-identical):

    https://www.modelscope.cn/models/PassByYou888/sam3-gguf

Available variants (all end up flat in ``<repo>/gguf`` by default)::

    f16   sam3-image-f16.gguf   + .quant_report.json / .tensor_info.json / .tensor_map.json   (1.80 GB, default)
    f32   sam3-image-f32.gguf   + .tensor_map.json                                            (3.39 GB)
    q8_0  sam3-image-q8_0.gguf  + .quant_report.json / .tensor_info.json / .tensor_map.json   (1.08 GB)

Only the Python standard library is used (no ``modelscope`` SDK required).
Downloads use ``Range`` + ``.part`` files so an interrupted transfer resumes
where it stopped; the SHA256 of every GGUF is checked after download.

Usage (run from anywhere; no absolute path is required)::

    python scripts/fetch_models.py                 # f16 -> <repo>/gguf
    python scripts/fetch_models.py --variant all   # f16 + f32 + q8_0
    python scripts/fetch_models.py --variant q8_0 --dest .\\models
    python scripts/fetch_models.py --check         # verify what is already on disk
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

# ----------------------------------------------------------------------
# Registry
# ----------------------------------------------------------------------
DEFAULT_REPO = "PassByYou888/sam3-gguf"  # ModelScope 镜像（上游：rob-laz/sam3-gguf @ HuggingFace）
DEFAULT_REV = "master"

ENDPOINT = "https://www.modelscope.cn/api/v1/models/{repo}/repo?Revision={rev}&FilePath={path}"

# variant -> files that make up that variant
VARIANTS = {
    "f16": (
        "sam3-image-f16.gguf",
        "sam3-image-f16.gguf.quant_report.json",
        "sam3-image-f16.gguf.tensor_info.json",
        "sam3-image-f16.gguf.tensor_map.json",
    ),
    "f32": (
        "sam3-image-f32.gguf",
        "sam3-image-f32.gguf.tensor_map.json",
    ),
    "q8_0": (
        "sam3-image-q8_0.gguf",
        "sam3-image-q8_0.gguf.quant_report.json",
        "sam3-image-q8_0.gguf.tensor_info.json",
        "sam3-image-q8_0.gguf.tensor_map.json",
    ),
}

# GGUF 文件的期望大小与 SHA256（与上游 HuggingFace rob-laz/sam3-gguf 逐一核对过）
GGUF_SHA256 = {
    "sam3-image-f16.gguf": "6696fe6e61c1fa00ca5346362a6e0092ca134cb7d82262a07e4e404aceccc74d",
    "sam3-image-f32.gguf": "124e9cd3dca3e815bb17bdc13bd7762fecc9e0e9b36674751858dc11ee135c0c",
    "sam3-image-q8_0.gguf": "11b0475c1b1ba78b0ea5f32a3dba25fb2eea612cc26ceaf3ee22cf936b323574",
}

CHUNK = 1 << 20  # 1 MiB

# The ModelScope CDN drops a connection that arrives with a non-browser agent,
# and answers a plain GET on a weight file with a redirect it will not complete.
# A browser agent plus an explicit byte range is the combination that works.
USER_AGENT = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) sam3cpp-fetch/1.0"


def log(msg: str) -> None:
    """Single-line status output; every line is ASCII so it survives any console."""
    sys.stdout.write(msg + "\n")
    sys.stdout.flush()


def human(n: float) -> str:
    for unit in ("B", "KB", "MB", "GB"):
        if n < 1024 or unit == "GB":
            return "%.1f%s" % (n, unit)
        n /= 1024.0
    return "%.1fGB" % n


def sha256_file(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for block in iter(lambda: fh.read(CHUNK), b""):
            h.update(block)
    return h.hexdigest()


def remote_sizes(repo: str, rev: str) -> dict:
    """Ask ModelScope for the file list so progress and resume can be precise."""
    listing = "https://www.modelscope.cn/api/v1/models/%s/repo/files?Revision=%s&Recursive=true" % (repo, rev)
    try:
        req = urllib.request.Request(listing, headers={"User-Agent": USER_AGENT})
        with urllib.request.urlopen(req, timeout=60) as resp:
            data = json.loads(resp.read().decode("utf-8"))
    except Exception as exc:  # noqa: BLE001
        log("  [warn] cannot list %s (%s); sizes will be unknown" % (repo, exc))
        return {}
    out = {}
    for item in (data.get("Data") or {}).get("Files") or []:
        if item.get("Type") == "tree":
            continue
        out[item.get("Path")] = int(item.get("Size") or 0)
    return out


def fetch_one(repo: str, rev: str, rel_path: str, dest_file: str, expect_size: int) -> bool:
    """Download one file with resume support. Returns True when the file is complete."""
    if os.path.isfile(dest_file) and (not expect_size or os.path.getsize(dest_file) == expect_size):
        log("    [skip] %s (%s)" % (rel_path, human(os.path.getsize(dest_file))))
        return True

    os.makedirs(os.path.dirname(dest_file), exist_ok=True)
    part = dest_file + ".part"
    have = os.path.getsize(part) if os.path.isfile(part) else 0
    if expect_size and have > expect_size:  # stale/broken partial file
        os.remove(part)
        have = 0

    url = ENDPOINT.format(repo=repo, rev=rev, path=urllib.parse.quote(rel_path))
    if have:
        log("    [resume] %s from %s" % (rel_path, human(have)))
    else:
        log("    [get] %s (%s)" % (rel_path, human(expect_size)))

    # ModelScope occasionally drops a connection mid-file. Each attempt re-opens
    # the socket with a Range header, so a retry continues where the last one
    # stopped instead of restarting a multi-GB download.
    for attempt in range(1, 4):
        have = os.path.getsize(part) if os.path.isfile(part) else 0
        if expect_size and have > expect_size:
            os.remove(part)
            have = 0
        req = urllib.request.Request(url)
        req.add_header("User-Agent", USER_AGENT)
        # Always ask for a range: "bytes=0-" gives the whole file with a 206,
        # which is the response the CDN actually serves.
        req.add_header("Range", "bytes=%d-" % have)

        started = time.time()
        written = have
        try:
            with urllib.request.urlopen(req, timeout=60) as resp, open(part, "ab" if have else "wb") as out:
                while True:
                    chunk = resp.read(CHUNK)
                    if not chunk:
                        break
                    out.write(chunk)
                    written += len(chunk)
                    if expect_size:
                        pct = 100.0 * written / expect_size
                        # One carriage-returned line per 5% keeps the log readable.
                        if int(pct) % 5 == 0:
                            sys.stdout.write("\r        %5.1f%%  %s / %s   " % (pct, human(written), human(expect_size)))
                            sys.stdout.flush()
        except urllib.error.HTTPError as exc:
            log("\n    [error] HTTP %s for %s (attempt %d)" % (exc.code, rel_path, attempt))
            if exc.code in (403, 404):
                return False  # nothing to retry
        except Exception as exc:  # noqa: BLE001 - network layer, message is enough
            log("\n    [error] %s: %s (attempt %d)" % (type(exc).__name__, exc, attempt))
        finally:
            if written:
                sys.stdout.write("\r")
                sys.stdout.flush()

        size = os.path.getsize(part) if os.path.isfile(part) else 0
        if expect_size and size == expect_size:
            shutil.move(part, dest_file)
            speed = (size - have) / max(time.time() - started, 1e-6)
            log("    [ok] %s  %s  (%.1f MB/s)" % (rel_path, human(size), speed / (1 << 20)))
            return True
        if attempt < 3:
            log("    [retry] %s at %s / %s" % (rel_path, human(size), human(expect_size)))
            time.sleep(1.0 * attempt)

    log("    [error] giving up on %s (partial kept as .part)" % rel_path)
    return False


def fetch_variant(variant: str, dest_root: str, repo: str, rev: str, force: bool = False) -> bool:
    log("[variant] %s  <-  %s" % (variant, repo))
    sizes = remote_sizes(repo, rev)
    ok = True
    for name in VARIANTS[variant]:
        if sizes and name not in sizes:
            log("    [warn] %s missing in repo listing, skipped" % name)
            ok = False
            continue
        dest = os.path.join(dest_root, name)
        if force and os.path.isfile(dest):
            os.remove(dest)
        got = fetch_one(repo, rev, name, dest, sizes.get(name, 0))
        if got and name in GGUF_SHA256 and os.path.isfile(dest):
            digest = sha256_file(dest)
            if digest != GGUF_SHA256[name]:
                log("    [error] SHA256 mismatch for %s\n        got      %s\n        expected %s"
                    % (name, digest, GGUF_SHA256[name]))
                got = False
            else:
                log("    [sha256 ok] %s" % name)
        ok = got and ok
    return ok


def verify(dest_root: str, variants) -> bool:
    """Check every file of the selected variants exists with the expected size / SHA256."""
    all_ok = True
    for variant in variants:
        for name in VARIANTS[variant]:
            path = os.path.join(dest_root, name)
            if not os.path.isfile(path):
                log("[missing] %-36s %s" % (variant, name))
                all_ok = False
                continue
            if name in GGUF_SHA256:
                digest = sha256_file(path)
                if digest != GGUF_SHA256[name]:
                    log("[corrupt] %-36s %s (sha256 mismatch)" % (variant, name))
                    all_ok = False
                else:
                    log("[ready]   %-36s %s  sha256 ok" % (variant, name))
            else:
                log("[ready]   %-36s %s" % (variant, name))
    return all_ok


def main() -> int:
    here = os.path.dirname(os.path.abspath(__file__))
    default_dest = os.path.normpath(os.path.join(here, "..", "gguf"))

    ap = argparse.ArgumentParser(description="Fetch SAM3 GGUF weights from ModelScope")
    ap.add_argument("--dest", default=default_dest, help="model directory (default: <repo>/gguf)")
    ap.add_argument("--variant", choices=sorted(VARIANTS) + ["all"], default="f16",
                    help="which precision to fetch (default: f16; 'all' = f16 + f32 + q8_0)")
    ap.add_argument("--repo", default=DEFAULT_REPO, help="ModelScope repo id (default: %s)" % DEFAULT_REPO)
    ap.add_argument("--rev", default=DEFAULT_REV, help="revision / branch (default: %s)" % DEFAULT_REV)
    ap.add_argument("--force", action="store_true", help="re-download even when the file already matches")
    ap.add_argument("--check", action="store_true", help="only verify the local files (size + sha256)")
    args = ap.parse_args()

    dest_root = os.path.abspath(args.dest)
    os.makedirs(dest_root, exist_ok=True)
    log("[root] %s" % dest_root)

    variants = list(VARIANTS) if args.variant == "all" else [args.variant]

    if args.check:
        return 0 if verify(dest_root, variants) else 1

    ok = True
    for variant in variants:
        ok = fetch_variant(variant, dest_root, args.repo, args.rev, args.force) and ok

    log("")
    ok = verify(dest_root, variants) and ok
    log("[done] %s" % ("all selected variants ready" if ok else "some files are incomplete"))
    if ok:
        log("")
        log("Tip: sam3_service loads 'sam3_model.gguf' next to the exe together with")
        log("     'sam3_model.gguf.tensor_map.json'. Rename (or copy) the variant you want:")
        log("       copy gguf\\sam3-image-f16.gguf             <deploy>\\sam3_model.gguf")
        log("       copy gguf\\sam3-image-f16.gguf.tensor_map.json <deploy>\\sam3_model.gguf.tensor_map.json")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())