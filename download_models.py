#!/usr/bin/env python3
"""Model helper for the SAM3.Pascal repository (standard library only).

This is a thin wrapper around ``cpp/scripts/fetch_models.py``. All fetch
options (``--variant``, ``--dest``, ``--repo``, ``--rev``, ``--force``,
``--check``) are forwarded unchanged; see ``cpp/MODELS.md`` for the full list.

Extra convenience options handled here:

  --deploy-dir DIR   after the download, copy the chosen weights into DIR
                     under the fixed names that sam3_service.exe expects:
                         sam3_model.gguf
                         sam3_model.gguf.tensor_map.json
                         sam3_bpe.txt.gz
                     (variant f16 is used when --deploy-dir is given without
                     an explicit --variant)

Examples:

  python download_models.py
      download the default F16 weights into cpp/gguf

  python download_models.py --variant all --check
      verify every precision already on disk, no network

  python download_models.py --deploy-dir demos/lazarus/binary
      download F16 and stage the service files next to the demos
"""
from __future__ import annotations

import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
FETCH = os.path.join(HERE, "cpp", "scripts", "fetch_models.py")
GGUF_DIR = os.path.join(HERE, "cpp", "gguf")
BPE = os.path.join(HERE, "cpp", "assets", "bpe_simple_vocab_16e6.txt.gz")

VARIANTS = ("f16", "f32", "q8_0")


def deploy(variant: str, dest_dir: str) -> int:
    src_gguf = os.path.join(GGUF_DIR, "sam3-image-%s.gguf" % variant)
    src_map = src_gguf + ".tensor_map.json"
    for path in (src_gguf, src_map, BPE):
        if not os.path.isfile(path):
            sys.stderr.write("[deploy] missing: %s\n" % path)
            return 1
    os.makedirs(dest_dir, exist_ok=True)
    pairs = [
        (src_gguf, os.path.join(dest_dir, "sam3_model.gguf")),
        (src_map, os.path.join(dest_dir, "sam3_model.gguf.tensor_map.json")),
        (BPE, os.path.join(dest_dir, "sam3_bpe.txt.gz")),
    ]
    for src, dst in pairs:
        if os.path.isfile(dst) and os.path.getsize(dst) == os.path.getsize(src):
            print("[deploy] up to date: %s" % dst)
            continue
        print("[deploy] copy %s -> %s" % (os.path.basename(src), dst))
        shutil.copyfile(src, dst)
    print("[deploy] done: %s" % dest_dir)
    return 0


def main(argv):
    forward = []
    deploy_dir = None
    variant = None
    i = 0
    while i < len(argv):
        a = argv[i]
        if a == "--deploy-dir" and i + 1 < len(argv):
            deploy_dir = argv[i + 1]
            i += 2
            continue
        if a.startswith("--deploy-dir="):
            deploy_dir = a.split("=", 1)[1]
            i += 1
            continue
        if a == "--variant" and i + 1 < len(argv):
            variant = argv[i + 1]
            forward += [a, argv[i + 1]]
            i += 2
            continue
        if a.startswith("--variant="):
            variant = a.split("=", 1)[1]
            forward.append(a)
            i += 1
            continue
        forward.append(a)
        i += 1

    if variant is None and deploy_dir is not None:
        variant = "f16"
        forward += ["--variant", "f16"]
    if variant is not None and variant not in VARIANTS:
        sys.stderr.write("variant must be one of %s or all\n" % ", ".join(VARIANTS))
        return 2

    cmd = [sys.executable, FETCH] + forward
    print("[fetch] " + " ".join(cmd))
    rc = subprocess.call(cmd)
    if rc != 0:
        return rc
    if deploy_dir and variant != "all":
        return deploy(variant, deploy_dir)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))