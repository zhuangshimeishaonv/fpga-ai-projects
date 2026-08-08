from __future__ import annotations

import json
from pathlib import Path
import struct
import subprocess
import sys


HERE = Path(__file__).resolve().parent
OUTPUT = HERE / "output"


subprocess.run([sys.executable, str(HERE / "build_ddr_image.py")], check=True)
layout = json.loads((HERE / "ddr_layout.json").read_text(encoding="utf-8"))
plan = json.loads((OUTPUT / "load_plan.json").read_text(encoding="utf-8"))
header = (OUTPUT / "header_0x00000000.bin").read_bytes()
table = (OUTPUT / "tensor_table_0x00001000.bin").read_bytes()
manifest = json.loads(
    (OUTPUT / "manifest_0x00010000.json").read_text(encoding="utf-8")
)

assert header[:8] == b"TLLMDDR2"
version, header_size = struct.unpack_from("<II", header, 0x08)
flags, tensor_count = struct.unpack_from("<II", header, 0x10)
model_base, model_size = struct.unpack_from("<QQ", header, 0x18)
table_address, table_size, descriptor_size = struct.unpack_from("<QII", header, 0x48)
kv_required, lane_alignment, tensor_alignment = struct.unpack_from("<QII", header, 0xD0)

assert version == 2 and header_size == 4096
assert flags & 1 and tensor_count == len(manifest["tensors"])
assert model_base == 0x00100000 and model_size > 0
assert table_address == 0x1000 and descriptor_size == 64
assert table_size == len(table) == tensor_count * 64
assert kv_required == 4 * 2 * 256 * 128
assert lane_alignment == 16 and tensor_alignment == 4096
assert plan["total_addressable_bytes"] == 0x1_0000_0000

regions = sorted(layout["regions"], key=lambda item: int(item["base"], 0))
cursor = 0
for region in regions:
    assert int(region["base"], 0) == cursor
    cursor += int(region["size"], 0)
assert cursor == 0x1_0000_0000

for index, tensor in enumerate(manifest["tensors"]):
    descriptor = table[index * 64:(index + 1) * 64]
    values = struct.unpack("<QQIHH4IQQII", descriptor)
    data_address = values[1]
    size_bytes = values[2]
    rank = values[4]
    dimensions = list(values[5:9])[:rank]
    assert data_address == model_base + tensor["offset"]
    assert size_bytes == tensor["size_bytes"]
    assert dimensions == tensor["shape"]
    if rank == 2 and tensor["dtype"] == "int8":
        assert dimensions[1] % 16 == 0

print(
    f"PASS DDR image v2: 4 GiB map, {tensor_count} descriptors, "
    f"model={model_size} bytes, kv_required={kv_required} bytes"
)

