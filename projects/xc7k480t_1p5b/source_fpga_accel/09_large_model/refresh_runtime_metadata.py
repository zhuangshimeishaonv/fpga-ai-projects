from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path

from export_quantized import build_metadata
from model_layout import MODEL_BASE, build_layout


DEFAULT_EXPORT = Path(r"E:\accelerator\qwen2g\quantized")
DEFAULT_CONFIG = Path(r"E:\accelerator\qwen2g\model\config.json")
METADATA_NAME = "metadata_q14_10_score22.bin"
MANIFEST_NAME = "manifest_q14_10_score22.json"


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Refresh only runtime metadata for the 24-bit Q10 FPGA image."
    )
    parser.add_argument("--export", type=Path, default=DEFAULT_EXPORT)
    parser.add_argument("--config", type=Path, default=DEFAULT_CONFIG)
    return parser.parse_args()


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        while chunk := handle.read(8 * 1024 * 1024):
            digest.update(chunk)
    return digest.hexdigest()


def main() -> None:
    args = parse_args()
    export_dir = args.export.resolve()
    source_manifest_path = export_dir / "manifest.json"
    model_path = export_dir / "model.bin"
    source_manifest = json.loads(source_manifest_path.read_text(encoding="utf-8"))
    model_hash = sha256_file(model_path)
    if model_hash.lower() != source_manifest["model_sha256"].lower():
        raise RuntimeError("model.bin SHA256 differs from the accepted manifest")

    config = json.loads(args.config.resolve().read_text(encoding="utf-8"))
    rope_theta = float(config["rope_theta"])
    layout = build_layout()
    if model_path.stat().st_size != layout["constants"]["model_bytes"]:
        raise RuntimeError("model.bin size differs from the generated FPGA layout")

    metadata_path = export_dir / METADATA_NAME
    temporary_path = metadata_path.with_suffix(".tmp")
    build_metadata(temporary_path, layout, rope_theta)
    if temporary_path.stat().st_size != MODEL_BASE:
        raise RuntimeError("generated metadata does not fill the metadata region")
    temporary_path.replace(metadata_path)

    manifest = dict(source_manifest)
    manifest["metadata_bytes"] = metadata_path.stat().st_size
    manifest["metadata_sha256"] = sha256_file(metadata_path)
    manifest["layout"] = layout
    manifest["load_segments"] = [
        {
            "name": "metadata",
            "file": metadata_path.name,
            "address": 0,
            "bytes": metadata_path.stat().st_size,
        },
        {
            "name": "model",
            "file": model_path.name,
            "address": layout["constants"]["model_base"],
            "bytes": model_path.stat().st_size,
        },
    ]
    manifest_path = export_dir / MANIFEST_NAME
    manifest_path.write_text(json.dumps(manifest, indent=2), encoding="ascii")

    print(f"MODEL_SHA256={model_hash}")
    print(f"METADATA={metadata_path}")
    print(f"METADATA_SHA256={manifest['metadata_sha256']}")
    print(f"MANIFEST={manifest_path}")
    print("QWEN2G_RUNTIME_METADATA_REFRESH_PASS")


if __name__ == "__main__":
    main()
