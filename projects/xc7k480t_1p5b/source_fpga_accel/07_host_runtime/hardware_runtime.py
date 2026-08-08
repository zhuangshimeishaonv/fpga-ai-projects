from __future__ import annotations

import subprocess
import tempfile
from pathlib import Path
from typing import Any

import numpy as np

from runtime import TinyLLMRuntime, _as_f32


class XDMAHardwareRuntime(TinyLLMRuntime):
    """Complete Tiny LLM runtime with every linear layer executed by FPGA GEMV."""

    C0_END = 0x80000000
    AXI_WORD_BYTES = 16
    GEMV_MAX_COLS = 512

    def __init__(
        self,
        artifact_dir: str | Path,
        *,
        xdma_ddr: str | Path,
        gemv_host: str | Path,
        model_base: int = 0x00100000,
        input_address: int = 0x01000000,
        output_address: int = 0x01100000,
        verify_hash: bool = True,
    ):
        super().__init__(artifact_dir, mode="int8", verify_hash=verify_hash)
        self.xdma_ddr = Path(xdma_ddr).resolve()
        self.gemv_host = Path(gemv_host).resolve()
        self.model_base = int(model_base)
        self.input_address = int(input_address)
        self.output_address = int(output_address)
        self.gemv_calls = 0
        self._validate_memory_layout()

    @staticmethod
    def _ranges_overlap(a_start: int, a_size: int, b_start: int, b_size: int) -> bool:
        return a_start < b_start + b_size and b_start < a_start + a_size

    def _validate_memory_layout(self) -> None:
        model_size = self.model.model_path.stat().st_size
        gemv_entries = [
            entry
            for entry in self.model.entries.values()
            if entry["dtype"] == "int8" and len(entry["shape"]) == 2
        ]
        if not gemv_entries:
            raise ValueError("export contains no rank-2 INT8 GEMV weights")

        max_input_size = 0
        max_output_size = 0
        for entry in gemv_entries:
            rows, cols = (int(value) for value in entry["shape"])
            if rows <= 0 or cols <= 0 or cols > self.GEMV_MAX_COLS:
                raise ValueError(
                    f"unsupported GEMV shape {entry['shape']} for {entry['name']}"
                )
            if entry.get("layout") != "row_major":
                raise ValueError(f"GEMV weight is not row-major: {entry['name']}")
            if cols % self.AXI_WORD_BYTES:
                raise ValueError(
                    f"GEMV weight rows require 16-byte padding: {entry['name']}"
                )
            offset = int(entry["offset"])
            size = int(entry["size_bytes"])
            if offset % self.AXI_WORD_BYTES:
                raise ValueError(f"GEMV weight is not 16-byte aligned: {entry['name']}")
            if size != rows * cols or offset + size > model_size:
                raise ValueError(f"invalid GEMV tensor extent: {entry['name']}")
            max_input_size = max(max_input_size, cols)
            max_output_size = max(max_output_size, rows * 4)

        regions = [
            ("model", self.model_base, model_size, self.AXI_WORD_BYTES),
            ("input", self.input_address, max_input_size, self.AXI_WORD_BYTES),
            ("output", self.output_address, max_output_size, 4),
        ]
        for name, start, size, alignment in regions:
            if start < 0 or start % alignment:
                raise ValueError(f"{name} address is not {alignment}-byte aligned: {start:#x}")
            if start + size > self.C0_END:
                raise ValueError(
                    f"{name} region [{start:#x}, {start + size:#x}) exceeds C0"
                )
        for index, (a_name, a_start, a_size, _) in enumerate(regions):
            for b_name, b_start, b_size, _ in regions[index + 1 :]:
                if self._ranges_overlap(a_start, a_size, b_start, b_size):
                    raise ValueError(f"{a_name} and {b_name} DDR regions overlap")

    def _run(self, command: list[str]) -> None:
        completed = subprocess.run(command, text=True, capture_output=True, check=False)
        if completed.returncode != 0:
            rendered = subprocess.list2cmdline(command)
            raise RuntimeError(
                f"command failed ({completed.returncode}): {rendered}\n"
                f"stdout:\n{completed.stdout}\nstderr:\n{completed.stderr}"
            )

    def check_device(self) -> None:
        self._run([str(self.xdma_ddr), "info"])

    def load_model(self) -> None:
        self._run(
            [
                str(self.xdma_ddr),
                "write",
                "--address",
                hex(self.model_base),
                "--input",
                str(self.model.model_path),
            ]
        )

    def _resolve_weight_entry(self, weight_name: str) -> dict[str, Any]:
        resolved = self.model.aliases.get(weight_name, weight_name)
        try:
            entry = self.model.entries[resolved]
        except KeyError as exc:
            raise KeyError(f"missing exported weight entry {weight_name}") from exc
        if entry["dtype"] != "int8" or len(entry["shape"]) != 2:
            raise ValueError(f"FPGA GEMV requires a rank-2 INT8 weight: {weight_name}")
        return entry

    def _execute_gemv(
        self,
        *,
        weight_address: int,
        qinput: np.ndarray,
        rows: int,
        cols: int,
    ) -> np.ndarray:
        with tempfile.TemporaryDirectory(prefix="tiny_llm_xdma_") as directory:
            root = Path(directory)
            input_file = root / "input_i8.bin"
            output_file = root / "output_i32.bin"
            input_file.write_bytes(np.ascontiguousarray(qinput, dtype=np.int8).tobytes())
            self._run(
                [
                    str(self.xdma_ddr),
                    "write",
                    "--address",
                    hex(self.input_address),
                    "--input",
                    str(input_file),
                ]
            )
            self._run(
                [
                    str(self.gemv_host),
                    "run",
                    "--weights",
                    hex(weight_address),
                    "--input",
                    hex(self.input_address),
                    "--output",
                    hex(self.output_address),
                    "--rows",
                    str(rows),
                    "--cols",
                    str(cols),
                    "--timeout-ms",
                    "10000",
                    "--output-file",
                    str(output_file),
                ]
            )
            raw = output_file.read_bytes()
        expected_size = rows * np.dtype("<i4").itemsize
        if len(raw) != expected_size:
            raise RuntimeError(
                f"GEMV returned {len(raw)} bytes, expected {expected_size} bytes"
            )
        return np.frombuffer(raw, dtype="<i4").copy()

    def linear(
        self,
        module_name: str,
        x: np.ndarray,
        *,
        weight_name: str | None = None,
        trace: dict[str, Any] | None = None,
    ) -> np.ndarray:
        x = _as_f32(x)
        weight_name = weight_name or f"{module_name}.weight"
        weight = self.model.quantized(weight_name)
        if x.ndim != 1:
            raise ValueError(f"hardware GEMV accepts one vector, got shape {x.shape}")
        rows, cols = weight.qvalue.shape
        if x.size != cols:
            raise ValueError(f"{module_name}: input width {x.size} != weight width {cols}")

        scale_name = f"{module_name}.input"
        input_scale = self.model.activation_scales[scale_name]
        qinput = self._quantize_activation(x, input_scale)
        entry = self._resolve_weight_entry(weight_name)
        weight_address = self.model_base + int(entry["offset"])
        accumulator = self._execute_gemv(
            weight_address=weight_address,
            qinput=qinput,
            rows=rows,
            cols=cols,
        )
        self.gemv_calls += 1
        output = (
            accumulator.astype(np.float32) * input_scale * weight.scales
        ).astype(np.float32)
        if trace is not None:
            trace[module_name] = {
                "numeric_path": "FPGA INT8 x INT8 -> INT32; CPU float32 dequantize",
                "weight_address": weight_address,
                "input_scale": float(input_scale),
                "weight_scales": weight.scales.copy(),
                "qinput": qinput.copy(),
                "accumulator": accumulator.copy(),
                "output": output.copy(),
            }
        return output
