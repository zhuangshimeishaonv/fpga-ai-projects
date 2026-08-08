from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import struct


SCRIPT_DIR = Path(__file__).resolve().parent
WORKSPACE = SCRIPT_DIR.parents[1]
DEFAULT_EXPORT = WORKSPACE / "tiny_llm" / "artifacts" / "int8_export"
HEADER_SIZE = 4096
DESCRIPTOR_SIZE = 64
MAGIC = b"TLLMDDR2"

DTYPE_CODES = {"int8": 1, "float32": 2, "int32": 3}


def number(value: int | str) -> int:
    return int(value, 0) if isinstance(value, str) else int(value)


def align_up(value: int, alignment: int) -> int:
    return (value + alignment - 1) // alignment * alignment


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def fnv1a64(text: str) -> int:
    value = 0xCBF29CE484222325
    for byte in text.encode("utf-8"):
        value ^= byte
        value = (value * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
    return value


def validate_layout(layout: dict) -> dict[str, dict]:
    regions = sorted(layout["regions"], key=lambda item: number(item["base"]))
    cursor = 0
    result = {}
    for region in regions:
        base = number(region["base"])
        size = number(region["size"])
        if base != cursor:
            raise ValueError(
                f"gap or overlap before {region['name']}: "
                f"expected 0x{cursor:x}, got 0x{base:x}"
            )
        cursor = base + size
        result[region["name"]] = {**region, "base_int": base, "size_int": size}
    if cursor != 0x1_0000_0000:
        raise ValueError(f"DDR layout ends at 0x{cursor:x}, not 4 GiB")
    return result


def quant_info(tensor: dict) -> tuple[int, int, int]:
    quant = tensor.get("quantization", {})
    if quant.get("scheme", "none") == "none":
        return 0, 0, 0
    flags = 1
    if "per_output_channel" in quant.get("scheme", ""):
        flags |= 2
    scale_offset = int(quant.get("scale_offset", 0))
    scale_q31_offset = int(quant.get("scale_q31_offset", 0))
    return flags, scale_offset, scale_q31_offset


def build_tensor_table(manifest: dict, model_base: int) -> bytes:
    output = bytearray()
    for tensor in manifest["tensors"]:
        shape = [int(value) for value in tensor["shape"]]
        if len(shape) > 4:
            raise ValueError(f"tensor rank exceeds descriptor format: {tensor['name']}")
        padded_shape = shape + [0] * (4 - len(shape))
        flags, scale_offset, scale_q31_offset = quant_info(tensor)
        if tensor.get("layout") == "row_major":
            flags |= 4
        descriptor = struct.pack(
            "<QQIHH4IQQII",
            fnv1a64(tensor["name"]),
            model_base + int(tensor["offset"]),
            int(tensor["size_bytes"]),
            DTYPE_CODES[tensor["dtype"]],
            len(shape),
            *padded_shape,
            model_base + scale_offset if scale_offset else 0,
            model_base + scale_q31_offset if scale_q31_offset else 0,
            flags,
            0,
        )
        if len(descriptor) != DESCRIPTOR_SIZE:
            raise AssertionError("descriptor packing is not 64 bytes")
        output.extend(descriptor)
    return bytes(output)


def build_header(
    manifest: dict,
    model_path: Path,
    regions: dict[str, dict],
    metadata: dict,
    table_size: int,
    manifest_size: int,
    tokenizer_size: int,
) -> bytes:
    config = manifest["model_config"]
    model = regions["model"]
    kv = regions["kv_cache"]
    activations = regions["activations"]
    commands = regions["command_queue"]
    results = regions["results"]
    model_size = model_path.stat().st_size
    if model_size > model["size_int"]:
        raise ValueError("model.bin exceeds reserved model region")

    header = bytearray(HEADER_SIZE)
    header[0:8] = MAGIC
    struct.pack_into("<II", header, 0x08, 2, HEADER_SIZE)
    flags = 1 | (2 if config["tie_embeddings"] else 0)
    struct.pack_into("<II", header, 0x10, flags, len(manifest["tensors"]))
    struct.pack_into("<QQ", header, 0x18, model["base_int"], model_size)
    header[0x28:0x48] = bytes.fromhex(sha256(model_path))
    struct.pack_into(
        "<QII", header, 0x48,
        number(metadata["tensor_table"]), table_size, DESCRIPTOR_SIZE,
    )
    struct.pack_into(
        "<QQ", header, 0x58,
        number(metadata["manifest_json"]), manifest_size,
    )
    struct.pack_into(
        "<QQ", header, 0x68,
        number(metadata["tokenizer_json"]), tokenizer_size,
    )
    struct.pack_into("<QQ", header, 0x78, kv["base_int"], kv["size_int"])
    struct.pack_into("<QQ", header, 0x88, activations["base_int"], activations["size_int"])
    struct.pack_into("<QQ", header, 0x98, commands["base_int"], commands["size_int"])
    struct.pack_into("<QQ", header, 0xA8, results["base_int"], results["size_int"])
    struct.pack_into(
        "<IIIIII", header, 0xB8,
        config["vocab_size"], config["d_model"], config["n_layer"],
        config["n_head"], config["ffn_dim"], config["block_size"],
    )
    kv_required = config["n_layer"] * 2 * config["block_size"] * config["d_model"]
    struct.pack_into("<QII", header, 0xD0, kv_required, 16, 4096)
    return bytes(header)


def segment(address: int, path: Path) -> dict:
    return {
        "address": f"0x{address:08x}",
        "file": path.name,
        "size": path.stat().st_size,
        "sha256": sha256(path),
    }


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--export-dir", type=Path, default=DEFAULT_EXPORT)
    parser.add_argument("--output", type=Path, default=SCRIPT_DIR / "output")
    args = parser.parse_args()

    layout = json.loads((SCRIPT_DIR / "ddr_layout.json").read_text(encoding="utf-8"))
    regions = validate_layout(layout)
    metadata = layout["metadata_segments"]
    export_dir = args.export_dir.resolve()
    manifest_path = export_dir / "manifest.json"
    tokenizer_path = export_dir / "tokenizer.json"
    model_path = export_dir / "model.bin"
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))

    args.output.mkdir(parents=True, exist_ok=True)
    table_path = args.output / "tensor_table_0x00001000.bin"
    manifest_output = args.output / "manifest_0x00010000.json"
    tokenizer_output = args.output / "tokenizer_0x00080000.json"
    header_path = args.output / "header_0x00000000.bin"
    model_output = args.output / "model_0x00100000.bin"

    table_path.write_bytes(build_tensor_table(manifest, regions["model"]["base_int"]))
    shutil.copyfile(manifest_path, manifest_output)
    shutil.copyfile(tokenizer_path, tokenizer_output)
    shutil.copyfile(model_path, model_output)
    header_path.write_bytes(build_header(
        manifest, model_output, regions, metadata,
        table_path.stat().st_size,
        manifest_output.stat().st_size,
        tokenizer_output.stat().st_size,
    ))

    metadata_limit = regions["metadata"]["size_int"]
    metadata_files = [
        (number(metadata["header"]), header_path),
        (number(metadata["tensor_table"]), table_path),
        (number(metadata["manifest_json"]), manifest_output),
        (number(metadata["tokenizer_json"]), tokenizer_output),
    ]
    for address, path in metadata_files:
        if address + path.stat().st_size > metadata_limit:
            raise ValueError(f"metadata file exceeds 1 MiB region: {path.name}")

    load_plan = {
        "format": "tiny_llm_sparse_ddr_load_plan_v2",
        "total_addressable_bytes": 0x1_0000_0000,
        "segments": [segment(address, path) for address, path in metadata_files]
        + [segment(regions["model"]["base_int"], model_output)],
        "runtime_regions": {
            name: {
                "base": f"0x{regions[name]['base_int']:08x}",
                "size": regions[name]["size_int"],
            }
            for name in ["kv_cache", "activations", "command_queue", "results", "workspace"]
        },
        "accelerator_control": layout["accelerator_control"],
    }
    (args.output / "load_plan.json").write_text(
        json.dumps(load_plan, indent=2), encoding="utf-8"
    )
    print(json.dumps(load_plan, indent=2))


if __name__ == "__main__":
    main()

