from __future__ import annotations

import sys
import subprocess
import tempfile
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "fpga_accel" / "05_runtime"))

from runtime import TinyLLMRuntime  # noqa: E402
from hardware_runtime import XDMAHardwareRuntime  # noqa: E402


class SimulatedXDMAHardwareRuntime(XDMAHardwareRuntime):
    def _execute_gemv(self, *, weight_address, qinput, rows, cols):
        del weight_address
        for entry in self.model.entries.values():
            if entry["dtype"] == "int8" and entry["shape"] == [rows, cols]:
                candidate = self.model_base + int(entry["offset"])
                del candidate
        self._active_weight = self.model.quantized(self._active_weight_name)
        return np.matmul(
            qinput.astype(np.int32), self._active_weight.qvalue.astype(np.int32).T
        ).astype(np.int32)

    def linear(self, module_name, x, *, weight_name=None, trace=None):
        self._active_weight_name = weight_name or f"{module_name}.weight"
        return super().linear(module_name, x, weight_name=weight_name, trace=trace)


def main() -> int:
    artifacts = ROOT / "tiny_llm" / "artifacts" / "int8_export"
    software = TinyLLMRuntime(artifacts, mode="int8")
    hardware = SimulatedXDMAHardwareRuntime(
        artifacts,
        xdma_ddr=Path("xdma_ddr.exe"),
        gemv_host=Path("gemv_host.exe"),
    )
    if hardware.input_address != 0x01000000:
        raise AssertionError(
            f"default input buffer is outside the accepted C0 layout: "
            f"{hardware.input_address:#x}"
        )
    if hardware.output_address != 0x01100000:
        raise AssertionError(
            f"default output buffer is outside the accepted C0 layout: "
            f"{hardware.output_address:#x}"
        )
    invalid_layouts = [
        {"input_address": 0x00100000},
        {"output_address": 0x7FFFF000},
        {"input_address": 0x01000001},
    ]
    for overrides in invalid_layouts:
        try:
            SimulatedXDMAHardwareRuntime(
                artifacts,
                xdma_ddr=Path("xdma_ddr.exe"),
                gemv_host=Path("gemv_host.exe"),
                **overrides,
            )
        except ValueError:
            pass
        else:
            raise AssertionError(f"invalid DDR layout was accepted: {overrides}")
    rng = np.random.default_rng(20260719)
    cases = [
        ("blocks.0.attn.qkv", 128),
        ("blocks.2.ffn.down", 384),
        ("lm_head", 128),
    ]
    for name, width in cases:
        x = rng.normal(0.0, 0.5, width).astype(np.float32)
        weight_name = "lm_head.weight" if name == "lm_head" else None
        expected = software.linear(name, x, weight_name=weight_name)
        actual = hardware.linear(name, x, weight_name=weight_name)
        np.testing.assert_array_equal(actual, expected)

    prompt = software.model.encode("Once upon a time")
    expected_tokens, expected_logits, expected_state, _ = software.generate(
        prompt,
        2,
        temperature=0.0,
    )
    hardware.gemv_calls = 0
    actual_tokens, actual_logits, actual_state, _ = hardware.generate(
        prompt,
        2,
        temperature=0.0,
    )
    np.testing.assert_array_equal(actual_tokens, expected_tokens)
    np.testing.assert_array_equal(actual_logits, expected_logits)
    if actual_state.token_count != expected_state.token_count:
        raise AssertionError(
            f"KV token count mismatch: {actual_state.token_count} != "
            f"{expected_state.token_count}"
        )
    for layer_index, (actual_layer, expected_layer) in enumerate(
        zip(actual_state.layers, expected_state.layers, strict=True)
    ):
        np.testing.assert_array_equal(
            actual_layer.key,
            expected_layer.key,
            err_msg=f"layer {layer_index} K cache mismatch",
        )
        np.testing.assert_array_equal(
            actual_layer.value,
            expected_layer.value,
            err_msg=f"layer {layer_index} V cache mismatch",
        )
    expected_calls = (len(prompt) + 2) * (software.model.config.n_layer * 5 + 1)
    if hardware.gemv_calls != expected_calls:
        raise AssertionError(
            f"GEMV call count mismatch: {hardware.gemv_calls} != {expected_calls}"
        )

    with tempfile.TemporaryDirectory(prefix="tiny_llm_package_") as directory:
        package = Path(directory)
        for source in [
            ROOT / "fpga_accel" / "07_host_runtime" / "hardware_cli.py",
            ROOT / "fpga_accel" / "07_host_runtime" / "hardware_runtime.py",
            ROOT / "fpga_accel" / "05_runtime" / "runtime.py",
        ]:
            (package / source.name).write_bytes(source.read_bytes())
        model_dir = package / "model"
        model_dir.mkdir()
        for name in ["manifest.json", "model.bin", "tokenizer.json"]:
            source = artifacts / name
            (model_dir / name).write_bytes(source.read_bytes())
        completed = subprocess.run(
            [sys.executable, str(package / "hardware_cli.py"), "--help"],
            cwd=package,
            text=True,
            capture_output=True,
            check=False,
        )
        if completed.returncode != 0 or "Tiny LLM FPGA GEMV runtime" not in completed.stdout:
            raise AssertionError(
                f"packaged runtime failed to start:\n{completed.stdout}\n{completed.stderr}"
            )
    print("PASS: simulated XDMA backend is bit-exact with software INT32 GEMV")
    print("PASS: production transient buffers default to the accepted C0 window")
    print("PASS: invalid, overlapping, and out-of-range DDR layouts are rejected")
    print(
        "PASS: complete hybrid generation matches tokens, logits, KV cache; "
        f"GEMV calls={hardware.gemv_calls}"
    )
    print("PASS: packaged remote layout starts with local runtime.py and model directory")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
