from __future__ import annotations

import argparse
import hashlib
import struct
import subprocess
import sys
import tempfile
from pathlib import Path


HERE = Path(__file__).resolve().parent
EXPECTED_METADATA_BYTES = 16_777_216
EXPECTED_MODEL_BYTES = 1_547_047_424
EXPECTED_METADATA_SHA256 = "58e2ec1c80dcb51c745bda0a79bbe1495c60a0a51a1a1f878ebef0408d2969c8"
EXPECTED_MODEL_SHA256 = "ade906fe0d2430037ae24482ba00a589873580d5ffbb4d173ff55e1a546f3440"


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(8 * 1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def run_checked(command: list[str], timeout: float | None = None) -> None:
    print(">", subprocess.list2cmdline(command))
    subprocess.run(command, check=True, timeout=timeout)


class FPGAChat:
    def __init__(self, executable: Path, tokenizer_dir: Path, timeout_ms: int) -> None:
        from transformers import AutoTokenizer

        if not executable.is_file():
            raise FileNotFoundError(f"Native FPGA tool does not exist: {executable}")
        self.executable = executable
        self.tokenizer = AutoTokenizer.from_pretrained(
            tokenizer_dir, local_files_only=True, trust_remote_code=False
        )
        self.timeout_ms = timeout_ms

    def generate(self, messages: list[dict[str, str]], max_new_tokens: int) -> str:
        prompt_ids = self.tokenizer.apply_chat_template(
            messages, tokenize=True, add_generation_prompt=True
        )
        if len(prompt_ids) + max_new_tokens > 4096:
            raise ValueError("Prompt plus requested output exceeds 4096 tokens")
        eos_token_id = int(self.tokenizer.eos_token_id)
        with tempfile.TemporaryDirectory(prefix="qwen_fpga_") as directory:
            root = Path(directory)
            prompt_file = root / "prompt_tokens.bin"
            output_file = root / "result_tokens.bin"
            prompt_file.write_bytes(struct.pack(f"<{len(prompt_ids)}I", *prompt_ids))
            run_checked(
                [
                    str(self.executable),
                    "run",
                    "--prompt",
                    str(prompt_file),
                    "--output",
                    str(output_file),
                    "--max-new",
                    str(max_new_tokens),
                    "--eos",
                    str(eos_token_id),
                    "--timeout-ms",
                    str(self.timeout_ms),
                ],
                timeout=self.timeout_ms / 1000 + 60,
            )
            raw = output_file.read_bytes()
        if not raw or len(raw) % 4:
            raise RuntimeError("FPGA returned an invalid token file")
        generated_ids = struct.unpack(f"<{len(raw) // 4}I", raw)
        return self.tokenizer.decode(generated_ids, skip_special_tokens=True).strip()


def validate_image(metadata: Path, model: Path) -> None:
    checks = (
        (metadata, EXPECTED_METADATA_BYTES, EXPECTED_METADATA_SHA256),
        (model, EXPECTED_MODEL_BYTES, EXPECTED_MODEL_SHA256),
    )
    for path, expected_bytes, expected_hash in checks:
        if path.stat().st_size != expected_bytes:
            raise RuntimeError(f"Unexpected size for {path}: {path.stat().st_size}")
        actual_hash = sha256(path)
        if actual_hash != expected_hash:
            raise RuntimeError(f"SHA-256 mismatch for {path}: {actual_hash}")


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Persistent Qwen FPGA runtime")
    parser.add_argument("--fpga-tool", type=Path, default=HERE / "bin" / "qwen_fpga.exe")
    parser.add_argument("--tokenizer", type=Path, default=HERE / "tokenizer")
    parser.add_argument("--timeout-ms", type=int, default=1_800_000)
    subparsers = parser.add_subparsers(dest="command", required=True)

    subparsers.add_parser("info", help="Show XDMA and MIG status")

    load = subparsers.add_parser("load", help="Verify and load the 2 GiB image")
    load.add_argument(
        "--metadata",
        type=Path,
        default=HERE / "quantized" / "metadata_q14_10_score22.bin",
    )
    load.add_argument("--model", type=Path, default=HERE / "quantized" / "model.bin")

    ask = subparsers.add_parser("ask", help="Run one chat turn")
    ask.add_argument("--prompt", required=True)
    ask.add_argument("--max-new-tokens", type=int, default=64)

    interactive = subparsers.add_parser("interactive", help="Keep chat history across turns")
    interactive.add_argument("--max-new-tokens", type=int, default=64)
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    if args.timeout_ms <= 0:
        raise ValueError("--timeout-ms must be positive")
    if args.command == "info":
        run_checked([str(args.fpga_tool), "info"])
        return 0
    if args.command == "load":
        validate_image(args.metadata, args.model)
        run_checked(
            [
                str(args.fpga_tool),
                "load",
                "--metadata",
                str(args.metadata),
                "--model",
                str(args.model),
            ]
        )
        return 0

    runtime = FPGAChat(args.fpga_tool, args.tokenizer, args.timeout_ms)
    if args.command == "ask":
        response = runtime.generate(
            [{"role": "user", "content": args.prompt}], args.max_new_tokens
        )
        print(response)
        return 0

    messages: list[dict[str, str]] = []
    print("Type /exit to stop.")
    while True:
        prompt = input("you> ").strip()
        if prompt == "/exit":
            break
        if not prompt:
            continue
        messages.append({"role": "user", "content": prompt})
        response = runtime.generate(messages, args.max_new_tokens)
        print(f"fpga> {response}")
        messages.append({"role": "assistant", "content": response})
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except subprocess.CalledProcessError as error:
        print(f"FPGA command exited with status {error.returncode}.", file=sys.stderr)
        raise SystemExit(error.returncode or 1)
