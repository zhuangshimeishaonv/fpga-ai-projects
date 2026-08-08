from __future__ import annotations

from pathlib import Path

from transformers import AutoTokenizer

from train_lora import tokenize_assistant_only


MODEL = Path(r"E:\accelerator\qwen2g\model")


def main() -> None:
    tokenizer = AutoTokenizer.from_pretrained(MODEL, local_files_only=True)
    messages = [
        {"role": "user", "content": "Secret user marker 314159."},
        {"role": "assistant", "content": "Visible answer marker 271828."},
        {"role": "user", "content": "Second user marker 161803."},
        {"role": "assistant", "content": "Second answer marker 141421."},
    ]
    encoded = tokenize_assistant_only(tokenizer, messages, max_length=512)
    labels = encoded["labels"]
    supervised_ids = [label for label in labels if label != -100]
    supervised_text = tokenizer.decode(supervised_ids, skip_special_tokens=False)

    assert len(encoded["input_ids"]) == len(encoded["attention_mask"]) == len(labels)
    assert "Visible answer marker" in supervised_text
    assert "Second answer marker" in supervised_text
    assert "Secret user marker" not in supervised_text
    assert "Second user marker" not in supervised_text
    im_end_id = tokenizer.convert_tokens_to_ids("<|im_end|>")
    assert im_end_id in supervised_ids

    truncated = tokenize_assistant_only(tokenizer, messages, max_length=64)
    assert len(truncated["input_ids"]) == 64
    assert any(label != -100 for label in truncated["labels"])
    print("QWEN2G_ASSISTANT_LABEL_TEST_PASS")


if __name__ == "__main__":
    main()
