from __future__ import annotations

import argparse
import base64
import queue
import struct
import subprocess
import sys
import tempfile
import threading
import time
import uuid
from collections.abc import Callable
from pathlib import Path, PureWindowsPath


DEFAULT_KEY = Path.home() / ".ssh" / "fpga_reboot_ed25519"
DEFAULT_TOKENIZER = Path(r"E:\accelerator\qwen2g\model")
DEFAULT_REMOTE_ROOT = "C:/Xilinx/XDMA/qwen_runtime"
DEFAULT_METADATA_NAME = "metadata_q14_10_score22.bin"
DEFAULT_MODEL_NAME = "model.bin"
CONTEXT_TOKENS = 4096
AUTO_MAX_NEW_TOKENS = 32
QWEN_END_TOKEN_IDS = frozenset((151643, 151645))


def run_checked(command: list[str], timeout: float | None = None) -> str:
    completed = subprocess.run(
        command,
        check=False,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=timeout,
    )
    output = completed.stdout.strip()
    if completed.returncode != 0:
        detail = output or f"exit status {completed.returncode}"
        raise RuntimeError(f"Command failed: {detail}")
    return output


def run_streaming_checked(
    command: list[str], on_line: Callable[[str], None], timeout: float
) -> str:
    process = subprocess.Popen(
        command,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        encoding="utf-8",
        errors="replace",
        bufsize=1,
    )
    lines: list[str] = []
    output_queue: queue.Queue[str | None] = queue.Queue()

    def read_output() -> None:
        assert process.stdout is not None
        for line in process.stdout:
            output_queue.put(line.rstrip("\r\n"))
        output_queue.put(None)

    reader = threading.Thread(target=read_output, daemon=True)
    reader.start()
    deadline = time.monotonic() + timeout
    while True:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            process.kill()
            raise subprocess.TimeoutExpired(command, timeout, "\n".join(lines))
        try:
            line = output_queue.get(timeout=min(0.2, remaining))
        except queue.Empty:
            continue
        if line is None:
            break
        lines.append(line)
        on_line(line)

    return_code = process.wait(timeout=max(0.1, deadline - time.monotonic()))
    output = "\n".join(lines).strip()
    if return_code != 0:
        detail = output or f"exit status {return_code}"
        raise RuntimeError(f"Command failed: {detail}")
    return output


class RemoteFPGA:
    def __init__(
        self,
        host: str,
        user: str,
        key: Path,
        remote_root: str,
        timeout_ms: int,
        metadata_name: str,
        model_name: str,
    ) -> None:
        if not key.is_file():
            raise FileNotFoundError(f"SSH key does not exist: {key}")
        self.target = f"{user}@{host}"
        self.key = key
        self.remote_root = remote_root.rstrip("/\\")
        self.remote_tool = f"{self.remote_root}/bin/qwen_fpga.exe"
        self.remote_io = f"{self.remote_root}/io"
        self.timeout_ms = timeout_ms
        self.metadata_name = metadata_name
        self.model_name = model_name

    def ssh_base(self) -> list[str]:
        return [
            "ssh",
            "-i",
            str(self.key),
            "-o",
            "BatchMode=yes",
            "-o",
            "ConnectTimeout=8",
            "-o",
            "ServerAliveInterval=15",
            "-o",
            "ServerAliveCountMax=3",
            self.target,
        ]

    def scp_base(self) -> list[str]:
        return [
            "scp",
            "-i",
            str(self.key),
            "-o",
            "BatchMode=yes",
            "-o",
            "ConnectTimeout=8",
        ]

    def powershell(self, script: str, timeout: float = 30) -> str:
        encoded = base64.b64encode(script.encode("utf-16-le")).decode("ascii")
        return run_checked(
            self.ssh_base()
            + [
                "powershell.exe",
                "-NoLogo",
                "-NoProfile",
                "-NonInteractive",
                "-OutputFormat",
                "Text",
                "-EncodedCommand",
                encoded,
            ],
            timeout=timeout,
        )

    def native(
        self,
        arguments: list[str],
        timeout: float,
        on_line: Callable[[str], None] | None = None,
    ) -> str:
        command = self.ssh_base() + [self.remote_tool] + arguments
        if on_line is not None:
            return run_streaming_checked(command, on_line, timeout)
        return run_checked(command, timeout=timeout)

    def info(self) -> str:
        return self.native(["info"], timeout=30)

    def load(self) -> str:
        return self.native(
            [
                "load",
                "--metadata",
                f"{self.remote_root}/quantized/{self.metadata_name}",
                "--model",
                f"{self.remote_root}/quantized/{self.model_name}",
            ],
            timeout=900,
        )

    def _ensure_io_directory(self) -> None:
        windows_path = str(PureWindowsPath(self.remote_io))
        self.powershell(
            f"New-Item -ItemType Directory -Force -Path "
            f"'{windows_path}' | Out-Null"
        )

    def _remove_remote_files(self, paths: list[str]) -> None:
        quoted = ",".join(f"'{str(PureWindowsPath(path))}'" for path in paths)
        self.powershell(
            f"$paths=@({quoted}); foreach($path in $paths) "
            "{ Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }"
        )

    def generate_tokens(
        self,
        prompt_ids: list[int],
        max_new_tokens: int,
        eos_token_id: int,
        progress_callback: Callable[[str], None] | None = None,
    ) -> tuple[list[int], str]:
        transfer_id = uuid.uuid4().hex
        remote_prompt = f"{self.remote_io}/{transfer_id}.prompt.bin"
        remote_result = f"{self.remote_io}/{transfer_id}.result.bin"
        self._ensure_io_directory()
        with tempfile.TemporaryDirectory(prefix="qwen_remote_") as directory:
            local_root = Path(directory)
            local_prompt = local_root / "prompt.bin"
            local_result = local_root / "result.bin"
            local_prompt.write_bytes(struct.pack(f"<{len(prompt_ids)}I", *prompt_ids))
            try:
                run_checked(
                    self.scp_base()
                    + [str(local_prompt), f"{self.target}:{remote_prompt}"],
                    timeout=60,
                )
                output = self.native(
                    [
                        "run",
                        "--prompt",
                        remote_prompt,
                        "--output",
                        remote_result,
                        "--max-new",
                        str(max_new_tokens),
                        "--eos",
                        str(eos_token_id),
                        "--timeout-ms",
                        str(self.timeout_ms),
                    ],
                    timeout=self.timeout_ms / 1000 + 60,
                    on_line=progress_callback,
                )
                run_checked(
                    self.scp_base()
                    + [f"{self.target}:{remote_result}", str(local_result)],
                    timeout=60,
                )
                raw = local_result.read_bytes()
            finally:
                self._remove_remote_files([remote_prompt, remote_result])
        if not raw or len(raw) % 4:
            raise RuntimeError("FPGA returned an invalid token file")
        return list(struct.unpack(f"<{len(raw) // 4}I", raw)), output


class RemoteFPGAChat:
    def __init__(self, remote: RemoteFPGA, tokenizer_dir: Path) -> None:
        from transformers import AutoTokenizer

        self.remote = remote
        self.tokenizer = AutoTokenizer.from_pretrained(
            tokenizer_dir, local_files_only=True, trust_remote_code=False
        )

    def _decode_result(self, result_ids: list[int]) -> str:
        vocab_size = len(self.tokenizer)
        invalid_ids = [token_id for token_id in result_ids if token_id >= vocab_size]
        if invalid_ids:
            raise RuntimeError(
                "FPGA returned token IDs outside the tokenizer vocabulary: "
                f"{invalid_ids[:8]}"
            )

        stop_ids = QWEN_END_TOKEN_IDS | {int(self.tokenizer.eos_token_id)}
        visible_ids: list[int] = []
        for token_id in result_ids:
            if token_id in stop_ids:
                break
            visible_ids.append(token_id)

        response = self.tokenizer.decode(
            visible_ids, skip_special_tokens=True
        ).strip()
        replacement_count = response.count("\ufffd")
        control_count = sum(
            1 for char in response if ord(char) < 32 and char not in "\r\n\t"
        )
        if not response:
            raise RuntimeError(
                "FPGA generated no visible text. Check the raw token log and the "
                "fixed-point inference path."
            )
        if replacement_count >= 2 or control_count:
            raise RuntimeError(
                "FPGA generated invalid text; the returned token sequence is likely "
                "numerically incorrect. Raw token IDs: "
                f"{result_ids[:32]}"
            )
        return response

    def generate(
        self,
        messages: list[dict[str, str]],
        max_new_tokens: int | None,
        progress_callback: Callable[[str], None] | None = None,
    ) -> tuple[str, str]:
        prompt_ids = self.tokenizer.apply_chat_template(
            messages, tokenize=True, add_generation_prompt=True
        )
        available_tokens = CONTEXT_TOKENS - len(prompt_ids)
        requested_tokens = (
            min(AUTO_MAX_NEW_TOKENS, available_tokens)
            if max_new_tokens is None
            else max_new_tokens
        )
        if requested_tokens <= 0 or len(prompt_ids) + requested_tokens > CONTEXT_TOKENS:
            raise ValueError("Prompt plus requested output exceeds 4096 tokens")
        result_ids, runtime_output = self.remote.generate_tokens(
            prompt_ids,
            requested_tokens,
            int(self.tokenizer.eos_token_id),
            progress_callback,
        )
        stop_ids = QWEN_END_TOKEN_IDS | {int(self.tokenizer.eos_token_id)}
        if not any(token_id in stop_ids for token_id in result_ids):
            raise RuntimeError(
                "FPGA did not emit an end token before the 32-token safety limit. "
                "The output was rejected because the fixed-point inference result "
                f"is likely incorrect. Raw token IDs: {result_ids[:32]}"
            )
        response = self._decode_result(result_ids)
        return response, runtime_output


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Chat with the XDMA-connected FPGA on a remote Windows host"
    )
    parser.add_argument("--host", default="192.168.1.143")
    parser.add_argument("--user", default="viva")
    parser.add_argument("--key", type=Path, default=DEFAULT_KEY)
    parser.add_argument("--remote-root", default=DEFAULT_REMOTE_ROOT)
    parser.add_argument("--tokenizer", type=Path, default=DEFAULT_TOKENIZER)
    parser.add_argument("--timeout-ms", type=int, default=1_800_000)
    parser.add_argument("--metadata-name", default=DEFAULT_METADATA_NAME)
    parser.add_argument("--model-name", default=DEFAULT_MODEL_NAME)
    subparsers = parser.add_subparsers(dest="command", required=True)
    subparsers.add_parser("info", help="Show remote XDMA, MIG, and Qwen status")
    subparsers.add_parser("load", help="Load the quantized model into FPGA DDR")
    ask = subparsers.add_parser("ask", help="Run one chat turn")
    ask.add_argument("--prompt", required=True)
    ask.add_argument("--max-new-tokens", type=int, default=32)
    interactive = subparsers.add_parser("interactive", help="Start an interactive chat")
    interactive.add_argument("--max-new-tokens", type=int, default=32)
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    if args.timeout_ms <= 0:
        raise ValueError("--timeout-ms must be positive")
    remote = RemoteFPGA(
        args.host,
        args.user,
        args.key,
        args.remote_root,
        args.timeout_ms,
        args.metadata_name,
        args.model_name,
    )
    if args.command == "info":
        print(remote.info())
        return 0
    if args.command == "load":
        print(remote.info())
        print(remote.load())
        return 0

    print(remote.info())
    chat = RemoteFPGAChat(remote, args.tokenizer)
    if args.command == "ask":
        response, runtime_output = chat.generate(
            [{"role": "user", "content": args.prompt}], args.max_new_tokens
        )
        print(runtime_output)
        print(response)
        return 0

    messages: list[dict[str, str]] = []
    print("Type /exit to stop, or /clear to clear the chat history.")
    while True:
        try:
            prompt = input("you> ").strip()
        except (EOFError, KeyboardInterrupt):
            print()
            break
        if prompt == "/exit":
            break
        if prompt == "/clear":
            messages.clear()
            print("History cleared.")
            continue
        if not prompt:
            continue
        messages.append({"role": "user", "content": prompt})
        try:
            response, runtime_output = chat.generate(
                messages, args.max_new_tokens
            )
        except Exception:
            messages.pop()
            raise
        print(runtime_output)
        print(f"fpga> {response}")
        messages.append({"role": "assistant", "content": response})
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (FileNotFoundError, RuntimeError, ValueError, subprocess.TimeoutExpired) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        raise SystemExit(1)
