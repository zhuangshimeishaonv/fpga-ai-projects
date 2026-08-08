from model_layout import (
    ACTIVATION_BASE,
    MODEL_BASE,
    MODEL_END,
    ROPE_BYTES,
    build_layout,
)


def main() -> None:
    layout = build_layout()
    matrices = [layout["embedding"]]
    for layer in layout["layers"]:
        matrices.extend([layer["qkv"], layer["o"], layer["gate_up"], layer["down"]])

    occupied: list[tuple[int, int, str]] = []
    for matrix in matrices:
        occupied.append(
            (
                matrix["weight_offset"],
                matrix["weight_offset"] + matrix["weight_bytes"],
                matrix["name"] + ".weight",
            )
        )
        occupied.append(
            (
                matrix["scale_offset"],
                matrix["scale_offset"] + matrix["scale_bytes"],
                matrix["name"] + ".scale",
            )
        )
        if matrix["bias_bytes"]:
            occupied.append(
                (
                    matrix["bias_offset"],
                    matrix["bias_offset"] + matrix["bias_bytes"],
                    matrix["name"] + ".bias",
                )
            )

    occupied.sort()
    assert occupied[0][0] == MODEL_BASE
    for left, right in zip(occupied, occupied[1:]):
        assert left[1] <= right[0], (left, right)
    assert occupied[-1][1] <= MODEL_END
    assert layout["constants"]["rope_bytes"] == ROPE_BYTES
    assert layout["constants"]["kv_used_end"] <= ACTIVATION_BASE
    assert len(layout["layers"]) == 28
    assert layout["embedding"]["rows"] == 151936
    print("MODEL_LAYOUT_TEST_PASS")


if __name__ == "__main__":
    main()
