from pathlib import Path
import json
import numpy as np


HERE = Path(__file__).resolve().parent
WORKSPACE = HERE.parents[1]
vector_path = WORKSPACE / "tiny_llm/artifacts/int8_export/gemv_int32_test_vector.npz"
manifest_path = WORKSPACE / "tiny_llm/artifacts/int8_export/manifest.json"
output = HERE / "test_vector"
output.mkdir(parents=True, exist_ok=True)

vector = np.load(vector_path)
manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
tensor_name = "blocks.0.ffn.up.weight"
tensor = next(item for item in manifest["tensors"] if item["name"] == tensor_name)
assert list(vector["qweight"].shape) == tensor["shape"] == [384, 128]
assert np.array_equal(
    vector["qweight"],
    np.fromfile(WORKSPACE / "tiny_llm/artifacts/int8_export/model.bin", dtype=np.int8,
                count=tensor["size_bytes"], offset=tensor["offset"]).reshape(tensor["shape"])
)

vector["qinput"].astype("<i1").tofile(output / "input_i8.bin")
vector["accumulator"].astype("<i4").tofile(output / "expected_i32.bin")
job = {
    "tensor": tensor_name,
    "weights_address": f"0x{0x00100000 + tensor['offset']:08x}",
    "input_address": "0x81000000",
    "output_address": "0x85100000",
    "rows": tensor["shape"][0],
    "cols": tensor["shape"][1],
    "input_file": "input_i8.bin",
    "expected_file": "expected_i32.bin",
}
(output / "job.json").write_text(json.dumps(job, indent=2), encoding="utf-8")
print(json.dumps(job, indent=2))

