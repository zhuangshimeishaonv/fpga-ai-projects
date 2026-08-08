from __future__ import annotations

import argparse
import copy
import json
from pathlib import Path

import torch
from transformers import AutoModelForCausalLM, AutoTokenizer


DEFAULT_SOURCE = Path(r"E:\accelerator\qwen2g\model")
DEFAULT_OUTPUT = Path(r"E:\accelerator\qwen29\model")
EXPECTED_SOURCE_LAYERS = 28
EXPECTED_OUTPUT_LAYERS = 29
EXPECTED_PARAMETERS = 1_590_512_128


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Insert an identity-initialized transformer layer into Qwen2.5-1.5B."
    )
    parser.add_argument("--source", type=Path, default=DEFAULT_SOURCE)
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    parser.add_argument(
        "--insert-after",
        type=int,
        default=13,
        help="Zero-based source layer after which the new layer is inserted.",
    )
    return parser.parse_args()


def count_parameters(model: torch.nn.Module) -> int:
    return sum(parameter.numel() for parameter in model.parameters())


def main() -> None:
    args = parse_args()
    source = args.source.resolve()
    output = args.output.resolve()
    if output.exists() and any(output.iterdir()):
        raise FileExistsError(f"refusing to overwrite non-empty output: {output}")

    model = AutoModelForCausalLM.from_pretrained(
        source,
        dtype=torch.bfloat16,
        low_cpu_mem_usage=True,
        local_files_only=True,
    )
    layers = model.model.layers
    if len(layers) != EXPECTED_SOURCE_LAYERS:
        raise ValueError(f"expected {EXPECTED_SOURCE_LAYERS} source layers")
    if not 0 <= args.insert_after < len(layers):
        raise ValueError("--insert-after is outside the source layer range")

    inserted = copy.deepcopy(layers[args.insert_after])
    with torch.no_grad():
        inserted.self_attn.o_proj.weight.zero_()
        inserted.mlp.down_proj.weight.zero_()

    expanded = list(layers[: args.insert_after + 1])
    expanded.append(inserted)
    expanded.extend(layers[args.insert_after + 1 :])
    model.model.layers = torch.nn.ModuleList(expanded)
    model.config.num_hidden_layers = EXPECTED_OUTPUT_LAYERS
    for index, layer in enumerate(model.model.layers):
        layer.self_attn.layer_idx = index

    parameters = count_parameters(model)
    if parameters != EXPECTED_PARAMETERS:
        raise RuntimeError(
            f"expanded parameter count {parameters} != {EXPECTED_PARAMETERS}"
        )
    if torch.count_nonzero(inserted.self_attn.o_proj.weight).item() != 0:
        raise RuntimeError("inserted attention output is not identity-initialized")
    if torch.count_nonzero(inserted.mlp.down_proj.weight).item() != 0:
        raise RuntimeError("inserted FFN output is not identity-initialized")

    output.mkdir(parents=True, exist_ok=False)
    model.save_pretrained(
        output,
        safe_serialization=True,
        max_shard_size="4GB",
    )
    tokenizer = AutoTokenizer.from_pretrained(source, local_files_only=True)
    tokenizer.save_pretrained(output)
    report = {
        "format": "qwen29_identity_expansion_v1",
        "source": str(source),
        "output": str(output),
        "source_layers": EXPECTED_SOURCE_LAYERS,
        "output_layers": EXPECTED_OUTPUT_LAYERS,
        "insert_after": args.insert_after,
        "inserted_layer": args.insert_after + 1,
        "parameters": parameters,
        "identity_initialization": {
            "attention_o_proj_zero": True,
            "mlp_down_proj_zero": True,
        },
    }
    (output / "expansion_report.json").write_text(
        json.dumps(report, indent=2), encoding="ascii"
    )
    print(json.dumps(report, indent=2))
    print("QWEN29_IDENTITY_EXPANSION_PASS")


if __name__ == "__main__":
    main()
