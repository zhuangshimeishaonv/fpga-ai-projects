#!/usr/bin/env python3
"""Validate the immutable CIR data set and the fields required by the 3-D UI."""

from pathlib import Path
import math
import struct


ROOT = Path(__file__).resolve().parents[1]
NATIVE = ROOT / "software/channel_model_port/build/native"
SCENE = (ROOT / "verification/hardware/20260801_hd_root_cause"
         / "native_cluster_scene.bin")


def main() -> None:
    h_raw = (NATIVE / "generated_h.bin").read_bytes()
    d_raw = (NATIVE / "generated_d.bin").read_bytes()
    h = struct.unpack(f"<{len(h_raw) // 4}f", h_raw)
    d = struct.unpack(f"<{len(d_raw) // 4}f", d_raw)
    if len(h) != 41 * 80 * 2 or len(d) != 41 * 80:
        raise SystemExit("FROZEN_UI_BAD_HD_SIZE")
    valid_rows = []
    for snapshot in range(41):
        count = 0
        for path in range(80):
            index = snapshot * 80 + path
            re, im, delay = h[2 * index], h[2 * index + 1], d[index]
            if not all(math.isfinite(v) for v in (re, im, delay)):
                raise SystemExit(f"FROZEN_UI_NONFINITE row={snapshot}")
            if (re != 0.0 or im != 0.0) and 0.0 < delay < 1.0:
                count += 1
        valid_rows.append(count)
    if any(count == 0 for count in valid_rows[:40]) or valid_rows[40] != 0:
        raise SystemExit(f"FROZEN_UI_BAD_VALID_ROWS {valid_rows}")

    scene = SCENE.read_bytes()
    header = struct.unpack_from("<I8H3I", scene)
    magic = header[0]
    version, header_bytes, snapshot_bytes, record_bytes = header[1:5]
    snapshots, records = header[5:7]
    snapshot_offset, record_offset, total_bytes = header[-3:]
    if (magic != 0x55534C43 or version != 1 or header_bytes != 32 or
            snapshot_bytes != 48 or record_bytes != 32 or snapshots != 40 or
            total_bytes != len(scene)):
        raise SystemExit("FROZEN_UI_BAD_SCENE_HEADER")

    coordinates = []
    births = deaths = 0
    for index in range(snapshots):
        fields = struct.unpack_from("<8H8f", scene,
                                    snapshot_offset + index * snapshot_bytes)
        coordinates.extend((fields[8:11], fields[11:14]))
        births += fields[3]
        deaths += fields[4]
    states = set()
    for index in range(records):
        fields = struct.unpack_from("<6H5f", scene,
                                    record_offset + index * record_bytes)
        states.add(fields[3])
        coordinates.append(fields[6:9])
    spans = [max(point[axis] for point in coordinates) -
             min(point[axis] for point in coordinates) for axis in range(3)]
    if any(not math.isfinite(span) or span <= 0.0 for span in spans):
        raise SystemExit(f"FROZEN_UI_DEGENERATE_3D spans={spans}")
    if not {1, 2, 3}.issubset(states) or births == 0 or deaths == 0:
        raise SystemExit(
            f"FROZEN_UI_MISSING_LIFE_CYCLE states={states} "
            f"births={births} deaths={deaths}")
    print("FROZEN_UI_DATASET_PASS",
          f"valid_frames=40 terminal_empty=1 min_paths={min(valid_rows[:40])}",
          f"max_paths={max(valid_rows[:40])} scene_snapshots={snapshots}",
          f"records={records} xyz_spans={spans}",
          f"births={births} deaths={deaths}")


if __name__ == "__main__":
    main()
