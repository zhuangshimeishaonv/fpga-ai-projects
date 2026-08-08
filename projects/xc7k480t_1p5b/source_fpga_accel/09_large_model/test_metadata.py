from __future__ import annotations

import json
import struct
import tempfile
from pathlib import Path

from export_quantized import METADATA_BYTES, build_metadata
from model_layout import ROPE_BASE, build_layout


def main() -> None:
    layout = build_layout()
    constants = layout["constants"]
    with tempfile.TemporaryDirectory() as directory:
        path = Path(directory) / "metadata.bin"
        build_metadata(path, layout, 1_000_000.0)
        assert path.stat().st_size == METADATA_BYTES
        with path.open("rb") as handle:
            header = struct.unpack("<8s14I", handle.read(struct.calcsize("<8s14I")))
            handle.seek(0x100)
            json_bytes = struct.unpack("<I", handle.read(4))[0]
            decoded_layout = json.loads(handle.read(json_bytes).decode("ascii"))
            handle.seek(ROPE_BASE)
            first_cos, first_sin = struct.unpack("<hh", handle.read(4))

    assert header[0] == b"QW2GINT8"
    assert header[1] == 1
    assert header[2] == constants["hidden_size"]
    assert header[10] == constants["model_base"]
    assert header[12] == constants["key_cache_offset"]
    assert header[14] == constants["command_base"]
    assert decoded_layout == layout
    assert first_cos == 32767 and first_sin == 0
    print("QWEN2G_METADATA_TEST_PASS")


if __name__ == "__main__":
    main()
