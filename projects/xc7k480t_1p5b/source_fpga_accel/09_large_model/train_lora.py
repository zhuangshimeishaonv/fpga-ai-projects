from __future__ import annotations

import argparse
import json
import os
from pathlib import Path

import torch
from datasets import load_dataset
from peft import LoraConfig, get_peft_model
from transformers import (
    AutoModelForCausalLM,
    AutoTokenizer,
    DataCollatorForSeq2Seq,
    Trainer,
    TrainingArguments,
    set_seed,
)


ROOT = Path(__file__).resolve().parent


def tokenize_assistant_only(tokenizer, messages: list[dict], max_length: int) -> dict:
    input_ids = tokenizer.apply_chat_template(
        messages, tokenize=True, add_generation_prompt=False
    )[:max_length]
    labels = [-100] * len(input_ids)
    for index, message in enumerate(messages):
        if message["role"] != "assistant":
            continue
        assistant_start = len(
            tokenizer.apply_chat_template(
                messages[:index], tokenize=True, add_generation_prompt=True
            )
        )
        assistant_end = len(
            tokenizer.apply_chat_template(
                messages[: index + 1],
                tokenize=True,
                add_generation_prompt=False,
            )
        )
        for token_index in range(assistant_start, min(assistant_end, len(input_ids))):
            labels[token_index] = input_ids[token_index]
    if not any(label != -100 for label in labels):
        raise ValueError("sample has no assistant tokens inside the training context")
    return {
        "input_ids": input_ids,
        "attention_mask": [1] * len(input_ids),
        "labels": labels,
    }


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--target",
        type=Path,
        default=ROOT / "target.json",
        help="Deployment/training target JSON.",
    )
    parser.add_argument(
        "--model-path",
        type=Path,
        default=None,
    )
    parser.add_argument(
        "--dataset-dir",
        type=Path,
        default=None,
    )
    parser.add_argument("--output", type=Path, default=None)
    parser.add_argument("--max-samples", type=int, default=None)
    parser.add_argument("--eval-samples", type=int, default=32)
    parser.add_argument("--epochs", type=float, default=None)
    parser.add_argument("--resume", action="store_true")
    return parser.parse_args()


def main() -> None:
    args = parse_args()
    target_path = args.target.resolve()
    target = json.loads(target_path.read_text(encoding="utf-8"))
    train_cfg = target["training"]
    model_cfg = target["model"]
    set_seed(20260719)

    if not torch.cuda.is_available():
        raise RuntimeError("CUDA is required for the 1.5B LoRA training run")
    torch.backends.cuda.matmul.allow_tf32 = True

    model_path = (
        args.model_path
        or Path(train_cfg.get("model_path", r"E:\accelerator\qwen2g\model"))
    ).resolve()
    if not (model_path / "model.safetensors").is_file():
        raise FileNotFoundError(
            f"Validated local model not found at {model_path}; run download_model.ps1 first"
        )
    tokenizer = AutoTokenizer.from_pretrained(
        model_path, use_fast=True, local_files_only=True
    )
    if tokenizer.pad_token_id is None:
        tokenizer.pad_token = tokenizer.eos_token

    model = AutoModelForCausalLM.from_pretrained(
        model_path,
        dtype=torch.bfloat16,
        low_cpu_mem_usage=True,
        local_files_only=True,
    )
    expected_model = {
        "num_hidden_layers": int(model_cfg["num_hidden_layers"]),
        "hidden_size": int(model_cfg["hidden_size"]),
        "intermediate_size": int(model_cfg["intermediate_size"]),
        "num_attention_heads": int(model_cfg["num_attention_heads"]),
        "num_key_value_heads": int(model_cfg["num_key_value_heads"]),
    }
    for name, expected in expected_model.items():
        actual = int(getattr(model.config, name))
        if actual != expected:
            raise ValueError(
                f"{name} mismatch for {model_path}: expected {expected}, got {actual}"
            )
    model.config.use_cache = False
    model.gradient_checkpointing_enable(gradient_checkpointing_kwargs={"use_reentrant": False})

    lora = LoraConfig(
        r=int(train_cfg["lora_rank"]),
        lora_alpha=int(train_cfg["lora_alpha"]),
        lora_dropout=0.05,
        bias="none",
        task_type="CAUSAL_LM",
        target_modules=[
            "q_proj",
            "k_proj",
            "v_proj",
            "o_proj",
            "gate_proj",
            "up_proj",
            "down_proj",
        ],
    )
    model = get_peft_model(model, lora)
    model.print_trainable_parameters()

    dataset_dir = (
        args.dataset_dir
        or Path(
            train_cfg.get(
                "dataset_dir",
                r"E:\accelerator\qwen2g\dataset\everyday-conversations",
            )
        )
    ).resolve()
    train_parquet = dataset_dir / "train.parquet"
    test_parquet = dataset_dir / "test.parquet"
    if not train_parquet.is_file() or not test_parquet.is_file():
        raise FileNotFoundError(
            f"local SmolTalk parquet files not found at {dataset_dir}; "
            "run download_dataset.ps1 first"
        )
    dataset_bundle = load_dataset(
        "parquet",
        data_files={"train": str(train_parquet), "test": str(test_parquet)},
    )
    max_samples = args.max_samples or int(train_cfg["max_samples"])
    dataset = dataset_bundle["train"].shuffle(seed=20260719).select(
        range(min(max_samples, len(dataset_bundle["train"])))
    )
    max_length = int(model_cfg["training_context"])

    def tokenize(example: dict) -> dict:
        return tokenize_assistant_only(
            tokenizer, example["messages"], max_length=max_length
        )

    tokenized = dataset.map(tokenize, remove_columns=dataset.column_names, num_proc=1)
    if args.eval_samples < 1:
        raise ValueError("--eval-samples must be at least 1")
    eval_count = min(args.eval_samples, len(dataset_bundle["test"]))
    eval_source = dataset_bundle["test"].select(
        range(min(eval_count, len(dataset_bundle["test"])))
    )
    eval_tokenized = eval_source.map(
        tokenize, remove_columns=eval_source.column_names, num_proc=1
    )
    output = (
        args.output
        or Path(train_cfg.get("output", r"E:\accelerator\qwen2g\lora"))
    ).resolve()
    output.mkdir(parents=True, exist_ok=True)

    training_args = TrainingArguments(
        output_dir=str(output),
        num_train_epochs=args.epochs or float(train_cfg["epochs"]),
        per_device_train_batch_size=int(train_cfg["micro_batch_size"]),
        per_device_eval_batch_size=1,
        gradient_accumulation_steps=int(train_cfg["gradient_accumulation"]),
        learning_rate=float(train_cfg["learning_rate"]),
        lr_scheduler_type="cosine",
        warmup_ratio=0.05,
        weight_decay=0.01,
        bf16=True,
        tf32=True,
        gradient_checkpointing=True,
        logging_steps=5,
        eval_strategy="no",
        save_strategy="steps",
        save_steps=50,
        save_total_limit=2,
        report_to="none",
        dataloader_num_workers=0,
        eval_accumulation_steps=1,
        prediction_loss_only=True,
        remove_unused_columns=False,
    )
    collator = DataCollatorForSeq2Seq(
        tokenizer=tokenizer,
        padding=True,
        pad_to_multiple_of=16,
        label_pad_token_id=-100,
        return_tensors="pt",
    )
    trainer = Trainer(
        model=model,
        args=training_args,
        train_dataset=tokenized,
        eval_dataset=eval_tokenized,
        data_collator=collator,
    )
    result = trainer.train(resume_from_checkpoint=True if args.resume else None)
    metrics = dict(result.metrics)
    torch.cuda.empty_cache()
    metrics.update(trainer.evaluate())
    metrics["cuda_peak_allocated_mib"] = round(
        torch.cuda.max_memory_allocated() / (1024 * 1024), 2
    )
    metrics["cuda_peak_reserved_mib"] = round(
        torch.cuda.max_memory_reserved() / (1024 * 1024), 2
    )
    trainer.save_model(str(output / "final_adapter"))
    tokenizer.save_pretrained(str(output / "final_adapter"))
    metrics["target"] = str(target_path)
    metrics["model_path"] = str(model_path)
    metrics["dataset_dir"] = str(dataset_dir)
    metrics["num_hidden_layers"] = int(model.config.num_hidden_layers)
    (output / "training_result.json").write_text(
        json.dumps(metrics, indent=2), encoding="utf-8"
    )
    print(json.dumps(metrics, indent=2))
    print("QWEN_2G_LORA_TRAINING_PASS")


if __name__ == "__main__":
    os.environ.setdefault("TOKENIZERS_PARALLELISM", "false")
    main()
