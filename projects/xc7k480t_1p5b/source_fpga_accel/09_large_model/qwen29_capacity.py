from __future__ import annotations


HIDDEN = 1536
INTERMEDIATE = 8960
LAYERS = 29
VOCAB = 151936
QKV_ROWS = 2048
KV_HEADS = 2
CONTEXT = 4096
HEAD_DIM = 128
KV_WORD_BYTES = 64

MODEL_REGION_BYTES = 0x60000000


def main() -> None:
    matrix_weights = VOCAB * HIDDEN + LAYERS * (
        QKV_ROWS * HIDDEN
        + HIDDEN * HIDDEN
        + 2 * INTERMEDIATE * HIDDEN
        + HIDDEN * INTERMEDIATE
    )
    scale_rows = VOCAB + LAYERS * (
        QKV_ROWS + HIDDEN + 2 * INTERMEDIATE + HIDDEN
    )
    scale_bytes = scale_rows * 4
    bias_bytes = LAYERS * QKV_ROWS * 2
    norm_bytes = (2 * LAYERS + 1) * HIDDEN * 2
    model_bytes = matrix_weights + scale_bytes + bias_bytes + norm_bytes
    kv_tensor_bytes = (
        LAYERS
        * KV_HEADS
        * CONTEXT
        * (HEAD_DIM // 16)
        * KV_WORD_BYTES
    )
    parameter_count = VOCAB * HIDDEN + LAYERS * (
        QKV_ROWS * HIDDEN
        + QKV_ROWS
        + HIDDEN * HIDDEN
        + 2 * INTERMEDIATE * HIDDEN
        + HIDDEN * INTERMEDIATE
        + 2 * HIDDEN
    ) + HIDDEN

    assert parameter_count == 1_590_512_128
    assert model_bytes == 1_593_942_528
    assert kv_tensor_bytes == 121_634_816
    assert model_bytes < MODEL_REGION_BYTES
    print(f"PARAMETERS={parameter_count}")
    print(f"MODEL_BYTES={model_bytes}")
    print(f"MODEL_HEADROOM_BYTES={MODEL_REGION_BYTES - model_bytes}")
    print(f"KEY_CACHE_BYTES={kv_tensor_bytes}")
    print(f"VALUE_CACHE_BYTES={kv_tensor_bytes}")
    print("QWEN29_CAPACITY_PASS")


if __name__ == "__main__":
    main()
