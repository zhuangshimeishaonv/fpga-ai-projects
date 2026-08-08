from __future__ import annotations

import argparse
import json
from pathlib import Path

import torch
from peft import PeftModel
from transformers import AutoModelForCausalLM, AutoTokenizer


DEFAULT_MODEL = Path(r"E:\accelerator\qwen2g\model")
DEFAULT_ADAPTER = Path(r"E:\accelerator\qwen2g\lora\final_adapter")
DEFAULT_OUTPUT = Path(r"E:\accelerator\qwen2g\lora\dialogue_test.json")

PROMPTS = (
    "你好，请用两句话介绍一下你自己。",
    "我今天有点累，你能简单鼓励我一下吗？",
    "What is 2 plus 3? Answer in one short sentence.",
)


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser()
    parser.add_argument("--model-path", type=Path, default=DEFAULT_MODEL)
    parser.add_argument("--adapter", type=Path, default=DEFAULT_ADAPTER)
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    parser.add_argument("--max-new-tokens", type=int, default=64)
    return parser.parse_args()


def main() -> None:
    args = parse_args()
    if not torch.cuda.is_available():
        raise RuntimeError("CUDA GPU is required for dialogue validation")
    if not args.adapter.is_dir():
        raise FileNotFoundError(f"adapter not found: {args.adapter}")

    tokenizer = AutoTokenizer.from_pretrained(
        args.model_path, use_fast=True, local_files_only=True
    )
    model = AutoModelForCausalLM.from_pretrained(
        args.model_path,
        dtype=torch.bfloat16,
        device_map={"": "cuda:0"},
        low_cpu_mem_usage=True,
        local_files_only=True,
    )
    model = PeftModel.from_pretrained(model, args.adapter, is_trainable=False)
    model.eval()

    results: list[dict[str, object]] = []
    for prompt in PROMPTS:
        messages = [{"role": "user", "content": prompt}]
        rendered = tokenizer.apply_chat_template(
            messages, tokenize=False, add_generation_prompt=True
        )
        encoded = tokenizer(rendered, return_tensors="pt").to("cuda")
        with torch.inference_mode():
            generated = model.generate(
                **encoded,
                max_new_tokens=args.max_new_tokens,
                do_sample=False,
                repetition_penalty=1.05,
                eos_token_id=tokenizer.eos_token_id,
                pad_token_id=tokenizer.eos_token_id,
            )
        new_tokens = generated[0, encoded.input_ids.shape[1] :].detach().cpu()
        response = tokenizer.decode(new_tokens, skip_special_tokens=True).strip()
        token_ids = [int(value) for value in new_tokens.tolist()]
        if not response:
            raise RuntimeError(f"empty response for prompt: {prompt}")
        if len(token_ids) >= 8 and len(set(token_ids)) < 3:
            raise RuntimeError(f"degenerate repeated response for prompt: {prompt}")
        results.append(
            {
                "prompt": prompt,
                "response": response,
                "generated_token_ids": token_ids,
            }
        )
        print(f"PROMPT={prompt}")
        print(f"RESPONSE={response}")

    payload = {
        "format": "qwen2g_dialogue_validation_v1",
        "model": str(args.model_path.resolve()),
        "adapter": str(args.adapter.resolve()),
        "results": results,
    }
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(payload, indent=2, ensure_ascii=False), encoding="utf-8")
    print(f"DIALOGUE_RESULT={args.output}")
    print("QWEN_2G_DIALOGUE_PASS")


if __name__ == "__main__":
    main()
