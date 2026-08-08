from __future__ import annotations

import argparse
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
PACKAGED_RUNTIME = HERE / "runtime.py"
SOURCE_RUNTIME_DIR = HERE.parents[0] / "05_runtime"
if PACKAGED_RUNTIME.is_file():
    sys.path.insert(0, str(HERE))
else:
    sys.path.insert(0, str(SOURCE_RUNTIME_DIR))

from runtime import default_artifact_dir  # noqa: E402
from hardware_runtime import XDMAHardwareRuntime  # noqa: E402


def auto_int(value: str) -> int:
    return int(value, 0)


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Tiny LLM FPGA GEMV runtime")
    packaged_model = HERE / "model"
    artifact_default = packaged_model if packaged_model.is_dir() else default_artifact_dir()
    parser.add_argument("--artifacts", type=Path, default=artifact_default)
    parser.add_argument(
        "--xdma-ddr",
        type=Path,
        default=Path(r"C:\Xilinx\XDMA\ddr_tool\bin\xdma_ddr.exe"),
    )
    parser.add_argument(
        "--gemv-host",
        type=Path,
        default=Path(r"C:\Xilinx\XDMA\llm_runtime\bin\gemv_host.exe"),
    )
    parser.add_argument("--input-address", type=auto_int, default=0x01000000)
    parser.add_argument("--output-address", type=auto_int, default=0x01100000)
    parser.add_argument("--skip-model-load", action="store_true")
    parser.add_argument("--prompt", default="Once upon a time")
    parser.add_argument("--max-new-tokens", type=int, default=2)
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    for label, path in (("XDMA DDR tool", args.xdma_ddr), ("GEMV host", args.gemv_host)):
        if not path.is_file():
            raise FileNotFoundError(f"{label} does not exist: {path}")
    runtime = XDMAHardwareRuntime(
        args.artifacts,
        xdma_ddr=args.xdma_ddr,
        gemv_host=args.gemv_host,
        input_address=args.input_address,
        output_address=args.output_address,
    )
    runtime.check_device()
    if not args.skip_model_load:
        runtime.load_model()
    prompt_tokens = runtime.model.encode(args.prompt)
    tokens, _, _, _ = runtime.generate(
        prompt_tokens,
        args.max_new_tokens,
        temperature=0.0,
    )
    print(runtime.model.decode(tokens))
    print(f"FPGA_GEMV_CALLS={runtime.gemv_calls}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
