from __future__ import annotations

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import numpy as np


ROOT = Path(__file__).resolve().parents[1]
PROJECT_ROOT = ROOT.parents[1]
ARTIFACTS = PROJECT_ROOT / "tiny_llm" / "artifacts" / "int8_export"
sys.path.insert(0, str(ROOT))

from runtime import ExportedModel, QuantizedTensor, TinyLLMRuntime


class RuntimeTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.export = ExportedModel(ARTIFACTS)

    def test_export_loader_and_alias(self) -> None:
        self.assertEqual(self.export.config.vocab_size, 2048)
        self.assertEqual(self.export.config.n_layer, 4)
        self.assertEqual(self.export.config.n_head, 4)
        self.assertEqual(len(self.export.entries), 30)
        self.assertIs(
            self.export.tensors["lm_head.weight"],
            self.export.tensors["token_embedding.weight"],
        )
        self.assertEqual(self.export.encode("A中"), [65, 228, 184, 173])
        self.assertEqual(self.export.decode([65, 228, 184, 173]), "A中")

    def test_int8_linear_has_exact_int32_accumulator(self) -> None:
        runtime = TinyLLMRuntime(ARTIFACTS, mode="int8")
        module = "blocks.0.ffn.up"
        scale = runtime.model.activation_scales[f"{module}.input"]
        source = np.linspace(-1.25, 1.25, runtime.config.d_model, dtype=np.float32)
        trace: dict = {}
        output = runtime.linear(module, source, trace=trace)
        record = trace[module]
        weight = runtime.model.quantized(f"{module}.weight")
        explicit = np.zeros(weight.qvalue.shape[0], dtype=np.int32)
        qinput = np.clip(np.rint(source / scale), -127, 127).astype(np.int8)
        for row in range(weight.qvalue.shape[0]):
            acc = 0
            for col in range(weight.qvalue.shape[1]):
                acc += int(weight.qvalue[row, col]) * int(qinput[col])
            explicit[row] = acc
        self.assertTrue(np.array_equal(record["qinput"], qinput))
        self.assertTrue(np.array_equal(record["accumulator"], explicit))
        expected = explicit.astype(np.float32) * scale * weight.scales
        self.assertTrue(np.array_equal(output, expected.astype(np.float32)))

    def test_dequant_runtime_matches_export_loaded_pytorch(self) -> None:
        try:
            import torch
        except ImportError as error:
            self.skipTest(f"PyTorch oracle unavailable: {error}")
        source_root = PROJECT_ROOT / "tiny_llm" / "src"
        sys.path.insert(0, str(source_root))
        from tiny_llm.config import ModelConfig
        from tiny_llm.model import TinyDecoderOnlyTransformer

        runtime = TinyLLMRuntime(ARTIFACTS, mode="dequant")
        config = ModelConfig(**runtime.model.manifest["model_config"])
        oracle = TinyDecoderOnlyTransformer(config)
        state = {}
        for name in runtime.model.entries:
            state[name] = torch.from_numpy(runtime.model.float_tensor(name))
        for alias, target in runtime.model.aliases.items():
            state[alias] = state[target]
        missing, unexpected = oracle.load_state_dict(state, strict=True)
        self.assertFalse(missing)
        self.assertFalse(unexpected)
        oracle.eval()

        tokens = runtime.model.encode("Once upon a time")
        logits_np, state_np, _ = runtime.prefill(tokens)
        cache = None
        with torch.no_grad():
            logits_torch = None
            for token in tokens:
                token_tensor = torch.tensor([[token]], dtype=torch.long)
                logits_torch, _, cache = oracle(token_tensor, past_kv=cache, return_cache=True)
        assert logits_torch is not None
        np.testing.assert_allclose(
            logits_np, logits_torch[0, -1].numpy(), rtol=2e-4, atol=2e-5
        )
        for layer, (key, value) in zip(state_np.layers, cache):
            np.testing.assert_allclose(layer.key, key[0].numpy(), rtol=2e-4, atol=2e-5)
            np.testing.assert_allclose(layer.value, value[0].numpy(), rtol=2e-4, atol=2e-5)

    def test_int8_generation_is_deterministic_and_cache_is_complete(self) -> None:
        runtime = TinyLLMRuntime(ARTIFACTS, mode="int8")
        prompt = runtime.model.encode("Once upon a time")
        first = runtime.generate(prompt, 8, temperature=0.0, seed=1)
        second = runtime.generate(prompt, 8, temperature=0.0, seed=999)
        self.assertEqual(first[0], second[0])
        self.assertEqual(len(first[1]), 8)
        self.assertEqual(first[2].token_count, len(prompt) + 8)
        for cache in first[2].layers:
            self.assertEqual(
                cache.key.shape,
                (runtime.config.n_head, len(prompt) + 8, runtime.config.head_dim),
            )
            self.assertEqual(cache.value.shape, cache.key.shape)
            self.assertTrue(np.isfinite(cache.key).all())
            self.assertTrue(np.isfinite(cache.value).all())

    def test_golden_generator_is_reproducible(self) -> None:
        with tempfile.TemporaryDirectory(dir=ROOT) as first_dir, tempfile.TemporaryDirectory(
            dir=ROOT
        ) as second_dir:
            command = [
                sys.executable,
                str(ROOT / "generate_golden.py"),
                "--artifacts",
                str(ARTIFACTS),
                "--max-new-tokens",
                "3",
            ]
            subprocess.run(command + ["--output", first_dir], check=True, capture_output=True)
            subprocess.run(command + ["--output", second_dir], check=True, capture_output=True)
            first = json.loads((Path(first_dir) / "golden_manifest.json").read_text(encoding="utf-8"))
            second = json.loads((Path(second_dir) / "golden_manifest.json").read_text(encoding="utf-8"))
            self.assertEqual(first["vectors_sha256"], second["vectors_sha256"])
            self.assertEqual(first["numeric_contract"]["mode"], "int8")
            with np.load(Path(first_dir) / "golden_vectors.npz") as archive:
                self.assertIn("linear_lm_head_accumulator", archive.files)
                self.assertIn("final_layer_3_key_cache", archive.files)

    def test_context_limit_is_explicit(self) -> None:
        runtime = TinyLLMRuntime(ARTIFACTS, mode="int8")
        with self.assertRaisesRegex(ValueError, "context limit"):
            runtime.generate([65] * runtime.config.block_size, 1)


if __name__ == "__main__":
    unittest.main(verbosity=2)
