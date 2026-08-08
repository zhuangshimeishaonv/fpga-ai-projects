from __future__ import annotations

import argparse
import json
from pathlib import Path

import numpy as np

from runtime import TinyLLMRuntime, default_artifact_dir


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Tiny LLM exported-artifact reference runtime")
    parser.add_argument("--artifacts", type=Path, default=default_artifact_dir())
    parser.add_argument("--mode", choices=("int8", "dequant"), default="int8")
    parser.add_argument("--no-verify-hash", action="store_true")
    subparsers = parser.add_subparsers(dest="command", required=True)

    subparsers.add_parser("info", help="validate artifacts and print model/numeric metadata")

    forward = subparsers.add_parser("forward", help="run a prompt and report next-token logits")
    forward.add_argument("--prompt", required=True)
    forward.add_argument("--top-k", type=int, default=10)

    generate = subparsers.add_parser("generate", help="deterministically generate tokens")
    generate.add_argument("--prompt", required=True)
    generate.add_argument("--max-new-tokens", type=int, default=16)
    generate.add_argument("--temperature", type=float, default=0.0)
    generate.add_argument("--seed", type=int, default=20260719)
    return parser


def top_k(logits: np.ndarray, count: int) -> list[dict[str, float | int]]:
    count = max(1, min(int(count), logits.size))
    indices = np.argsort(logits, kind="stable")[-count:][::-1]
    return [{"token": int(index), "logit": float(logits[index])} for index in indices]


def main() -> None:
    args = build_parser().parse_args()
    runtime = TinyLLMRuntime(
        args.artifacts, mode=args.mode, verify_hash=not args.no_verify_hash
    )
    if args.command == "info":
        payload = {
            "artifact_dir": str(runtime.model.artifact_dir),
            "manifest_format": runtime.model.manifest["format"],
            "model_sha256": runtime.model.manifest["model_sha256"],
            "config": runtime.model.manifest["model_config"],
            "tensor_count": len(runtime.model.entries),
            "aliases": runtime.model.aliases,
            "numeric_contract": runtime.numeric_contract(),
        }
    elif args.command == "forward":
        tokens = runtime.model.encode(args.prompt)
        logits, state, _ = runtime.prefill(tokens)
        payload = {
            "mode": runtime.mode,
            "prompt": args.prompt,
            "prompt_tokens": tokens,
            "context_tokens": state.token_count,
            "argmax_token": int(np.argmax(logits)),
            "top_k": top_k(logits, args.top_k),
        }
    else:
        prompt_tokens = runtime.model.encode(args.prompt)
        generated, step_logits, state, _ = runtime.generate(
            prompt_tokens,
            args.max_new_tokens,
            temperature=args.temperature,
            seed=args.seed,
        )
        new_tokens = generated[len(prompt_tokens):]
        payload = {
            "mode": runtime.mode,
            "seed": args.seed,
            "temperature": args.temperature,
            "prompt": args.prompt,
            "prompt_tokens": prompt_tokens,
            "generated_tokens": generated,
            "new_tokens": new_tokens,
            "decoded_all": runtime.model.decode(generated),
            "decoded_new": runtime.model.decode(new_tokens),
            "generation_steps": len(step_logits),
            "cache_length": state.token_count,
        }
    print(json.dumps(payload, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
