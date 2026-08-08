from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
from typing import Any

import numpy as np

from runtime import TinyLLMRuntime, default_artifact_dir


DEFAULT_PROMPT = "Once upon a time"


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def flatten_trace(trace: dict[str, Any]) -> dict[str, np.ndarray]:
    vectors: dict[str, np.ndarray] = {
        "embedding": trace["embedding"],
        "final_norm": trace["final_norm"],
        "logits": trace["logits"],
    }
    for index, layer in enumerate(trace["layers"]):
        for name, value in layer.items():
            vectors[f"layer_{index}_{name}"] = value
    for module, entry in trace["linears"].items():
        safe = module.replace(".", "_")
        for name in ("qinput", "accumulator", "output", "weight_scales"):
            if name in entry:
                vectors[f"linear_{safe}_{name}"] = entry[name]
    return vectors


def main() -> None:
    parser = argparse.ArgumentParser(description="Generate deterministic FPGA golden vectors")
    parser.add_argument("--artifacts", type=Path, default=default_artifact_dir())
    parser.add_argument("--output", type=Path, default=Path(__file__).resolve().parent / "golden")
    parser.add_argument("--prompt", default=DEFAULT_PROMPT)
    parser.add_argument("--max-new-tokens", type=int, default=8)
    parser.add_argument("--seed", type=int, default=20260719)
    args = parser.parse_args()

    runtime = TinyLLMRuntime(args.artifacts, mode="int8", verify_hash=True)
    prompt_tokens = runtime.model.encode(args.prompt)
    generated, step_logits, state, trace = runtime.generate(
        prompt_tokens,
        args.max_new_tokens,
        temperature=0.0,
        seed=args.seed,
        capture_first=True,
    )
    if trace is None:
        raise RuntimeError("capture trace was not produced")

    args.output.mkdir(parents=True, exist_ok=True)
    vectors = flatten_trace(trace)
    vectors["prompt_tokens"] = np.asarray(prompt_tokens, dtype=np.int32)
    vectors["generated_tokens"] = np.asarray(generated, dtype=np.int32)
    vectors["new_tokens"] = np.asarray(generated[len(prompt_tokens):], dtype=np.int32)
    vectors["step_logits"] = np.stack(step_logits).astype(np.float32)
    for index, cache in enumerate(state.layers):
        vectors[f"final_layer_{index}_key_cache"] = cache.key
        vectors[f"final_layer_{index}_value_cache"] = cache.value

    vector_path = args.output / "golden_vectors.npz"
    np.savez(vector_path, **vectors)
    prompt_path = args.output / "prompt.json"
    prompt_path.write_text(
        json.dumps(
            {
                "prompt": args.prompt,
                "prompt_tokens": prompt_tokens,
                "max_new_tokens": args.max_new_tokens,
                "seed": args.seed,
                "temperature": 0.0,
                "generated_tokens": generated,
                "new_tokens": generated[len(prompt_tokens):],
                "decoded_all": runtime.model.decode(generated),
                "decoded_new": runtime.model.decode(generated[len(prompt_tokens):]),
            },
            indent=2,
            ensure_ascii=False,
        ),
        encoding="utf-8",
    )
    manifest_path = args.output / "golden_manifest.json"
    manifest = {
        "format": "tiny_llm_runtime_golden_v1",
        "source_model_sha256": runtime.model.manifest["model_sha256"],
        "numeric_contract": runtime.numeric_contract(),
        "capture": "last prompt token before the first generated token, plus final KV caches",
        "prompt_file": prompt_path.name,
        "vectors_file": vector_path.name,
        "vectors_sha256": sha256(vector_path),
        "vector_count": len(vectors),
        "vectors": {
            name: {"dtype": str(value.dtype), "shape": list(value.shape)}
            for name, value in sorted(vectors.items())
        },
    }
    manifest_path.write_text(json.dumps(manifest, indent=2), encoding="utf-8")
    print(
        json.dumps(
            {
                "output": str(args.output.resolve()),
                "vectors": len(vectors),
                "vectors_sha256": manifest["vectors_sha256"],
                "new_tokens": generated[len(prompt_tokens):],
            },
            indent=2,
        )
    )


if __name__ == "__main__":
    main()
