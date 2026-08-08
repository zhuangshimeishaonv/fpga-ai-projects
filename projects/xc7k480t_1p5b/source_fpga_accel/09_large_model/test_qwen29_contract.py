from __future__ import annotations

import json
from pathlib import Path

import pyarrow.parquet as pq


ROOT = Path(__file__).resolve().parent
FPGA_ROOT = ROOT.parent / "08_full_fpga"
DATASET = Path(r"E:\accelerator\qwen29\dataset\bilingual-basic")
EXPECTED_MODEL_BYTES = 1_593_942_528
EXPECTED_PARAMETERS = 1_590_512_128


def count_language_rows(path: Path) -> tuple[int, int]:
    rows = pq.read_table(path, columns=["messages"]).to_pylist()
    chinese = 0
    for row in rows:
        text = "".join(message["content"] for message in row["messages"])
        if any("\u4e00" <= character <= "\u9fff" for character in text):
            chinese += 1
    return len(rows), chinese


def main() -> None:
    target = json.loads((ROOT / "target_29.json").read_text(encoding="utf-8"))
    layout = json.loads((ROOT / "model_layout_29.json").read_text(encoding="ascii"))
    report = json.loads(
        (DATASET / "dataset_report.json").read_text(encoding="utf-8")
    )
    constants = layout["constants"]

    assert target["model"]["num_hidden_layers"] == 29
    assert constants["num_layers"] == 29
    assert len(layout["layers"]) == 29
    assert constants["model_bytes"] == EXPECTED_MODEL_BYTES
    assert constants["model_headroom_bytes"] == 16_670_208
    assert constants["model_used_end"] <= constants["model_end"]
    assert constants["kv_used_end"] <= constants["activation_base"]
    assert target["training"]["max_samples"] == report["total_train"] == 2693

    train_total, train_chinese = count_language_rows(DATASET / "train.parquet")
    test_total, test_chinese = count_language_rows(DATASET / "test.parquet")
    assert (train_total, train_chinese) == (2693, 433)
    assert (test_total, test_chinese) == (183, 64)

    header = (FPGA_ROOT / "src" / "qwen2g_layout_29.h").read_text(
        encoding="ascii"
    )
    source = (FPGA_ROOT / "src" / "qwen2g_decode.cpp").read_text(encoding="ascii")
    assert "QWEN2G_LAYER_COUNT = 29U" in header
    assert "QWEN2G_LAYERS[29]" in header
    assert source.count("layer < QWEN2G_LAYER_COUNT") == 2
    assert "layer < 28" not in source

    per_layer_parameters = (
        1536 * 1536
        + 2 * 256 * 1536
        + 1536 * 1536
        + 3 * 8960 * 1536
        + 2 * 1536
        + 2048
    )
    base_parameters = 151936 * 1536 + 28 * per_layer_parameters + 1536
    assert base_parameters + per_layer_parameters == EXPECTED_PARAMETERS
    print("QWEN29_CONTRACT_PASS")


if __name__ == "__main__":
    main()
