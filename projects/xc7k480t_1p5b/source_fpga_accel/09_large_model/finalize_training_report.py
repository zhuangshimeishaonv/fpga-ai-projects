from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path


DEFAULT_OUTPUT = Path(r"E:\accelerator\qwen2g\lora")


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    return parser.parse_args()


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        while chunk := handle.read(8 * 1024 * 1024):
            digest.update(chunk)
    return digest.hexdigest()


def checkpoint_step(path: Path) -> int:
    try:
        return int(path.name.removeprefix("checkpoint-"))
    except ValueError:
        return -1


def main() -> None:
    args = parse_args()
    output = args.output.resolve()
    checkpoints = sorted(
        (path for path in output.glob("checkpoint-*") if path.is_dir()),
        key=checkpoint_step,
    )
    if not checkpoints:
        raise FileNotFoundError("no training checkpoint found")
    checkpoint = checkpoints[-1]
    state = json.loads((checkpoint / "trainer_state.json").read_text(encoding="utf-8"))
    global_step = int(state["global_step"])
    max_steps = int(state["max_steps"])
    if global_step != max_steps or float(state["epoch"]) < 1.0:
        raise RuntimeError(
            f"training incomplete: step {global_step}/{max_steps}, epoch {state['epoch']}"
        )

    loss_log = [entry for entry in state["log_history"] if "loss" in entry]
    if not loss_log:
        raise RuntimeError("checkpoint contains no training loss history")
    adapter = output / "final_adapter" / "adapter_model.safetensors"
    checkpoint_adapter = checkpoint / "adapter_model.safetensors"
    if not adapter.is_file() or not checkpoint_adapter.is_file():
        raise FileNotFoundError("final or checkpoint adapter is missing")
    adapter_hash = sha256(adapter)
    if adapter_hash != sha256(checkpoint_adapter):
        raise RuntimeError("final adapter does not match the completed checkpoint")

    previous = output / "training_result.json"
    eval_metrics = json.loads(previous.read_text(encoding="utf-8")) if previous.is_file() else {}
    report = {
        "format": "qwen2g_lora_training_result_v2",
        "status": "complete",
        "completed_checkpoint": str(checkpoint),
        "global_step": global_step,
        "max_steps": max_steps,
        "epoch": float(state["epoch"]),
        "total_flos": float(state["total_flos"]),
        "first_logged_loss": float(loss_log[0]["loss"]),
        "last_logged_loss": float(loss_log[-1]["loss"]),
        "minimum_logged_loss": min(float(entry["loss"]) for entry in loss_log),
        "mean_logged_loss": sum(float(entry["loss"]) for entry in loss_log) / len(loss_log),
        "loss_log": loss_log,
        "evaluation": {
            key: value for key, value in eval_metrics.items() if key.startswith("eval_")
        },
        "cuda_peak_allocated_mib": eval_metrics.get("cuda_peak_allocated_mib"),
        "cuda_peak_reserved_mib": eval_metrics.get("cuda_peak_reserved_mib"),
        "adapter": {
            "path": str(adapter),
            "bytes": adapter.stat().st_size,
            "sha256": adapter_hash,
        },
    }
    previous.write_text(json.dumps(report, indent=2), encoding="utf-8")
    print(f"TRAINING_REPORT={previous}")
    print(f"ADAPTER_SHA256={adapter_hash}")
    print("QWEN_2G_TRAINING_REPORT_PASS")


if __name__ == "__main__":
    main()
